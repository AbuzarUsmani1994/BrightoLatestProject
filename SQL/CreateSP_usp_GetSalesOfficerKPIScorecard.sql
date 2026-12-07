-- =============================================
-- Sales Officer KPI Scorecard
--
-- Same shape as usp_GetRegionKPIScorecard, scoped to one Sales Officer
-- instead of a whole Region, plus a Housing/Trade split on the top-10
-- visited-customers list. Eight result sets, read via
-- SqlDataReader.NextResult() in ReportsController.DownloadSalesOfficerKPIScorecard:
--   1. Headline KPI tiles (one row)
--   2. Visit coverage & site status (KPI name/result rows)
--   3. Top 10 visited customers (all visit types combined)
--   4. Top 10 visited customers (Housing only)
--   5. Top 10 visited customers (Trade only)
--   6. Top 10 products by claim sales
--   7. Call outcomes (Nature of call breakdown)
--
-- Reuses the exact patterns already validated in usp_GetRegionKPIScorecard:
-- the 4-visit-table union, the Tbl_SaveCall -> Tbl_HousingVisits call join,
-- and the Drum/Gallon/Quarter x UoM litres formula from
-- usp_GetEmployeePerformanceReport / usp_GetClaimVsKPIReportSOWise.
--
-- "Incentive value" = SUM(Litres * Tbl_ProductDetail.Incentive_PKR) across
-- this SO's claim lines in range - the exact calculation
-- usp_GetClaimVsKPIReportSOWise uses for its TotalIncentiveValue column.
--
-- "Target allocation (litres)" = Tbl_KPITargetsRegionWise.TotalTarget,
-- resolved the same way usp_GetClaimVsKPIReportSOWise resolves it (OUTER
-- APPLY TOP 1 ... ORDER BY CreatedOn DESC, ID DESC - the single most
-- recently created row for this SO, regardless of IsActive/FinancialYear,
-- since that table can hold more than one IsActive=1 row per SO). This is
-- a single static allocation per SO, not time-sliced by date range - matches
-- the sample's own footnote ("SO-wise allocation file... Total column")
-- more directly than summing Quarter-based KPI targets would, and reuses
-- an already-proven pattern instead of new quarter-overlap logic.
--
-- "Claim value (all claim rows)" uses the same IsActive=1 claim scope as
-- the "Claim sales" tile - the sample PDF showed two different numbers for
-- these, suggesting a claim-status split (e.g. approved vs. all) that I
-- could not verify against real data, so both read the same total here
-- until that's confirmed.
--
-- Parameters:
--   @SOID     INT
--   @DateFrom DATE
--   @DateTo   DATE   (inclusive)
-- =============================================
CREATE OR ALTER PROCEDURE dbo.usp_GetSalesOfficerKPIScorecard
    @SOID     INT,
    @DateFrom DATE,
    @DateTo   DATE
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @SOName NVARCHAR(200) =
        (SELECT TOP 1 Name FROM dbo.SaleOfficers WHERE ID = @SOID);

    -- ── All visits across the four visit tables, tagged by source type ──────
    CREATE TABLE #Visits (
        CustomerID    INT NULL,
        VisitDate     DATE,
        OnlineOffline INT NULL,
        SourceType    VARCHAR(20)
    );
    INSERT INTO #Visits (CustomerID, VisitDate, OnlineOffline, SourceType)
    SELECT CustomerID, CAST(CreatedAt AS DATE), OnlineOffline, 'Trade'
    FROM dbo.Tbl_TradeVisitsFinal
    WHERE SOID = @SOID
      AND CAST(CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(IsActive, 1) = 1
    UNION ALL
    SELECT CustomerID, CAST(CreatedAt AS DATE), OnlineOffline, 'Housing'
    FROM dbo.Tbl_HousingVisits
    WHERE SOID = @SOID
      AND CAST(CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(IsActive, 1) = 1
    UNION ALL
    SELECT CustomerID, CAST(CreatedAt AS DATE), OnlineOffline, 'Corporate'
    FROM dbo.Tbl_CorporateVisits
    WHERE SOID = @SOID
      AND CAST(CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(IsActive, 1) = 1
    UNION ALL
    SELECT CustomerID, CAST(CreatedOn AS DATE), OnlineOffline, 'AllPurpose'
    FROM dbo.Tbl_AllPurposeVisits
    WHERE SOID = @SOID
      AND CAST(CreatedOn AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(IsActive, 1) = 1;

    CREATE INDEX IX_Visits_CustomerID ON #Visits (CustomerID) WHERE CustomerID IS NOT NULL;
    CREATE INDEX IX_Visits_SourceType ON #Visits (SourceType);

    -- ── Housing-visit calls (confirmed join: Tbl_SaveCall.VisitID = Tbl_HousingVisits.ID) ─
    CREATE TABLE #Calls (
        HousingVisitID INT,
        NatureOfCall   NVARCHAR(200) NULL,
        CallRating     NVARCHAR(50)  NULL
    );
    INSERT INTO #Calls (HousingVisitID, NatureOfCall, CallRating)
    SELECT hv.ID, sc.NatureOfCall, sc.CallRating
    FROM dbo.Tbl_HousingVisits hv
    INNER JOIN dbo.Tbl_SaveCall sc ON sc.VisitID = hv.ID AND ISNULL(sc.IsActive, 1) = 1
    WHERE hv.SOID = @SOID
      AND ISNULL(hv.IsActive, 1) = 1
      AND CAST(sc.CreatedOn AS DATE) BETWEEN @DateFrom AND @DateTo;

    CREATE INDEX IX_Calls_HousingVisitID ON #Calls (HousingVisitID);

    -- ── Claim lines for this SO in range (litres + sale value + incentive value) ─
    CREATE TABLE #ClaimLines (
        ProductID      INT NULL,
        Litres         DECIMAL(18,2),
        SaleLineValue  DECIMAL(18,2),
        IncentiveValue DECIMAL(18,2)
    );
    INSERT INTO #ClaimLines (ProductID, Litres, SaleLineValue, IncentiveValue)
    SELECT
        cd.ProductID,
        ISNULL(cd.Drum,0)    * ISNULL(pd.Drum_UoM,0)
      + ISNULL(cd.Gallon,0)  * ISNULL(pd.Gallon_UoM,0)
      + ISNULL(cd.Quarter,0) * ISNULL(pd.Qtr_UoM,0)                        AS Litres,
        ISNULL(cd.SaleLineValue, 0)                                        AS SaleLineValue,
        (ISNULL(cd.Drum,0)    * ISNULL(pd.Drum_UoM,0)
       + ISNULL(cd.Gallon,0)  * ISNULL(pd.Gallon_UoM,0)
       + ISNULL(cd.Quarter,0) * ISNULL(pd.Qtr_UoM,0)) * ISNULL(pd.Incentive_PKR, 0) AS IncentiveValue
    FROM dbo.Tbl_SalesClaimMaster cm
    INNER JOIN dbo.Tbl_ClaimDetail cd ON cd.ClaimMasterID = cm.ID
    LEFT JOIN  dbo.Tbl_ProductDetail pd ON pd.ID = cd.ProductID
    WHERE cm.SOID = @SOID
      AND cm.DateSelected BETWEEN @DateFrom AND @DateTo
      AND ISNULL(cm.IsActive, 1) = 1;

    CREATE INDEX IX_ClaimLines_ProductID ON #ClaimLines (ProductID);

    -- ── Housing coverage, materialized once (reused by 2 of the coverage rows) ─
    CREATE TABLE #HousingCoverage (
        ConstructionStageName NVARCHAR(200) NULL,
        HasCallLogged         BIT
    );
    INSERT INTO #HousingCoverage (ConstructionStageName, HasCallLogged)
    SELECT
        cs.Name,
        CASE WHEN c.HousingVisitID IS NOT NULL THEN 1 ELSE 0 END
    FROM dbo.Tbl_HousingVisits hv
    LEFT JOIN dbo.Tbl_ConstructionStage cs ON cs.ID = hv.ConstructionStageID
    LEFT JOIN (SELECT DISTINCT HousingVisitID FROM #Calls) c ON c.HousingVisitID = hv.ID
    WHERE hv.SOID = @SOID
      AND CAST(hv.CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(hv.IsActive, 1) = 1;

    -- ── Single-pass aggregates ────────────────────────────────────────────────
    DECLARE @TotalVisits INT, @UniqueCustomers INT, @OnlineVisits INT, @OfflineVisits INT;
    SELECT
        @TotalVisits     = COUNT(*),
        @UniqueCustomers = COUNT(DISTINCT CustomerID),
        @OnlineVisits    = ISNULL(SUM(CASE WHEN OnlineOffline = 1 THEN 1 ELSE 0 END), 0),
        @OfflineVisits   = ISNULL(SUM(CASE WHEN OnlineOffline = 0 THEN 1 ELSE 0 END), 0)
    FROM #Visits;

    DECLARE @CallDetailRecords INT, @RatedCalls INT, @AvgCallRating DECIMAL(5,2);
    SELECT
        @CallDetailRecords = COUNT(*),
        @RatedCalls        = SUM(CASE WHEN TRY_CAST(CallRating AS DECIMAL(5,2)) IS NOT NULL THEN 1 ELSE 0 END),
        @AvgCallRating     = AVG(TRY_CAST(CallRating AS DECIMAL(5,2)))
    FROM #Calls;

    DECLARE @ClaimSales DECIMAL(18,2), @ClaimLitres DECIMAL(18,2), @IncentiveValue DECIMAL(18,2);
    SELECT
        @ClaimSales     = ISNULL(SUM(SaleLineValue), 0),
        @ClaimLitres    = ISNULL(SUM(Litres), 0),
        @IncentiveValue = ISNULL(SUM(IncentiveValue), 0)
    FROM #ClaimLines;

    DECLARE @NewCustomers INT;
    SELECT @NewCustomers = COUNT(*)
    FROM dbo.Retailers r
    WHERE r.SaleOfficerID = @SOID
      AND CAST(r.CreatedDate AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(r.IsDeleted, 0) = 0;

    DECLARE @TargetAllocation INT;
    SELECT @TargetAllocation = k.TotalTarget
    FROM (
        SELECT TOP 1 TotalTarget
        FROM dbo.Tbl_KPITargetsRegionWise
        WHERE SOID = @SOID
        ORDER BY CreatedOn DESC, ID DESC
    ) k;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 1: Headline KPI tiles
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT
        @SOName             AS SOName,
        @DateFrom            AS DateFrom,
        @DateTo              AS DateTo,
        @TotalVisits         AS TotalVisits,
        @UniqueCustomers     AS UniqueCustomers,
        @ClaimSales          AS ClaimSales,
        @ClaimLitres         AS ClaimLitres,
        @CallDetailRecords   AS CallDetailRecords,
        ISNULL(@RatedCalls, 0) AS RatedCalls,
        @AvgCallRating       AS AvgCallRating,
        ISNULL(@TargetAllocation, 0) AS TargetAllocation;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 2: Visit coverage & site status
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT 'Online visits'                   AS KPIName, @OnlineVisits AS KPIResult, 1 AS SortOrder
    UNION ALL
    SELECT 'Offline visits',                 @OfflineVisits, 2
    UNION ALL
    SELECT 'New customers',                  @NewCustomers, 3
    UNION ALL
    SELECT 'Sites marked Applying Brighto',  (SELECT COUNT(*) FROM #HousingCoverage
                                               WHERE ConstructionStageName LIKE '%Applying%Brighto%'
                                                  OR ConstructionStageName LIKE '%Applied%Brighto%'), 4
    UNION ALL
    SELECT 'Visits with customer call logged', (SELECT COUNT(*) FROM #HousingCoverage WHERE HasCallLogged = 1), 5
    UNION ALL
    SELECT 'Claim value (all claim rows)',    @ClaimSales, 6
    UNION ALL
    SELECT 'Incentive value',                @IncentiveValue, 7
    ORDER BY SortOrder;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 3: Top 10 visited customers (all visit types)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT TOP 10
        ISNULL(r.ShopName, 'Unknown')   AS CustomerSite,
        COUNT(*)                        AS Visits,
        MAX(v.VisitDate)                AS LastVisit
    FROM #Visits v
    LEFT JOIN dbo.Retailers r ON r.ID = v.CustomerID
    WHERE v.CustomerID IS NOT NULL
    GROUP BY ISNULL(r.ShopName, 'Unknown')
    ORDER BY Visits DESC;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 4: Top 10 visited customers (Housing only)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT TOP 10
        ISNULL(r.ShopName, 'Unknown')   AS CustomerSite,
        COUNT(*)                        AS Visits,
        MAX(v.VisitDate)                AS LastVisit
    FROM #Visits v
    LEFT JOIN dbo.Retailers r ON r.ID = v.CustomerID
    WHERE v.CustomerID IS NOT NULL AND v.SourceType = 'Housing'
    GROUP BY ISNULL(r.ShopName, 'Unknown')
    ORDER BY Visits DESC;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 5: Top 10 visited customers (Trade only)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT TOP 10
        ISNULL(r.ShopName, 'Unknown')   AS CustomerSite,
        COUNT(*)                        AS Visits,
        MAX(v.VisitDate)                AS LastVisit
    FROM #Visits v
    LEFT JOIN dbo.Retailers r ON r.ID = v.CustomerID
    WHERE v.CustomerID IS NOT NULL AND v.SourceType = 'Trade'
    GROUP BY ISNULL(r.ShopName, 'Unknown')
    ORDER BY Visits DESC;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 6: Top 10 products by claim sales
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT TOP 10
        ISNULL(pd.Product_Desc, 'Unknown') AS ProductName,
        SUM(cl.Litres)                     AS Litres,
        SUM(cl.SaleLineValue)              AS SaleValue
    FROM #ClaimLines cl
    LEFT JOIN dbo.Tbl_ProductDetail pd ON pd.ID = cl.ProductID
    GROUP BY ISNULL(pd.Product_Desc, 'Unknown')
    ORDER BY SaleValue DESC;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 7: Call outcomes (Nature of call)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT TOP 10
        ISNULL(NULLIF(c.NatureOfCall, ''), 'Not recorded') AS NatureOfCall,
        COUNT(*)                                            AS Records
    FROM #Calls c
    GROUP BY ISNULL(NULLIF(c.NatureOfCall, ''), 'Not recorded')
    ORDER BY Records DESC;

    DROP TABLE #Visits;
    DROP TABLE #Calls;
    DROP TABLE #ClaimLines;
    DROP TABLE #HousingCoverage;
END
GO

-- ── Test ─────────────────────────────────────────────────────────────────────
-- EXEC dbo.usp_GetSalesOfficerKPIScorecard
--     @SOID = 12459, @DateFrom = '2026-11-01', @DateTo = '2026-12-04'
