-- Dealer Verification submissions already receive TotalLiters from the mobile
-- app (DailyActivityRequest.TotalLiters is sent on every claim/dealer-verification
-- submission) but it was silently discarded for Dealer Verification specifically,
-- since Tbl_DealerVerification had no column for it. Matches Tbl_SalesClaimMaster's
-- TotalLiters type (decimal(18,10)) for consistency.
IF COL_LENGTH('dbo.Tbl_DealerVerification', 'TotalLiters') IS NULL
    ALTER TABLE dbo.Tbl_DealerVerification ADD TotalLiters DECIMAL(18,10) NULL;
GO
