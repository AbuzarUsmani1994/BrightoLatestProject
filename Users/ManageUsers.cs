using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using FOS.DataLayer;
using FOS.Shared;
using System.Web.UI.WebControls;
using Shared.Diagnostics.Logging;

namespace FOS.AdminPanel
{
    public class ManageUsers
    {

        //Insert Update Region Method...
        public static Boolean AddUpdateUser(UserData obj)
        {
            Boolean boolFlag = false;

            try
            {

                    using (FOSDataModel dbContext = new FOSDataModel())
                    {
                        User UserObj = new User();
                        

                        if (obj.ID == 0)
                        {
                            UserObj.ID = dbContext.Users.OrderByDescending(u => u.ID).Select(u => u.ID).FirstOrDefault() + 1;
                            UserObj.UserName = obj.UserName;
                            // The new row doesn't exist yet, so the salt can't be written via
                            // PasswordSalt's raw UPDATE (it would match zero rows) until after
                            // this row is inserted below - hash with a salt now, persist that
                            // same salt once SaveChanges() below has actually created the row.
                            Guid newUserPasswordSalt = Guid.NewGuid();
                            UserObj.Password = FOS.Shared.PasswordHasher.ComputeUserHash(newUserPasswordSalt, obj.Password);
                            UserObj.EmailID = obj.EmailID;
                            UserObj.PhoneNo = obj.PhoneNo;
                            UserObj.Address = obj.Address;
                            UserObj.DOB = obj.DOB;
                            UserObj.IsActive = obj.IsActive;
                        if (obj.DealerID != 0)
                        {
                            UserObj.DealerRefNo = obj.DealerID;
                            UserObj.UserType = "Dealer";
                        }
                        else
                        {
                            UserObj.UserType = "Manager";
                        }
                            UserObj.CreatedDate = DateTime.Now;
                            UserObj.ModifiedDate = DateTime.Now;
                            dbContext.Users.Add(UserObj);
                            dbContext.SaveChanges();
                            FOS.Shared.PasswordHasher.SetUserSalt(dbContext.Database.Connection.ConnectionString, UserObj.ID, newUserPasswordSalt);

                            var usr = dbContext.Users.Where(u => u.ID == UserObj.ID).FirstOrDefault();
                            var role = dbContext.Roles.Where(r => r.RoleID == obj.RoleID).FirstOrDefault();

                            usr.Roles.Add(role);
                            dbContext.SaveChanges();
                        }
                        else
                        {
                            UserObj = dbContext.Users.Where(u => u.ID == obj.ID).FirstOrDefault();

                            UserObj.UserName = obj.UserName;
                            // The Edit form pre-fills this field with the row's current
                            // (hashed) Password value, so most saves submit it back
                            // unchanged - only re-hash (with a fresh salt) when it's
                            // actually different from what's already stored, otherwise
                            // leave Password/PasswordSalt untouched.
                            if (obj.Password != UserObj.Password)
                            {
                                UserObj.Password = FOS.Shared.PasswordHasher.SetUserPassword(dbContext.Database.Connection.ConnectionString, UserObj.ID, obj.Password);
                            }
                            UserObj.EmailID = obj.EmailID;
                            UserObj.PhoneNo = obj.PhoneNo;
                            UserObj.Address = obj.Address;
                            UserObj.DOB = obj.DOB;
                        UserObj.DealerRefNo = obj.DealerID;
                        UserObj.IsActive = obj.IsActive;
                            UserObj.ModifiedDate = DateTime.Now;

                            var usr = dbContext.Users.Where(u => u.ID == obj.ID).FirstOrDefault();
                            var role = dbContext.Roles.Where(r => r.RoleID == obj.RoleID).FirstOrDefault();

                            usr.Roles.Clear();
                            dbContext.SaveChanges();
                            usr.Roles.Add(role);

                            dbContext.SaveChanges();
                        }

                        boolFlag = true;
                    }
                }
            catch (Exception ex)
            {
                Log.Instance.Error(ex, "Add User Failed");
                boolFlag = false;
            }
            return boolFlag;
        }


        //Delete User...
        public static int DeleteUser(int UserID)
        {
            int Resp = 0;

            try
            {
                using (FOSDataModel dbContext = new FOSDataModel())
                {

                    User obj = dbContext.Users.Where(u => u.ID == UserID).FirstOrDefault();


                    dbContext.Users.Remove(obj);
                    dbContext.SaveChanges();
                }
            }
            catch (Exception ex)
            {
                Log.Instance.Error(ex, "Add User Failed");
                Resp = 1;
            }
            return Resp;
        }


        // Get Users For Grid...
        public static List<UserData> GetUsersForGrid()
        {
            List<UserData> userData = new List<UserData>();

            try
            {
                using (FOSDataModel dbContext = new FOSDataModel())
                {

                    userData = dbContext.Users.Where(u => u.IsDeleted == false)
                               .Select(u => new UserData
                                {
                                    ID = u.ID,
                                    UserName = u.UserName,
                                    Password = u.Password,
                                    RoleID = (u.Roles.FirstOrDefault() == null ? 0 : u.Roles.FirstOrDefault().RoleID),
                                    RoleName = (u.Roles.FirstOrDefault() == null ? "No Role" : u.Roles.FirstOrDefault().RoleName),
                                    PhoneNo = u.PhoneNo == null ? "" : u.PhoneNo,
                                    Address = u.Address == null ? "" : u.Address,
                                    EmailID = u.EmailID == null ? "" : u.EmailID,
                                    DOB = u.DOB,
                                    IsActive = u.IsActive
                                }).ToList();
                }
            }
            catch (Exception ex)
            {
                Log.Instance.Error(ex, "Get Users Failed");
                throw;
            }

            return userData;
        }


        public static List<UserData> GetResult(string search, string sortOrder, int start, int length, List<UserData> dtResult, List<string> columnFilters)
        {
            return FilterResult(search, dtResult, columnFilters).SortBy(sortOrder).Skip(start).Take(length).ToList();
        }


        public static int Count(string search, List<UserData> dtResult, List<string> columnFilters)
        {
            return FilterResult(search, dtResult, columnFilters).Count();
        }


        private static IQueryable<UserData> FilterResult(string search, List<UserData> dtResult, List<string> columnFilters)
        {
            IQueryable<UserData> results = dtResult.AsQueryable();

            results = results.Where(p => (search == null || (p.UserName != null && p.UserName.ToLower().Contains(search.ToLower()) || p.RoleName != null && p.RoleName.ToString().ToLower().Contains(search.ToLower()) || p.Address != null && p.Address.ToString().ToLower().Contains(search.ToLower()) || p.EmailID != null && p.EmailID.ToString().ToLower().Contains(search.ToLower()) || p.PhoneNo != null && p.PhoneNo.ToString().ToLower().Contains(search.ToLower())))
                && (columnFilters[2] == null || (p.UserName != null && p.UserName.ToLower().Contains(columnFilters[2].ToLower())))
                && (columnFilters[3] == null || (p.RoleName != null && p.RoleName.ToString().ToLower().Contains(columnFilters[3].ToLower())))
                && (columnFilters[3] == null || (p.Address != null && p.Address.ToString().ToLower().Contains(columnFilters[3].ToLower())))
                && (columnFilters[3] == null || (p.EmailID != null && p.EmailID.ToString().ToLower().Contains(columnFilters[3].ToLower())))
                && (columnFilters[3] == null || (p.PhoneNo != null && p.PhoneNo.ToString().ToLower().Contains(columnFilters[3].ToLower())))
                );

            return results;
        }

        
    }
}
