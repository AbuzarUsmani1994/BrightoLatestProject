using System;
using System.Data;
using System.Data.SqlClient;
using System.Security.Cryptography;
using System.Text;

namespace FOS.Shared
{
    // Backs the password-hashing migration (SQL/HashExistingPasswords.sql):
    // SaleOfficers.Password and Users.Password now store
    // SHA-256(PasswordSalt + password), hex-encoded, instead of the plaintext
    // password - with a random per-row PasswordSalt (GUID) alongside it.
    //
    // The two tables are deliberately hashed differently, to exactly preserve
    // each one's own pre-existing comparison behavior rather than silently
    // unifying them:
    //   - SaleOfficers: case-INsensitive (password lowercased before hashing),
    //     matching LoginController.Post - the real, live mobile app login.
    //   - Users: case-SENSITIVE (password hashed as-is), matching
    //     FOS.AdminPanel.ManageLogin.UserAuth/UserAuthTest - the real, live
    //     backend admin sign-in. This app already compared Users.Password
    //     case-sensitively there despite a couple of other, likely-unused
    //     mobile-side code paths comparing it case-insensitively; this keeps
    //     faith with the one path that's actually confirmed live rather than
    //     changing real login behavior as a side effect of hashing it.
    //
    // Lives in FOS.Shared (not FOS.Web.UI.Common) because both login
    // (FOS.Web.UI) and the admin Add/Edit User and Add/Edit Sales Officer
    // screens (FOS.AdminPanel's ManageUsers.cs, FOS.Setup's
    // ManageSaleOffice.cs) need it, and those two projects don't reference
    // FOS.Web.UI.
    //
    // PasswordSalt isn't mapped on the EF model (added to the live schema by
    // the migration script, not the .edmx - see CLAUDE.md on avoiding changes
    // to the fragile .edmx), so it's read/written here via plain, fully
    // parameterized ADO.NET instead of db.SaleOfficers/db.Users.
    //
    // Assumes passwords are plain ASCII, matching this app's existing
    // passwords in practice - the SQL side hashes the raw bytes of a
    // non-Unicode varchar column, and ASCII bytes are identical across that
    // column's code page and Encoding.ASCII, so the two sides compute the
    // same hash for any ASCII password.
    public static class PasswordHasher
    {
        public static string ComputeSaleOfficerHash(Guid salt, string password)
        {
            return ComputeHash(salt, (password ?? string.Empty).ToLower());
        }

        public static string ComputeUserHash(Guid salt, string password)
        {
            return ComputeHash(salt, password ?? string.Empty);
        }

        private static string ComputeHash(Guid salt, string normalizedPassword)
        {
            using (var sha256 = SHA256.Create())
            {
                var bytes = Encoding.ASCII.GetBytes(salt.ToString() + normalizedPassword);
                var hashBytes = sha256.ComputeHash(bytes);
                var sb = new StringBuilder(hashBytes.Length * 2);
                foreach (var b in hashBytes)
                {
                    sb.Append(b.ToString("x2"));
                }
                return sb.ToString();
            }
        }

        public static bool VerifySaleOfficerPassword(string connectionString, int saleOfficerId, string suppliedPassword, string storedHash)
        {
            var salt = GetSalt(connectionString, "SELECT PasswordSalt FROM dbo.SaleOfficers WHERE ID = @ID", saleOfficerId);
            if (salt == null || string.IsNullOrEmpty(storedHash) || suppliedPassword == null)
            {
                return false;
            }
            return string.Equals(ComputeSaleOfficerHash(salt.Value, suppliedPassword), storedHash, StringComparison.OrdinalIgnoreCase);
        }

        public static bool VerifyUserPassword(string connectionString, int userId, string suppliedPassword, string storedHash)
        {
            var salt = GetSalt(connectionString, "SELECT PasswordSalt FROM dbo.Users WHERE ID = @ID", userId);
            if (salt == null || string.IsNullOrEmpty(storedHash) || suppliedPassword == null)
            {
                return false;
            }
            return string.Equals(ComputeUserHash(salt.Value, suppliedPassword), storedHash, StringComparison.OrdinalIgnoreCase);
        }

        // Generates a fresh salt, hashes newPlainTextPassword with it, and writes the
        // salt to PasswordSalt (not EF-mapped) via raw ADO.NET. Returns the hash, which
        // the caller stores into the entity's already EF-mapped Password property itself
        // (so it goes out with the caller's own SaveChanges(), same round-trip as today).
        // Only for a row that already exists (the UPDATE WHERE ID=@ID has to find it) -
        // for a brand-new row not yet inserted, compute the hash with ComputeSaleOfficerHash/
        // ComputeUserHash using your own Guid.NewGuid(), insert it, then call
        // SetSaleOfficerSalt/SetUserSalt with that same salt once the row exists.
        public static string SetSaleOfficerPassword(string connectionString, int saleOfficerId, string newPlainTextPassword)
        {
            var salt = Guid.NewGuid();
            SetSaleOfficerSalt(connectionString, saleOfficerId, salt);
            return ComputeSaleOfficerHash(salt, newPlainTextPassword);
        }

        public static string SetUserPassword(string connectionString, int userId, string newPlainTextPassword)
        {
            var salt = Guid.NewGuid();
            SetUserSalt(connectionString, userId, salt);
            return ComputeUserHash(salt, newPlainTextPassword);
        }

        public static void SetSaleOfficerSalt(string connectionString, int saleOfficerId, Guid salt)
        {
            SetSalt(connectionString, "UPDATE dbo.SaleOfficers SET PasswordSalt = @Salt WHERE ID = @ID", saleOfficerId, salt);
        }

        public static void SetUserSalt(string connectionString, int userId, Guid salt)
        {
            SetSalt(connectionString, "UPDATE dbo.Users SET PasswordSalt = @Salt WHERE ID = @ID", userId, salt);
        }

        private static void SetSalt(string connectionString, string sql, int id, Guid salt)
        {
            using (var conn = new SqlConnection(connectionString))
            using (var cmd = new SqlCommand(sql, conn))
            {
                cmd.Parameters.Add(new SqlParameter("@Salt", SqlDbType.UniqueIdentifier) { Value = salt });
                cmd.Parameters.Add(new SqlParameter("@ID", SqlDbType.Int) { Value = id });
                conn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        private static Guid? GetSalt(string connectionString, string sql, int id)
        {
            using (var conn = new SqlConnection(connectionString))
            using (var cmd = new SqlCommand(sql, conn))
            {
                cmd.Parameters.Add(new SqlParameter("@ID", SqlDbType.Int) { Value = id });
                conn.Open();
                var result = cmd.ExecuteScalar();
                if (result == null || result == DBNull.Value)
                {
                    return null;
                }
                return (Guid)result;
            }
        }
    }
}
