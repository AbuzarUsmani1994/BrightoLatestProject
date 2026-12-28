using FOS.DataLayer;
using FOS.Web.UI.Common;
using Shared.Diagnostics.Logging;
using System;
using System.Linq;
using System.Web.Http;

namespace FOS.Web.UI.Controllers.API
{
    public class DeleteClaimImageController : ApiController
    {
        FOSDataModel db = new FOSDataModel();

        public Result<SuccessResponse> Post(DeleteClaimImageRequest rm)
        {
            try
            {
                var claim = db.Tbl_SalesClaimMaster.Where(c => c.ID == rm.ClaimID).FirstOrDefault();
                if (claim == null)
                {
                    return new Result<SuccessResponse>
                    {
                        Data = null,
                        Message = "Claim not found",
                        ResultType = ResultType.Warning,
                        Exception = null,
                        ValidationErrors = null
                    };
                }

                if (!string.IsNullOrEmpty(claim.Picture))
                {
                    try
                    {
                        string fullPath = System.Web.HttpContext.Current.Server.MapPath("~" + claim.Picture);
                        if (System.IO.File.Exists(fullPath))
                        {
                            System.IO.File.Delete(fullPath);
                        }
                    }
                    catch (Exception ex)
                    {
                        // Non-fatal - the server may deny delete on this folder as a
                        // ransomware-hardening measure (see the NTFS lockdown discussed
                        // for the Images folder). Clear the DB reference regardless, so
                        // the incorrect image stops showing in the app either way.
                        Log.Instance.Warn("DeleteClaimImage: could not delete physical file for ClaimID " + rm.ClaimID + " - " + ex.Message);
                    }
                }

                claim.Picture = null;
                db.SaveChanges();

                return new Result<SuccessResponse>
                {
                    Data = null,
                    Message = "Claim Image Deleted Successfully",
                    ResultType = ResultType.Success,
                    Exception = null,
                    ValidationErrors = null
                };
            }
            catch (Exception ex)
            {
                Log.Instance.Error(ex, "DeleteClaimImage API Failed");
                return new Result<SuccessResponse>
                {
                    Data = null,
                    Message = "Delete Claim Image API Failed",
                    ResultType = ResultType.Exception,
                    Exception = ex,
                    ValidationErrors = null
                };
            }
        }

        public class SuccessResponse
        {
        }

        public class DeleteClaimImageRequest
        {
            public int ClaimID { get; set; }
        }
    }
}
