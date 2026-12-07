-- =============================================
-- Sales Officer KPI Scorecard
--
-- Same shape as usp_GetRegionKPIScorecard, scoped to one Sales Officer
-- instead of a whole Region, plus a Housing/Trade split on the top-10
-- visited-customers list. Eight result sets, read via
-- SqlDataReader.NextResult() in ReportsController.DownloadSalesOfficerKPIScorecard:
--   1. Headline KPI tiles (one row per SO)
--   2. Visit coverage & site status (KPI name/result rows, per SO)
--   3. Top 10 visited customers (all visit types combined, per SO)
--   4. Top 10 visited customers (Housing only, per SO)
--   5. Top 10 visited customers (Trade only, per SO)
--   6. Top 10 products by claim sales (per SO)
--   7. Call outcomes (Nature of call breakdown, per SO)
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
-- resolved the same way usp_GetClaimVsKPIReportSOWise resolves it (TOP 1
-- ... ORDER BY CreatedOn DESC, ID DESC - the single most recently created
-- row for this SO, regardless of IsActive/FinancialYear, since that table
-- can hold more than one IsActive=1 row per SO). This is a single static
-- allocation per SO, not time-sliced by date range.
--
-- "Claim value (all claim rows)" uses the same IsActive=1 claim scope as
-- the "Claim sales" tile - the sample PDF showed two different numbers for
-- these, suggesting a claim-status split (e.g. approved vs. all) that I
-- could not verify against real data, so both read the same total here
-- until that's confirmed.
--
-- Parameters (pass exactly one of @SOID / @RegionalHeadID):
--   @SOID           INT   - single Sales Officer (existing single-SO path,
--                           used unchanged by DownloadSalesOfficerKPIScorecard)
--   @RegionalHeadID INT   - ALL active Sales Officers under this head in one
--                           call, each result row tagged with its SOID, used
--                           by DownloadSalesOfficerKPIScorecardBatch ("ALL
--                           Sales Officers" mode) instead of looping the
--                           single-SO call once per SO. Every result set
--                           gains a leading SOID column; this is additive
--                           and does not change any existing column name,
--                           so the single-SO path's C# reader code is
--                           unaffected.
--   @DateFrom       DATE
--   @DateTo         DATE  (inclusive)
-- =============================================
CREATE OR ALTER PROCEDURE dbo.usp_GetSalesOfficerKPIScorecard
    @SOID           INT = NULL,
    @RegionalHeadID INT = NULL,
    @DateFrom       DATE,
    @DateTo         DATE
AS
BEGIN
    SET NOCOUNT ON;

    -- ── The Sales Officer(s) this call covers ────────────────────────────────
    CREATE TABLE #SOs (ID INT PRIMARY KEY, Name NVARCHAR(200));
    IF @SOID IS NOT NULL AND @SOID > 0
        INSERT INTO #SOs (ID, Name)
        SELECT ID, Name FROM dbo.SaleOfficers WHERE ID = @SOID;
    ELSE IF @RegionalHeadID IS NOT NULL AND @RegionalHeadID > 0
        INSERT INTO #SOs (ID, Name)
        SELECT ID, Name FROM dbo.SaleOfficers
        WHERE RegionalHeadID = @RegionalHeadID AND ISNULL(IsActive, 1) = 1;

    -- ── All visits across the four visit tables, tagged by SO + source type ─
    CREATE TABLE #Visits (
        SOID          INT,
        CustomerID    INT NULL,
        VisitDate     DATE,
        OnlineOffline INT NULL,
        SourceType    VARCHAR(20)
    );
    INSERT INTO #Visits (SOID, CustomerID, VisitDate, OnlineOffline, SourceType)
    SELECT t.SOID, t.CustomerID, CAST(t.CreatedAt AS DATE), t.OnlineOffline, 'Trade'
    FROM dbo.Tbl_TradeVisitsFinal t
    INNER JOIN #SOs so ON so.ID = t.SOID
    WHERE CAST(t.CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(t.IsActive, 1) = 1
    UNION ALL
    SELECT hv.SOID, hv.CustomerID, CAST(hv.CreatedAt AS DATE), hv.OnlineOffline, 'Housing'
    FROM dbo.Tbl_HousingVisits hv
    INNER JOIN #SOs so ON so.ID = hv.SOID
    WHERE CAST(hv.CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(hv.IsActive, 1) = 1
    UNION ALL
    SELECT cv.SOID, cv.CustomerID, CAST(cv.CreatedAt AS DATE), cv.OnlineOffline, 'Corporate'
    FROM dbo.Tbl_CorporateVisits cv
    INNER JOIN #SOs so ON so.ID = cv.SOID
    WHERE CAST(cv.CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(cv.IsActive, 1) = 1
    UNION ALL
    SELECT ap.SOID, ap.CustomerID, CAST(ap.CreatedOn AS DATE), ap.OnlineOffline, 'AllPurpose'
    FROM dbo.Tbl_AllPurposeVisits ap
    INNER JOIN #SOs so ON so.ID = ap.SOID
    WHERE CAST(ap.CreatedOn AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(ap.IsActive, 1) = 1;

    CREATE INDEX IX_Visits_SOID ON #Visits (SOID);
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
    FROM dbo.Tbl_HousingVisits hv
    INNER JOIN #SOs so ON so.ID = hv.SOID
    INNER JOIN dbo.Tbl_SaveCall sc ON sc.VisitID = hv.ID AND ISNULL(sc.IsActive, 1) = 1
    WHERE ISNULL(hv.IsActive, 1) = 1
      AND CAST(sc.CreatedOn AS DATE) BETWEEN @DateFrom AND @DateTo;

    CREATE INDEX IX_Calls_SOID ON #Calls (SOID);
    CREATE INDEX IX_Calls_HousingVisitID ON #Calls (HousingVisitID);

    -- ── Claim lines in range (litres + sale value + incentive value), per SO ─
    CREATE TABLE #ClaimLines (
        SOID           INT,
        ProductID      INT NULL,
        Litres         DECIMAL(18,2),
        SaleLineValue  DECIMAL(18,2),
        IncentiveValue DECIMAL(18,2)
    );
    INSERT INTO #ClaimLines (SOID, ProductID, Litres, SaleLineValue, IncentiveValue)
    SELECT
        cm.SOID,
        cd.ProductID,
        ISNULL(cd.Drum,0)    * ISNULL(pd.Drum_UoM,0)
      + ISNULL(cd.Gallon,0)  * ISNULL(pd.Gallon_UoM,0)
      + ISNULL(cd.Quarter,0) * ISNULL(pd.Qtr_UoM,0)                        AS Litres,
        ISNULL(cd.SaleLineValue, 0)                                        AS SaleLineValue,
        (ISNULL(cd.Drum,0)    * ISNULL(pd.Drum_UoM,0)
       + ISNULL(cd.Gallon,0)  * ISNULL(pd.Gallon_UoM,0)
       + ISNULL(cd.Quarter,0) * ISNULL(pd.Qtr_UoM,0)) * ISNULL(pd.Incentive_PKR, 0) AS IncentiveValue
    FROM dbo.Tbl_SalesClaimMaster cm
    INNER JOIN #SOs so ON so.ID = cm.SOID
    INNER JOIN dbo.Tbl_ClaimDetail cd ON cd.ClaimMasterID = cm.ID
    LEFT JOIN  dbo.Tbl_ProductDetail pd ON pd.ID = cd.ProductID
    WHERE cm.DateSelected BETWEEN @DateFrom AND @DateTo
      AND ISNULL(cm.IsActive, 1) = 1;

    CREATE INDEX IX_ClaimLines_SOID ON #ClaimLines (SOID);
    CREATE INDEX IX_ClaimLines_ProductID ON #ClaimLines (ProductID);

    -- ── Housing coverage, materialized once (reused by 2 of the coverage rows) ─
    CREATE TABLE #HousingCoverage (
        SOID                  INT,
        ConstructionStageName NVARCHAR(200) NULL,
        HasCallLogged         BIT
    );
    INSERT INTO #HousingCoverage (SOID, ConstructionStageName, HasCallLogged)
    SELECT
        hv.SOID,
        cs.Name,
        CASE WHEN c.HousingVisitID IS NOT NULL THEN 1 ELSE 0 END
    FROM dbo.Tbl_HousingVisits hv
    INNER JOIN #SOs so ON so.ID = hv.SOID
    LEFT JOIN dbo.Tbl_ConstructionStage cs ON cs.ID = hv.ConstructionStageID
    LEFT JOIN (SELECT DISTINCT HousingVisitID FROM #Calls) c ON c.HousingVisitID = hv.ID
    WHERE CAST(hv.CreatedAt AS DATE) BETWEEN @DateFrom AND @DateTo
      AND ISNULL(hv.IsActive, 1) = 1;

    CREATE INDEX IX_HousingCoverage_SOID ON #HousingCoverage (SOID);

    -- ── Per-SO single-pass aggregates (one row per SO in #SOs) ───────────────
    CREATE TABLE #Tiles (
        SOID              INT PRIMARY KEY,
        SOName            NVARCHAR(200),
        TotalVisits       INT,
        UniqueCustomers   INT,
        OnlineVisits      INT,
        OfflineVisits     INT,
        CallDetailRecords INT,
        RatedCalls        INT,
        AvgCallRating     DECIMAL(5,2),
        ClaimSales        DECIMAL(18,2),
        ClaimLitres       DECIMAL(18,2),
        IncentiveValue    DECIMAL(18,2),
        NewCustomers      INT,
        TargetAllocation  INT
    );
    INSERT INTO #Tiles (SOID, SOName, TotalVisits, UniqueCustomers, OnlineVisits, OfflineVisits,
                         CallDetailRecords, RatedCalls, AvgCallRating,
                         ClaimSales, ClaimLitres, IncentiveValue, NewCustomers, TargetAllocation)
    SELECT
        so.ID,
        so.Name,
        ISNULL(v.TotalVisits, 0),
        ISNULL(v.UniqueCustomers, 0),
        ISNULL(v.OnlineVisits, 0),
        ISNULL(v.OfflineVisits, 0),
        ISNULL(c.CallDetailRecords, 0),
        ISNULL(c.RatedCalls, 0),
        c.AvgCallRating,
        ISNULL(cl.ClaimSales, 0),
        ISNULL(cl.ClaimLitres, 0),
        ISNULL(cl.IncentiveValue, 0),
        ISNULL(nc.NewCustomers, 0),
        ISNULL(tg.TargetAllocation, 0)
    FROM #SOs so
    LEFT JOIN (
        SELECT SOID,
               COUNT(*)                                                      AS TotalVisits,
               COUNT(DISTINCT CustomerID)                                    AS UniqueCustomers,
               SUM(CASE WHEN OnlineOffline = 1 THEN 1 ELSE 0 END)            AS OnlineVisits,
               SUM(CASE WHEN OnlineOffline = 0 THEN 1 ELSE 0 END)            AS OfflineVisits
        FROM #Visits
        GROUP BY SOID
    ) v ON v.SOID = so.ID
    LEFT JOIN (
        SELECT SOID,
               COUNT(*)                                                                     AS CallDetailRecords,
               SUM(CASE WHEN TRY_CAST(CallRating AS DECIMAL(5,2)) IS NOT NULL THEN 1 ELSE 0 END) AS RatedCalls,
               AVG(TRY_CAST(CallRating AS DECIMAL(5,2)))                                    AS AvgCallRating
        FROM #Calls
        GROUP BY SOID
    ) c ON c.SOID = so.ID
    LEFT JOIN (
        SELECT SOID,
               SUM(SaleLineValue) AS ClaimSales,
               SUM(Litres)        AS ClaimLitres,
               SUM(IncentiveValue) AS IncentiveValue
        FROM #ClaimLines
        GROUP BY SOID
    ) cl ON cl.SOID = so.ID
    LEFT JOIN (
        SELECT r.SaleOfficerID AS SOID, COUNT(*) AS NewCustomers
        FROM dbo.Retailers r
        INNER JOIN #SOs so2 ON so2.ID = r.SaleOfficerID
        WHERE CAST(r.CreatedDate AS DATE) BETWEEN @DateFrom AND @DateTo
          AND ISNULL(r.IsDeleted, 0) = 0
        GROUP BY r.SaleOfficerID
    ) nc ON nc.SOID = so.ID
    LEFT JOIN (
        SELECT k.SOID, k.TotalTarget AS TargetAllocation
        FROM (
            SELECT SOID, TotalTarget,
                   ROW_NUMBER() OVER (PARTITION BY SOID ORDER BY CreatedOn DESC, ID DESC) AS rn
            FROM dbo.Tbl_KPITargetsRegionWise
            WHERE SOID IN (SELECT ID FROM #SOs)
        ) k
        WHERE k.rn = 1
    ) tg ON tg.SOID = so.ID;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 1: Headline KPI tiles (one row per SO)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT
        SOID,
        SOName,
        @DateFrom          AS DateFrom,
        @DateTo            AS DateTo,
        TotalVisits,
        UniqueCustomers,
        ClaimSales,
        ClaimLitres,
        CallDetailRecords,
        RatedCalls,
        AvgCallRating,
        TargetAllocation
    FROM #Tiles
    ORDER BY SOName;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 2: Visit coverage & site status (per SO)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT SOID, 'Online visits' AS KPIName, OnlineVisits AS KPIResult, 1 AS SortOrder FROM #Tiles
    UNION ALL
    SELECT SOID, 'Offline visits', OfflineVisits, 2 FROM #Tiles
    UNION ALL
    SELECT SOID, 'New customers', NewCustomers, 3 FROM #Tiles
    UNION ALL
    SELECT t.SOID, 'Sites marked Applying Brighto',
           (SELECT COUNT(*) FROM #HousingCoverage hc
            WHERE hc.SOID = t.SOID
              AND (hc.ConstructionStageName LIKE '%Applying%Brighto%'
                OR hc.ConstructionStageName LIKE '%Applied%Brighto%')), 4
    FROM #Tiles t
    UNION ALL
    SELECT t.SOID, 'Visits with customer call logged',
           (SELECT COUNT(*) FROM #HousingCoverage hc WHERE hc.SOID = t.SOID AND hc.HasCallLogged = 1), 5
    FROM #Tiles t
    UNION ALL
    SELECT SOID, 'Claim value (all claim rows)', ClaimSales, 6 FROM #Tiles
    UNION ALL
    SELECT SOID, 'Incentive value', IncentiveValue, 7 FROM #Tiles
    ORDER BY SOID, SortOrder;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 3: Top 10 visited customers per SO (all visit types)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT SOID, CustomerSite, Visits, LastVisit
    FROM (
        SELECT
            v.SOID,
            ISNULL(r.ShopName, 'Unknown')   AS CustomerSite,
            COUNT(*)                        AS Visits,
            MAX(v.VisitDate)                AS LastVisit,
            ROW_NUMBER() OVER (PARTITION BY v.SOID ORDER BY COUNT(*) DESC) AS rn
        FROM #Visits v
        LEFT JOIN dbo.Retailers r ON r.ID = v.CustomerID
        WHERE v.CustomerID IS NOT NULL
        GROUP BY v.SOID, ISNULL(r.ShopName, 'Unknown')
    ) x
    WHERE rn <= 10
    ORDER BY SOID, Visits DESC;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 4: Top 10 visited customers per SO (Housing only)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT SOID, CustomerSite, Visits, LastVisit
    FROM (
        SELECT
            v.SOID,
            ISNULL(r.ShopName, 'Unknown')   AS CustomerSite,
            COUNT(*)                        AS Visits,
            MAX(v.VisitDate)                AS LastVisit,
            ROW_NUMBER() OVER (PARTITION BY v.SOID ORDER BY COUNT(*) DESC) AS rn
        FROM #Visits v
        LEFT JOIN dbo.Retailers r ON r.ID = v.CustomerID
        WHERE v.CustomerID IS NOT NULL AND v.SourceType = 'Housing'
        GROUP BY v.SOID, ISNULL(r.ShopName, 'Unknown')
    ) x
    WHERE rn <= 10
    ORDER BY SOID, Visits DESC;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 5: Top 10 visited customers per SO (Trade only)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT SOID, CustomerSite, Visits, LastVisit
    FROM (
        SELECT
            v.SOID,
            ISNULL(r.ShopName, 'Unknown')   AS CustomerSite,
            COUNT(*)                        AS Visits,
            MAX(v.VisitDate)                AS LastVisit,
            ROW_NUMBER() OVER (PARTITION BY v.SOID ORDER BY COUNT(*) DESC) AS rn
        FROM #Visits v
        LEFT JOIN dbo.Retailers r ON r.ID = v.CustomerID
        WHERE v.CustomerID IS NOT NULL AND v.SourceType = 'Trade'
        GROUP BY v.SOID, ISNULL(r.ShopName, 'Unknown')
    ) x
    WHERE rn <= 10
    ORDER BY SOID, Visits DESC;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 6: Top 10 products by claim sales (per SO)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT SOID, ProductName, Litres, SaleValue
    FROM (
        SELECT
            cl.SOID,
            ISNULL(pd.Product_Desc, 'Unknown') AS ProductName,
            SUM(cl.Litres)                     AS Litres,
            SUM(cl.SaleLineValue)               AS SaleValue,
            ROW_NUMBER() OVER (PARTITION BY cl.SOID ORDER BY SUM(cl.SaleLineValue) DESC) AS rn
        FROM #ClaimLines cl
        LEFT JOIN dbo.Tbl_ProductDetail pd ON pd.ID = cl.ProductID
        GROUP BY cl.SOID, ISNULL(pd.Product_Desc, 'Unknown')
    ) x
    WHERE rn <= 10
    ORDER BY SOID, SaleValue DESC;

    -- ═══════════════════════════════════════════════════════════════════════
    -- Result set 7: Call outcomes per SO (Nature of call)
    -- ═══════════════════════════════════════════════════════════════════════
    SELECT SOID, NatureOfCall, Records
    FROM (
        SELECT
            c.SOID,
            ISNULL(NULLIF(c.NatureOfCall, ''), 'Not recorded') AS NatureOfCall,
            COUNT(*)                                            AS Records,
            ROW_NUMBER() OVER (PARTITION BY c.SOID ORDER BY COUNT(*) DESC) AS rn
        FROM #Calls c
        GROUP BY c.SOID, ISNULL(NULLIF(c.NatureOfCall, ''), 'Not recorded')
    ) x
    WHERE rn <= 10
    ORDER BY SOID, Records DESC;

    DROP TABLE #SOs;
    DROP TABLE #Visits;
    DROP TABLE #Calls;
    DROP TABLE #ClaimLines;
    DROP TABLE #HousingCoverage;
    DROP TABLE #Tiles;
END
GO

-- ── Test ─────────────────────────────────────────────────────────────────────
-- Single SO (existing path, unchanged):
-- EXEC dbo.usp_GetSalesOfficerKPIScorecard
--     @SOID = 12459, @DateFrom = '2026-11-01', @DateTo = '2026-12-04'
--
-- ALL Sales Officers under a Regional Head (new path):
-- EXEC dbo.usp_GetSalesOfficerKPIScorecard
--     @RegionalHeadID = 7, @DateFrom = '2026-11-01', @DateTo = '2026-12-04'
