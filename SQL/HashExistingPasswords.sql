-- =============================================
-- One-time migration: stop storing passwords as plain text.
--
-- SaleOfficers.Password and Users.Password currently hold the real, readable
-- password (varchar(50)). This script:
--   1. Adds a per-row random salt (PasswordSalt) and a migration flag
--      (PasswordIsHashed) to both tables.
--   2. Widens Password to varchar(200) so it can hold a SHA-256 hex hash
--      (64 chars) instead of the old raw password.
--   3. Hashes every not-yet-hashed password IN PLACE: Password becomes
--      SHA-256(PasswordSalt + password), hex-encoded.
--
-- The two tables are hashed differently on purpose, to exactly preserve each
-- one's own real login behavior instead of silently unifying them:
--   - SaleOfficers: LOWER(Password) before hashing, matching the real, live
--     mobile app login (LoginController.Post), which compares case-
--     insensitively.
--   - Users: Password hashed AS-IS (no LOWER), matching the real, live
--     backend admin sign-in (FOS.AdminPanel.ManageLogin.UserAuth/
--     UserAuthTest), which compares case-SENSITIVELY. A couple of other,
--     likely-unused mobile-side code paths compared Users.Password case-
--     insensitively, but the one path confirmed actually live is case-
--     sensitive, so that's the behavior this migration preserves.
--
-- Idempotent and safe to re-run: every write is gated on PasswordIsHashed = 0,
-- so a second run is a no-op and can never re-hash an already-hashed value
-- (which would otherwise permanently lock everyone out with no way back,
-- since there is no plaintext to recover once hashed).
--
-- Matching C# verification: Shared/PasswordHasher.cs. Run this BEFORE
-- deploying the code change (so Password already holds hashes when the new
-- comparison logic starts reading it), and test a known login of each kind
-- (mobile app AND backend admin) on local Brighto first.
-- =============================================

IF COL_LENGTH('dbo.SaleOfficers', 'PasswordSalt') IS NULL
    ALTER TABLE dbo.SaleOfficers ADD PasswordSalt UNIQUEIDENTIFIER NULL;
IF COL_LENGTH('dbo.SaleOfficers', 'PasswordIsHashed') IS NULL
    ALTER TABLE dbo.SaleOfficers ADD PasswordIsHashed BIT NOT NULL CONSTRAINT DF_SaleOfficers_PasswordIsHashed DEFAULT (0);

IF COL_LENGTH('dbo.Users', 'PasswordSalt') IS NULL
    ALTER TABLE dbo.Users ADD PasswordSalt UNIQUEIDENTIFIER NULL;
IF COL_LENGTH('dbo.Users', 'PasswordIsHashed') IS NULL
    ALTER TABLE dbo.Users ADD PasswordIsHashed BIT NOT NULL CONSTRAINT DF_Users_PasswordIsHashed DEFAULT (0);
GO

ALTER TABLE dbo.SaleOfficers ALTER COLUMN Password VARCHAR(200) NOT NULL;
ALTER TABLE dbo.Users ALTER COLUMN Password VARCHAR(200) NOT NULL;
GO

-- Step 1: give every not-yet-migrated row its own random salt (committed
-- before the hash step reads it back, since a single UPDATE can't reliably
-- use a column's own new value within the same statement).
UPDATE dbo.SaleOfficers SET PasswordSalt = NEWID() WHERE PasswordIsHashed = 0;
UPDATE dbo.Users        SET PasswordSalt = NEWID() WHERE PasswordIsHashed = 0;
GO

-- Step 2: hash the still-plaintext Password using that salt, then mark the
-- row migrated so it's never touched by this script again.
UPDATE dbo.SaleOfficers
SET Password = CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CAST(PasswordSalt AS VARCHAR(36)) + LOWER(Password)), 2),
    PasswordIsHashed = 1
WHERE PasswordIsHashed = 0;

-- Users: NOT lowercased - ManageLogin.UserAuth compares Users.Password
-- case-sensitively, so hashing it as-is is what preserves that behavior.
UPDATE dbo.Users
SET Password = CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CAST(PasswordSalt AS VARCHAR(36)) + Password), 2),
    PasswordIsHashed = 1
WHERE PasswordIsHashed = 0;
GO

-- ── Verify ───────────────────────────────────────────────────────────────────
-- SELECT COUNT(*) AS StillPlaintext FROM dbo.SaleOfficers WHERE PasswordIsHashed = 0; -- expect 0
-- SELECT COUNT(*) AS StillPlaintext FROM dbo.Users        WHERE PasswordIsHashed = 0; -- expect 0
-- SELECT TOP 5 ID, UserName, Password, PasswordSalt FROM dbo.SaleOfficers; -- Password should now look like a 64-char hex string
