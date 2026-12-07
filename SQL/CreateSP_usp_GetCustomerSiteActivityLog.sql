-- =============================================
-- Customer Site Activity Log
--
-- One customer's full journey for a date range, in seven result sets (read
-- via SqlDataReader.NextResult() in ReportsController.DownloadCustomerSiteActivityLog):
--   1. Headline KPI tiles (one row)
--   2. Customer & site profile (one row, ~15 fields)
--   3. Opportunity, claims & conversion (one row, ~8 fields)
--   4. Customer journey (5 fixed rows: Registration/Site Visits/Calls/Claims/Conversion)
--   5. Site visit activity log (chronological)
--   6. Customer call details
--   7. Product claim details
--
-- Unlike the fuzzy "matched by exact customer name/mobile" linkage the
-- reference sample used, this uses the real FKs already confirmed and used
-- in usp_GetRegionKPIScorecard / usp_GetSalesOfficerKPIScorecard:
--   - Calls:  Tbl_SaveCall.VisitID -> Tbl_HousingVisits.ID (scoped to this
--             customer's own housing visits)
--   - Claims: Tbl_SalesClaimMaster.CustomerID -> Retailers.ID directly
-- Both are authoritative joins, not text matching.
--
-- "Competitors" in the profile section has no confirmed source in this
-- schema (not a column on Tbl_HousingVisits or Retailers that I could
-- verify) - returned as a literal 'Not Available' placeholder rather than
-- guessing at a table. Flag this if there's a real source I've missed.
--
-- "Site status" comes from the SiteStatus field (Active/Inactive/Closed)
-- on this customer's most recent matched call, since that's the only
-- confirmed source of that exact label in this schema.
--
-- Parameters:
--   @CustomerID INT
--   @DateFrom   DATE
--   @DateTo     DATE   (inclusive)
-- =============================================
CREATE OR ALTER PROCEDURE dbo.usp_GetCustomerSiteActivityLog
    @CustomerID INT,
    @DateFrom   DATE,
    @DateTo     DATE
AS
BEGIN
    SET NOCOUNT ON;

    -- ── This customer's housing visits in range ──────────────────────────────
    CREATE TABLE #Visits (
        VisitID            INT,
        VisitDate          DATETIME,
        OnlineOffline      INT NULL,
        NextVisitDate      DATETIME NULL,
        Remarks            NVARCHAR(MAX) NULL,
        ArchitectName      NVARCHAR(200) NULL,
        ArchitectNumber    NVARCHAR(50)  NULL,
        ContractorName     NVARCHAR(200) NULL,
        ContractorNumber   NVARCHAR(50)  NULL,
        PlotSizeID         INT NULL,
        ConstructionStageID INT NULL,
        Latitude           DECIMAL(18,10) NULL,
        Longitude          DECIMAL(18,10) NULL,
        EstimatedValue     DECIMAL(18,2) NULL,
        OrderVolume        INT NULL,
        SiteWon            BIT NULL
    );
    INSERT INTO #Visits (VisitID, VisitDate, OnlineOffline, NextVisitDate, Remarks,
                         ArchitectName, ArchitectNumber, ContractorName, ContractorNumber,
                         PlotSizeID, ConstructionStageID, Latitude, Longitude,
                         EstimatedValue, OrderVolume, SiteWon)
    SELECT hv.ID, hv.CreatedAt, hv.OnlineOffline, hv.NextVisitDate, hv.Remarks,
           hv.ArchitectName, hv.ArchitectNumber, hv.ContractorName, hv.ContractorNumber,
           hv.PlotSize, hv.ConstructionStageID, hv.Latitude, hv.Longitude,
           hv.EstimatedValue, hv.OrderVolume, hv.SiteWon
    FROM dbo.Tbl_HousingVisits hv
    WHERE hv.CustomerID = @CustomerID
      AND CAST(hv.CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(hv.IsActive, 1) = 1;

    -- ── Calls matched via the real VisitID -> Tbl_HousingVisits FK (not name text) ─
    CREATE TABLE #Calls (
        CallDate     DATETIME NULL,
        CallerName   NVARCHAR(200) NULL,
        NatureOfCall NVARCHAR(200) NULL,
        CallRating   NVARCHAR(50)  NULL,
        SiteStatus   NVARCHAR(100) NULL,
        CallerRemarks NVARCHAR(MAX) NULL
    );
    INSERT INTO #Calls (CallDate, CallerName, NatureOfCall, CallRating, SiteStatus, CallerRemarks)
    SELECT sc.CreatedOn, sc.CallerName, sc.NatureOfCall, sc.CallRating, sc.SiteStatus, sc.CallerRemarks
    FROM dbo.Tbl_SaveCall sc
    INNER JOIN #Visits v ON v.VisitID = sc.VisitID
    WHERE ISNULL(sc.IsActive, 1) = 1
      AND CAST(sc.CreatedOn AS DATE) BETWEEN @DateFrom AND @DateTo;

    -- ── Claims matched via the real CustomerID FK (not name text) ────────────
    CREATE TABLE #Claims (
        ClaimDate     DATE NULL,
        ProductName   NVARCHAR(200) NULL,
        Litres        DECIMAL(18,2),
        SaleValue     DECIMAL(18,2),
        IncentiveCat  NVARCHAR(100) NULL
    );
    INSERT INTO #Claims (ClaimDate, ProductName, Litres, SaleValue, IncentiveCat)
    SELECT
        cm.DateSelected,
        ISNULL(pd.Product_Desc, 'Unknown'),
        ISNULL(cd.Drum,0)    * ISNULL(pd.Drum_UoM,0)
      + ISNULL(cd.Gallon,0)  * ISNULL(pd.Gallon_UoM,0)
      + ISNULL(cd.Quarter,0) * ISNULL(pd.Qtr_UoM,0),
        ISNULL(cd.SaleLineValue, 0),
        pd.Incentive_Category
    FROM dbo.Tbl_SalesClaimMaster cm
    INNER JOIN dbo.Tbl_ClaimDetail cd ON cd.ClaimMasterID = cm.ID
    LEFT JOIN  dbo.Tbl_ProductDetail pd ON pd.ID = cd.ProductID
    WHERE cm.CustomerID = @CustomerID
      AND cm.DateSelected BETWEEN @DateFrom AND @DateTo
      AND ISNULL(cm.IsActive, 1) = 1;

    -- ── Latest visit (drives the per-visit "latest" fields in the profile section) ─
    DECLARE @LatestVisitID INT;
    SELECT TOP 1 @LatestVisitID = VisitID FROM #Visits ORDER BY VisitDate DESC;

    -- ── Latest matched call (drives Site Status) ─────────────────────────────
    DECLARE @LatestSiteStatus NVARCHAR(100);
    SELECT TOP 1 @LatestSiteStatus = ISNULL(NULLIF(SiteStatus, ''), 'Not recorded')
    FROM #Calls ORDER BY CallDate DESC;
    IF @LatestSiteStatus IS NULL SET @LatestSiteStatus = 'Not recorded';

    -- ── Single-pass counts for the tile row ──────────────────────────────────
    DECLARE @SiteVisits INT, @OnlineVisits INT;
    SELECT @SiteVisits = COUNT(*), @OnlineVisits = ISNULL(SUM(CASE WHEN OnlineOffline = 1 THEN 1 ELSE 0 END), 0)
    FROM #Visits;

    DECLARE @MatchedCalls INT;
    SELECT @MatchedCalls = COUNT(*) FROM #Calls;

    DECLARE @ClaimLines INT, @ClaimSalesValue DECIMAL(18,2), @ClaimLitres DECIMAL(18,2);
    SELECT @ClaimLines = COUNT(*), @ClaimSalesValue = ISNULL(SUM(SaleValue),0), @ClaimLitres = ISNULL(SUM(Litres),0)
    FROM #Claims;

    DECLARE @AvgCallRating DECIMAL(5,2);
    SELECT @AvgCallRating = AVG(TRY_CAST(CallRating AS DECIMAL(5,2))) FROM #Calls;

    -- ── Retailer / profile resolution ────────────────────────────────────────
    SELECT
        r.ShopName, r.Name AS OwnerName, r.Phone1 AS OwnerMobile, r.Address, r.CreatedDate,
        so.Name AS SOName, rh.Name AS RegionalHeadName, bs.Name AS BusinessStatusName
    INTO #Profile
    FROM dbo.Retailers r
    LEFT JOIN dbo.SaleOfficers so  ON so.ID = r.SaleOfficerID
    LEFT JOIN dbo.RegionalHeads rh ON rh.ID = so.RegionalHeadID
    LEFT JOIN dbo.BusinessStatus bs ON bs.ID = r.BusinessStatusID
    WHERE r.ID = @CustomerID;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 1: Headline KPI tiles
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT
        p.ShopName, @CustomerID AS CustomerID, @DateFrom AS DateFrom, @DateTo AS DateTo,
        @SiteVisits AS SiteVisits, @OnlineVisits AS OnlineVisits,
        @MatchedCalls AS MatchedCalls, @ClaimLines AS ClaimLines
    FROM #Profile p;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 2: Customer & site profile
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT
        p.OwnerName, p.OwnerMobile, p.SOName, p.RegionalHeadName, p.Address, p.CreatedDate,
        ISNULL(ps.Name, 'Not recorded')  AS PlotSize,
        ISNULL(cs.Name, 'Not recorded')  AS ConstructionStage,
        ISNULL(p.BusinessStatusName, 'Not recorded') AS BusinessStatus,
        @LatestSiteStatus AS SiteStatus,
        ISNULL(v.ArchitectName, 'Not recorded')    AS ArchitectName,
        ISNULL(v.ArchitectNumber, 'Not recorded')  AS ArchitectMobile,
        ISNULL(v.ContractorName, 'Not recorded')   AS ContractorName,
        ISNULL(v.ContractorNumber, 'Not recorded') AS ContractorMobile,
        CASE WHEN v.Latitude IS NOT NULL THEN CAST(v.Latitude AS NVARCHAR(30)) + ',' + CAST(v.Longitude AS NVARCHAR(30))
             ELSE 'Not recorded' END AS GPS,
        'Not Available' AS Competitors
    FROM #Profile p
    LEFT JOIN #Visits v              ON v.VisitID = @LatestVisitID
    LEFT JOIN dbo.Tbl_PlotSize ps         ON ps.ID = v.PlotSizeID
    LEFT JOIN dbo.Tbl_ConstructionStage cs ON cs.ID = v.ConstructionStageID;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 3: Opportunity, claims & conversion
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT
        ISNULL(v.EstimatedValue, 0) AS LatestEstimatedValue,
        ISNULL(v.OrderVolume, 0)    AS EstimatedOrderVolume,
        @ClaimSalesValue            AS ClaimSalesValue,
        @ClaimLitres                AS ClaimLitres,
        (SELECT ISNULL(SUM(cl.Litres * ISNULL(pd.Incentive_PKR,0)), 0)
         FROM dbo.Tbl_SalesClaimMaster cm2
         INNER JOIN dbo.Tbl_ClaimDetail cd2 ON cd2.ClaimMasterID = cm2.ID
         LEFT JOIN dbo.Tbl_ProductDetail pd ON pd.ID = cd2.ProductID
         CROSS APPLY (SELECT (ISNULL(cd2.Drum,0)*ISNULL(pd.Drum_UoM,0)
                             + ISNULL(cd2.Gallon,0)*ISNULL(pd.Gallon_UoM,0)
                             + ISNULL(cd2.Quarter,0)*ISNULL(pd.Qtr_UoM,0)) AS Litres) cl
         WHERE cm2.CustomerID = @CustomerID
           AND cm2.DateSelected BETWEEN @DateFrom AND @DateTo
           AND ISNULL(cm2.IsActive,1) = 1)              AS IncentiveValue,
        CASE WHEN v.SiteWon = 1 THEN 'Yes' WHEN v.SiteWon = 0 THEN 'No' ELSE 'Not recorded' END AS SiteWon,
        v.NextVisitDate AS LatestNextVisit,
        (SELECT MAX(VisitDate) FROM #Visits) AS LastVisit
    FROM #Visits v
    WHERE v.VisitID = @LatestVisitID;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 4: Customer journey
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT 'Registration'       AS Stage, 'Customer CreatedDate'                           AS Evidence,
           CONVERT(NVARCHAR(20), p.CreatedDate, 106)                                       AS Result, 1 AS SortOrder
    FROM #Profile p
    UNION ALL
    SELECT 'Site Visits',       'Housing Visits export',
           CAST(@SiteVisits AS NVARCHAR(10)) + ' visits', 2
    UNION ALL
    SELECT 'Customer Calls',    'Tbl_SaveCall.VisitID -> Tbl_HousingVisits.ID',
           CAST(@MatchedCalls AS NVARCHAR(10)) + ' matched calls; avg rating '
             + ISNULL(CAST(@AvgCallRating AS NVARCHAR(10)), 'N/A') + '/10', 3
    UNION ALL
    SELECT 'Product Claims',    'Tbl_SalesClaimMaster.CustomerID',
           CAST(@ClaimLines AS NVARCHAR(10)) + ' claim lines; PKR '
             + CAST(CAST(@ClaimSalesValue AS INT) AS NVARCHAR(20)) + '; '
             + CAST(@ClaimLitres AS NVARCHAR(20)) + ' L', 4
    UNION ALL
    SELECT 'Sales Conversion',  'Latest Site Won field',
           (SELECT CASE WHEN SiteWon = 1 THEN 'Yes' WHEN SiteWon = 0 THEN 'No' ELSE 'Not recorded' END
            FROM #Visits WHERE VisitID = @LatestVisitID), 5
    ORDER BY SortOrder;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 5: Site visit activity log (chronological)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT
        VisitID, VisitDate,
        CASE WHEN OnlineOffline = 1 THEN 'Online' WHEN OnlineOffline = 0 THEN 'Offline' ELSE 'Not recorded' END AS Channel,
        NextVisitDate, ISNULL(Remarks, '') AS Remarks
    FROM #Visits
    ORDER BY VisitDate ASC;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 6: Customer call details
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT
        CallDate, ISNULL(CallerName, 'Not recorded') AS CallerName,
        ISNULL(NULLIF(NatureOfCall, ''), 'Not recorded') AS NatureOfCall,
        CallRating, ISNULL(CallerRemarks, '') AS CallerRemarks
    FROM #Calls
    ORDER BY CallDate ASC;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 7: Product claim details
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT ClaimDate, ProductName, Litres, SaleValue, ISNULL(IncentiveCat, 'Not recorded') AS IncentiveCat
    FROM #Claims
    ORDER BY ClaimDate ASC;

    DROP TABLE #Visits;
    DROP TABLE #Calls;
    DROP TABLE #Claims;
    DROP TABLE #Profile;
END
GO

-- ── Test ─────────────────────────────────────────────────────────────────────
-- EXEC dbo.usp_GetCustomerSiteActivityLog
--     @CustomerID = 120183, @DateFrom = '2026-11-04', @DateTo = '2026-11-30'
