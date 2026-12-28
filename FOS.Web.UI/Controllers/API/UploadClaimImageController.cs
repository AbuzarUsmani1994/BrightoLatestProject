using FOS.DataLayer;
using FOS.Web.UI.Common;
using Shared.Diagnostics.Logging;
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Web.Http;

namespace FOS.Web.UI.Controllers.API
{
    public class UploadClaimImageController : ApiController
    {
        FOSDataModel db = new FOSDataModel();

        public Result<SuccessResponse> Post(UploadClaimImageRequest rm)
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

                if (string.IsNullOrEmpty(rm.Picture))
                {
                    return new Result<SuccessResponse>
                    {
                        Data = null,
                        Message = "No image provided",
                        ResultType = ResultType.Warning,
                        Exception = null,
                        ValidationErrors = null
                    };
                }

                // Replacing an existing image (re-upload after an earlier wrong one) -
                // remove the old file so it doesn't linger orphaned on disk. Non-fatal if
                // it fails (e.g. the server denies delete on this folder as a
                // ransomware-hardening measure) - the DB still gets the new path either way.
                if (!string.IsNullOrEmpty(claim.Picture))
                {
                    TryDeletePhysicalFile(claim.Picture, rm.ClaimID);
                }

                // Claim images have always lived in RetailerImages (see
                // SalesClaimController.Post), so new ones go to the same place rather
                // than introducing a separate folder for what's the same kind of file.
                claim.Picture = ConvertIntoByte(rm.Picture, "Claim", DateTime.Now.ToString("dd-MM-yyyy HHmmss").Replace(" ", ""), "RetailerImages");
                db.SaveChanges();

                return new Result<SuccessResponse>
                {
                    Data = null,
                    Message = "Claim Image Uploaded Successfully",
                    ResultType = ResultType.Success,
                    Exception = null,
                    ValidationErrors = null
                };
            }
            catch (Exception ex)
            {
                Log.Instance.Error(ex, "UploadClaimImage API Failed");
                return new Result<SuccessResponse>
                {
                    Data = null,
                    Message = "Upload Claim Image API Failed",
                    ResultType = ResultType.Exception,
                    Exception = ex,
                    ValidationErrors = null
                };
            }
        }

        // Mirrors SalesClaimController.ConvertIntoByte exactly, so claim images keep
        // being written the same way regardless of which API wrote them.
        private string ConvertIntoByte(string Base64, string DealerName, string SendDateTime, string folderName)
        {
            byte[] bytes = Convert.FromBase64String(Base64);
            using (MemoryStream ms = new MemoryStream(bytes, 0, bytes.Length))
            {
                ms.Write(bytes, 0, bytes.Length);
                using (Image image = Image.FromStream(ms, true))
                {
                    string filestoragename = DealerName + SendDateTime;
                    string outputPath = System.Web.HttpContext.Current.Server.MapPath(@"~/Images/" + folderName + "/" + filestoragename + ".jpg");
                    image.Save(outputPath, ImageFormat.Jpeg);
                    return @"/Images/" + folderName + "/" + filestoragename + ".jpg";
                }
            }
        }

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
                Log.Instance.Warn("UploadClaimImage: could not delete previous file for ClaimID " + claimId + " (" + relativePath + ") - " + ex.Message);
            }
        }

        public class SuccessResponse
        {
        }

        public class UploadClaimImageRequest
        {
            public int ClaimID { get; set; }
            public string Picture { get; set; }
        }
    }
}
