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
            // DocType defaults to "Claims" (existing callers that don't send it get the
            // original Tbl_SalesClaimMaster behavior below). "DealerVerification" instead
            // updates Tbl_DealerVerification - it's not in the .edmx, so that branch is
            // raw ADO.NET rather than an EF query, same split as SalesClaimController.Post.
            if (rm.DocType == "DealerVerification")
            {
                return DeleteDealerVerificationImage(rm);
            }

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
                    TryDeletePhysicalFile(claim.Picture, rm.ClaimID);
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

        private Result<SuccessResponse> DeleteDealerVerificationImage(DeleteClaimImageRequest rm)
        {
            try
            {
                var dealerVerification = db.Tbl_DealerVerification.Where(d => d.ID == rm.ClaimID).FirstOrDefault();
                if (dealerVerification == null)
                {
                    return new Result<SuccessResponse>
                    {
                        Data = null,
                        Message = "Dealer Verification record not found",
                        ResultType = ResultType.Warning,
                        Exception = null,
                        ValidationErrors = null
                    };
                }

                if (!string.IsNullOrEmpty(dealerVerification.Picture))
                {
                    TryDeletePhysicalFile(dealerVerification.Picture, rm.ClaimID);
                }

                dealerVerification.Picture = null;
                db.SaveChanges();

                return new Result<SuccessResponse>
                {
                    Data = null,
                    Message = "Dealer Verification Image Deleted Successfully",
                    ResultType = ResultType.Success,
                    Exception = null,
                    ValidationErrors = null
                };
            }
            catch (Exception ex)
            {
                Log.Instance.Error(ex, "DeleteClaimImage (DealerVerification) API Failed");
                return new Result<SuccessResponse>
                {
                    Data = null,
                    Message = "Delete Dealer Verification Image API Failed",
                    ResultType = ResultType.Exception,
                    Exception = ex,
                    ValidationErrors = null
                };
            }
        }

        // Non-fatal - the server may deny delete on this folder as a ransomware-
        // hardening measure (see the NTFS lockdown discussed for the Images folder).
        // The caller clears the DB reference regardless, so the incorrect image
        // stops showing in the app either way.
        private void TryDeletePhysicalFile(string relativePath, int claimId)
        {
            try
            {
                string fullPath = System.Web.HttpContext.Current.Server.MapPath("~" + relativePath);
                if (System.IO.File.Exists(fullPath))
                {
                    System.IO.File.Delete(fullPath);
                }
            }
            catch (Exception ex)
            {
                Log.Instance.Warn("DeleteClaimImage: could not delete physical file for ClaimID " + claimId + " (" + relativePath + ") - " + ex.Message);
            }
        }

        public class SuccessResponse
        {
        }

        public class DeleteClaimImageRequest
        {
            public int ClaimID { get; set; }
            // "Claims" (default/omitted) or "DealerVerification". Existing callers that
            // don't send this at all get the original Claims behavior, unchanged.
            public string DocType { get; set; }
        }
    }
}
