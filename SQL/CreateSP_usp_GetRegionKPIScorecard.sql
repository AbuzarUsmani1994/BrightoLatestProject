-- =============================================
-- Region KPI Scorecard
--
-- Combines, for one Region and one date range, into six result sets
-- (read via SqlDataReader.NextResult() in ReportsController.DownloadRegionKPIScorecard):
--   1. Headline KPI tiles (one row)
--   2. Sales officers - top 10 by visits
--   3. Customer coverage & site status (KPI name/count rows)
--   4. Top 10 customers by visit frequency
--   5. Call outcomes (Nature of call breakdown)
--   6. Top 10 products by claim sales
--
-- "Visits" is the union of all four market-visit tables (Trade, Housing,
-- Corporate, AllPurpose) for SOs assigned to this region. Calls / call
-- ratings / call outcomes are scoped to Housing Visits only, via the
-- confirmed Tbl_SaveCall.VisitID -> Tbl_HousingVisits.ID join (the same
-- join GetCustomerCallDetailController uses) - Tbl_SaveCall.VisitID is
-- reused elsewhere in this app for an unrelated dealer-order "JobID", so
-- joining to Tbl_HousingVisits is what correctly excludes those rows.
--
-- CallRating is free-text entered by the field app; TRY_CAST is used to
-- average only the rows that parse as a number. The "Yet to Decide"
-- bucket matches Tbl_ConstructionStage.Name with the same fuzzy LIKE
-- pattern already used (for "Applying Brighto") in
-- usp_GetEmployeePerformanceReport - confirm against real data once this
-- is tested, since the exact seeded stage names weren't available to
-- verify here.
--
-- Performance: every temp table is built once and indexed on the columns
-- the later queries filter/group/join on, so each result set is a single
-- indexed pass rather than a fresh scan. Result set 1 (tiles) aggregates
-- each temp table exactly once into a local variable instead of running
-- a separate correlated subquery per tile (the original draft scanned
-- #Visits/#Calls/#ClaimLines multiple times each). Result set 3
-- (coverage) materializes the housing-coverage join into its own temp
-- table once, instead of re-running that join for every row of the
-- UNION ALL output (the original draft re-evaluated a CTE per branch).
--
-- Parameters:
--   @RegionID INT
--   @DateFrom DATE
--   @DateTo   DATE   (inclusive)
-- =============================================
CREATE OR ALTER PROCEDURE dbo.usp_GetRegionKPIScorecard
    @RegionID INT,
    @DateFrom DATE,
    @DateTo   DATE
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @RegionName NVARCHAR(200) =
        (SELECT TOP 1 Name FROM dbo.Regions WHERE ID = @RegionID);

    -- ── SOs assigned to this region ──────────────────────────────────────────
    CREATE TABLE #SOs (SOID INT PRIMARY KEY, SOName NVARCHAR(200));
    INSERT INTO #SOs (SOID, SOName)
    SELECT so.ID, so.Name
    FROM dbo.SaleOfficers so
    WHERE so.RegionID = @RegionID
      AND ISNULL(so.IsActive, 1) = 1
      AND ISNULL(so.IsDeleted, 0) = 0;

    -- ── All visits across the four visit tables, unified shape ──────────────
    CREATE TABLE #Visits (
        SOID          INT,
        CustomerID    INT NULL,
        VisitDate     DATE,
        OnlineOffline INT NULL
    );
    -- Plain JOINs (not CROSS APPLY) so the optimizer is free to pick a hash/merge/
    -- loop join per branch rather than being forced into a per-SO nested loop -
    -- these visit tables' own indexing isn't visible from here to know which
    -- strategy would actually be cheapest.
    INSERT INTO #Visits (SOID, CustomerID, VisitDate, OnlineOffline)
    SELECT tv.SOID, tv.CustomerID, CAST(tv.CreatedAt AS DATE), tv.OnlineOffline
    FROM dbo.Tbl_TradeVisitsFinal tv
    INNER JOIN #SOs s ON s.SOID = tv.SOID
    WHERE CAST(tv.CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(tv.IsActive, 1) = 1
    UNION ALL
    SELECT hv.SOID, hv.CustomerID, CAST(hv.CreatedAt AS DATE), hv.OnlineOffline
    FROM dbo.Tbl_HousingVisits hv
    INNER JOIN #SOs s ON s.SOID = hv.SOID
    WHERE CAST(hv.CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(hv.IsActive, 1) = 1
    UNION ALL
    SELECT cv.SOID, cv.CustomerID, CAST(cv.CreatedAt AS DATE), cv.OnlineOffline
    FROM dbo.Tbl_CorporateVisits cv
    INNER JOIN #SOs s ON s.SOID = cv.SOID
    WHERE CAST(cv.CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(cv.IsActive, 1) = 1
    UNION ALL
    SELECT apv.SOID, apv.CustomerID, CAST(apv.CreatedOn AS DATE), apv.OnlineOffline
    FROM dbo.Tbl_AllPurposeVisits apv
    INNER JOIN #SOs s ON s.SOID = apv.SOID
    WHERE CAST(apv.CreatedOn AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(apv.IsActive, 1) = 1;

    CREATE INDEX IX_Visits_SOID ON #Visits (SOID) INCLUDE (CustomerID, OnlineOffline);
    CREATE INDEX IX_Visits_CustomerID ON #Visits (CustomerID) WHERE CustomerID IS NOT NULL;

    -- ── Housing-visit calls (confirmed join: Tbl_SaveCall.VisitID = Tbl_HousingVisits.ID) ─
    CREATE TABLE #Calls (
        SOID           INT,
        HousingVisitID INT,
        NatureOfCall   NVARCHAR(200) NULL,
        CallRating     NVARCHAR(50)  NULL
    );
    INSERT INTO #Calls (SOID, HousingVisitID, NatureOfCall, CallRating)
    SELECT hv.SOID, hv.ID, sc.NatureOfCall, sc.CallRating
    FROM #SOs s
    INNER JOIN dbo.Tbl_HousingVisits hv ON hv.SOID = s.SOID AND ISNULL(hv.IsActive, 1) = 1
    INNER JOIN dbo.Tbl_SaveCall      sc ON sc.VisitID = hv.ID AND ISNULL(sc.IsActive, 1) = 1
    WHERE CAST(sc.CreatedOn AS DATE) BETWEEN @DateFrom AND @DateTo;

    CREATE INDEX IX_Calls_HousingVisitID ON #Calls (HousingVisitID);

    -- ── Claim lines for this region's SOs in range ───────────────────────────
    CREATE TABLE #ClaimLines (
        ProductID     INT NULL,
        Litres        DECIMAL(18,2),
        SaleLineValue DECIMAL(18,2)
    );
    INSERT INTO #ClaimLines (ProductID, Litres, SaleLineValue)
    SELECT
        cd.ProductID,
        ISNULL(cd.Drum,0)    * ISNULL(pd.Drum_UoM,0)
      + ISNULL(cd.Gallon,0)  * ISNULL(pd.Gallon_UoM,0)
      + ISNULL(cd.Quarter,0) * ISNULL(pd.Qtr_UoM,0)                        AS Litres,
        ISNULL(cd.SaleLineValue, 0)                                        AS SaleLineValue
    FROM #SOs s
    INNER JOIN dbo.Tbl_SalesClaimMaster cm ON cm.SOID = s.SOID
                                           AND cm.DateSelected BETWEEN @DateFrom AND @DateTo
                                           AND ISNULL(cm.IsActive, 1) = 1
    INNER JOIN dbo.Tbl_ClaimDetail       cd ON cd.ClaimMasterID = cm.ID
    LEFT JOIN  dbo.Tbl_ProductDetail     pd ON pd.ID = cd.ProductID;

    CREATE INDEX IX_ClaimLines_ProductID ON #ClaimLines (ProductID);

    -- ── Housing coverage, materialized once (reused by 3 of the 6 coverage rows) ─
    CREATE TABLE #HousingCoverage (
        ConstructionStageName NVARCHAR(200) NULL,
        HasCallLogged         BIT
    );
    INSERT INTO #HousingCoverage (ConstructionStageName, HasCallLogged)
    SELECT
        cs.Name,
        CASE WHEN c.HousingVisitID IS NOT NULL THEN 1 ELSE 0 END
    FROM #SOs s
    INNER JOIN dbo.Tbl_HousingVisits hv ON hv.SOID = s.SOID
                                        AND CAST(hv.CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
                                        AND ISNULL(hv.IsActive, 1) = 1
    LEFT JOIN dbo.Tbl_ConstructionStage cs ON cs.ID = hv.ConstructionStageID
    LEFT JOIN (SELECT DISTINCT HousingVisitID FROM #Calls) c ON c.HousingVisitID = hv.ID;

    -- ── Single-pass aggregates for the tile row (one scan per temp table) ───
    DECLARE @TotalVisits INT, @UniqueSites INT, @OnlineVisits INT, @OfflineVisits INT;
    SELECT
        @TotalVisits   = COUNT(*),
        @UniqueSites   = COUNT(DISTINCT CustomerID),
        @OnlineVisits  = ISNULL(SUM(CASE WHEN OnlineOffline = 1 THEN 1 ELSE 0 END), 0),
        @OfflineVisits = ISNULL(SUM(CASE WHEN OnlineOffline = 0 THEN 1 ELSE 0 END), 0)
    FROM #Visits;

    DECLARE @CallDetailRecords INT, @AvgCallRating DECIMAL(5,2);
    SELECT
        @CallDetailRecords = COUNT(*),
        @AvgCallRating     = AVG(TRY_CAST(CallRating AS DECIMAL(5,2)))
    FROM #Calls;

    DECLARE @ClaimSales DECIMAL(18,2), @ClaimLitres DECIMAL(18,2), @ClaimLines INT;
    SELECT
        @ClaimSales  = ISNULL(SUM(SaleLineValue), 0),
        @ClaimLitres = ISNULL(SUM(Litres), 0),
        @ClaimLines  = COUNT(*)
    FROM #ClaimLines;

    DECLARE @NewCustomers INT;
    SELECT @NewCustomers = COUNT(*)
    FROM dbo.Retailers r
    WHERE r.SaleOfficerID IN (SELECT SOID FROM #SOs)
      AND CAST(r.CreatedDate AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(r.IsDeleted, 0) = 0;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 1: Headline KPI tiles
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT
        @RegionName         AS RegionName,
        @DateFrom            AS DateFrom,
        @DateTo              AS DateTo,
        @TotalVisits         AS TotalVisits,
        (SELECT COUNT(*) FROM #SOs) AS TotalSOs,
        @UniqueSites         AS UniqueSites,
        @CallDetailRecords   AS CallDetailRecords,
        @ClaimSales          AS ClaimSales,
        @ClaimLitres         AS ClaimLitres,
        @ClaimLines          AS ClaimLines,
        @AvgCallRating       AS AvgCallRating;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 2: Sales officers - top 10 by visits
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT TOP 10
        s.SOName,
        COUNT(v.SOID)                               AS Visits,
        COUNT(DISTINCT v.CustomerID)                AS Sites
    FROM #SOs s
    LEFT JOIN #Visits v ON v.SOID = s.SOID
    GROUP BY s.SOID, s.SOName
    ORDER BY Visits DESC;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 3: Customer coverage & site status
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT 'Online visits'            AS KPIName, @OnlineVisits AS KPICount, 1 AS SortOrder
    UNION ALL
    SELECT 'Offline visits',          @OfflineVisits, 2
    UNION ALL
    SELECT 'New customers',           @NewCustomers, 3
    UNION ALL
    SELECT 'Applying Brighto',        (SELECT COUNT(*) FROM #HousingCoverage
                                        WHERE ConstructionStageName LIKE '%Applying%Brighto%'
                                           OR ConstructionStageName LIKE '%Applied%Brighto%'), 4
    UNION ALL
    SELECT 'Yet to decide',           (SELECT COUNT(*) FROM #HousingCoverage
                                        WHERE ConstructionStageName LIKE '%Yet%Decide%'), 5
    UNION ALL
    SELECT 'Visits with call logged', (SELECT COUNT(*) FROM #HousingCoverage WHERE HasCallLogged = 1), 6
    ORDER BY SortOrder;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 4: Top 10 customers by visit frequency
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
    -- Result set 5: Call outcomes (Nature of call)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT
        ISNULL(NULLIF(c.NatureOfCall, ''), 'Not recorded') AS NatureOfCall,
        COUNT(*)                                            AS Records
    FROM #Calls c
    GROUP BY ISNULL(NULLIF(c.NatureOfCall, ''), 'Not recorded')
    ORDER BY Records DESC;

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

    DROP TABLE #SOs;
    DROP TABLE #Visits;
    DROP TABLE #Calls;
    DROP TABLE #ClaimLines;
    DROP TABLE #HousingCoverage;
END
GO

-- ── Test ─────────────────────────────────────────────────────────────────────
-- EXEC dbo.usp_GetRegionKPIScorecard
--     @RegionID = 1, @DateFrom = '2026-11-01', @DateTo = '2026-11-30'
