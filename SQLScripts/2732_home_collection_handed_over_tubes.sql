-- =============================================================================================================
-- 2732: Home Collection - tubes already handed over belong to the lab, even while a further visit of the booking is open
--
--   When a visit cannot collect every tube, the app books a further visit for the rest. Until now the whole booking was held by
--   its LATEST visit (fn_LabHomeCollectionHold), so tubes the lab already had went back to "With phlebotomist" and no result
--   could be entered until the further visit was handed over too. Now it goes tube by tube (fn_LabHomeCollectedTubes, 2731):
--   a tube is held only until the visit it was collected on is handed over.
--
--   Sample Collection   GetHeaderList, GetDetail: the handed-over tubes are Collected, the rest as before (held or pending).
--                       UpdateStatus, UpdateProfileStatus: a handed-over tube can be corrected. CollectAll is not changed.
--   Report entry        GetHeaderList, GetDetail, SaveEntry: the bill comes with its handed-over tubes only; a tube still with
--                       the phlebotomist is not listed and takes no result.
--   Phlebotomist App    Visit_Get, Visit_List: a visit does not list tubes collected on another visit of the booking.
--                       Handover_Create: nor are they put on the manifest a second time.
--   Bookings with one visit, Lab orders, and branches without the app: nothing changes.
--
--   Run after 2731. The procedures are patched from their live text (nothing else in them changes). Safe to re-run.
-- =============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID('dbo.fn_LabHomeCollectedTubes') IS NULL
BEGIN
    RAISERROR('2732: run 2731_sample_collection_with_phlebotomists.sql first.', 16, 1);
    SET NOEXEC ON;
END
GO
SET XACT_ABORT ON;
SET NOCOUNT ON;
DECLARE @p TABLE (Id INT IDENTITY PRIMARY KEY, Obj SYSNAME NOT NULL, F NVARCHAR(MAX) NOT NULL, T NVARCHAR(MAX) NOT NULL, What NVARCHAR(100) NOT NULL);
INSERT @p VALUES (N'usp_SampleCollection_GetHeaderList',
N'        sc.Laborderid                                                AS LabOrderId,
        ISNULL(sc.CollectionstatusID, 1)',
N'        sc.Laborderid                                                AS LabOrderId,
        sc.samplecollectionID                                        AS SampleCollectionId,   -- 2732
        ISNULL(sc.CollectionstatusID, 1)',
N'staged tests');
INSERT @p VALUES (N'usp_SampleCollection_GetHeaderList',
N'        CASE WHEN hold.Msg IS NOT NULL THEN agg.CollectedCount ELSE 0 END AS WithPhlebotomistCount,',
N'        -- 2732: tube by tube - a tube of a visit already handed over is collected, even while a further visit is open (rel.Tubes)
        CASE WHEN hold.Msg IS NOT NULL THEN agg.CollectedCount - rel.Tubes ELSE 0 END AS WithPhlebotomistCount,',
N'with phlebotomist');
INSERT @p VALUES (N'usp_SampleCollection_GetHeaderList',
N'        CASE WHEN hold.Msg IS NOT NULL THEN 0 ELSE agg.CollectedCount END AS CollectedCount,
        CASE WHEN hold.Msg IS NOT NULL THEN agg.PendingCount + agg.CollectedCount ELSE agg.PendingCount END AS PendingCount,',
N'        CASE WHEN hold.Msg IS NOT NULL THEN rel.Tubes ELSE agg.CollectedCount END AS CollectedCount,
        CASE WHEN hold.Msg IS NOT NULL THEN agg.PendingCount + agg.CollectedCount - rel.Tubes ELSE agg.PendingCount END AS PendingCount,',
N'counts');
INSERT @p VALUES (N'usp_SampleCollection_GetHeaderList',
N'            WHEN hold.Msg IS NOT NULL AND agg.CollectedCount > 0 THEN ''Pending''',
N'            WHEN hold.Msg IS NOT NULL AND agg.CollectedCount > 0 AND rel.Tubes = 0 THEN ''Pending''
            WHEN hold.Msg IS NOT NULL AND rel.Tubes > 0 AND rel.Tubes < agg.TotalTests THEN ''Partially Collected''   -- 2732',
N'overall status');
INSERT @p VALUES (N'usp_SampleCollection_GetHeaderList',
N'    OUTER APPLY (SELECT dbo.fn_LabHomeCollectionHold(lo.LabOrderId) AS Msg) hold',
N'    OUTER APPLY (SELECT dbo.fn_LabHomeCollectionHold(lo.LabOrderId) AS Msg) hold
    -- 2732: of a booking on hold, the tubes already handed over to the lab
    OUTER APPLY (SELECT COUNT(1) AS Tubes
                   FROM dbo.fn_LabHomeCollectedTubes(lo.LabOrderId) ht
                   JOIN #S hs ON hs.LabOrderId = lo.LabOrderId AND hs.SampleCollectionId = ht.SampleCollectionId
                  WHERE hold.Msg IS NOT NULL AND ht.WithLab = 1) rel',
N'handed over tubes');
INSERT @p VALUES (N'usp_SampleCollection_GetDetail',
N'    DECLARE @HeldByPhlebo BIT = CASE WHEN dbo.fn_LabHomeCollectionHold(@LabOrderId) IS NULL THEN 0 ELSE 1 END;',
N'    DECLARE @HeldByPhlebo BIT = CASE WHEN dbo.fn_LabHomeCollectionHold(@LabOrderId) IS NULL THEN 0 ELSE 1 END;
    -- 2732: but a tube of a visit already handed over is the lab''s, even while a further visit of the booking is open
    DECLARE @WithLab TABLE (SampleCollectionId BIGINT NOT NULL PRIMARY KEY);
    IF @HeldByPhlebo = 1
        INSERT INTO @WithLab (SampleCollectionId) SELECT ht.SampleCollectionId FROM dbo.fn_LabHomeCollectedTubes(@LabOrderId) ht WHERE ht.WithLab = 1;',
N'handed over tubes');
INSERT @p VALUES (N'usp_SampleCollection_GetDetail',
N'        CASE WHEN @HeldByPhlebo = 1 AND sc.CollectionstatusID = 2 THEN 1 ELSE ISNULL(sc.CollectionstatusID, 1) END AS CollectionstatusID,',
N'        CASE WHEN @HeldByPhlebo = 1 AND sc.CollectionstatusID = 2 AND wl.SampleCollectionId IS NULL THEN 1 ELSE ISNULL(sc.CollectionstatusID, 1) END AS CollectionstatusID,',
N'status id');
INSERT @p VALUES (N'usp_SampleCollection_GetDetail',
N'        CASE WHEN @HeldByPhlebo = 1 AND sc.CollectionstatusID = 2 THEN N''With phlebotomist'' ELSE',
N'        CASE WHEN @HeldByPhlebo = 1 AND sc.CollectionstatusID = 2 AND wl.SampleCollectionId IS NULL THEN N''With phlebotomist'' ELSE',
N'status name');
INSERT @p VALUES (N'usp_SampleCollection_GetDetail',
N'        CAST(CASE WHEN @HeldByPhlebo = 1 AND sc.CollectionstatusID = 2 THEN 1 ELSE 0 END AS BIT) AS AwaitingHandover,',
N'        CAST(CASE WHEN @HeldByPhlebo = 1 AND sc.CollectionstatusID = 2 AND wl.SampleCollectionId IS NULL THEN 1 ELSE 0 END AS BIT) AS AwaitingHandover,',
N'awaiting handover');
INSERT @p VALUES (N'usp_SampleCollection_GetDetail',
N'    LEFT JOIN dbo.Users u ON u.Id = sc.ModifiedBy
    WHERE sc.Laborderid = @LabOrderId',
N'    LEFT JOIN dbo.Users u ON u.Id = sc.ModifiedBy
    LEFT JOIN @WithLab wl ON wl.SampleCollectionId = sc.samplecollectionID   -- 2732
    WHERE sc.Laborderid = @LabOrderId',
N'join');
INSERT @p VALUES (N'usp_SampleCollection_UpdateStatus',
N'        IF @HoldMsg IS NOT NULL BEGIN RAISERROR(@HoldMsg, 16, 1); RETURN; END',
N'        -- 2732: a tube already handed over is the lab''s (its time can be corrected), even while a further visit is open
        IF @HoldMsg IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.fn_LabHomeCollectedTubes(@LabOrderId) ht WHERE ht.SampleCollectionId = @SampleCollectionId AND ht.WithLab = 1)
        BEGIN RAISERROR(@HoldMsg, 16, 1); RETURN; END',
N'hold');
INSERT @p VALUES (N'usp_SampleCollection_UpdateProfileStatus',
N'        IF @HoldMsg IS NOT NULL BEGIN RAISERROR(@HoldMsg, 16, 1); RETURN; END',
N'        -- 2732: a profile whose tubes are all handed over is the lab''s, even while a further visit of the booking is open
        IF @HoldMsg IS NOT NULL AND EXISTS (
            SELECT 1 FROM dbo.SampleCollection sc
              LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
              LEFT JOIN dbo.LabTestCategoryMaster cat ON cat.Category_ID = COALESCE(sc.TestcategoryID, lim.Category_ID)
             WHERE sc.Laborderid = @LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0 AND ISNULL(cat.Is_Sample_Collection_Required, 1) = 1
               AND ((@ProfileId IS NOT NULL AND sc.ProfileId = @ProfileId) OR (@ProfileId IS NULL AND @ProfileName IS NOT NULL AND sc.ProfileName = @ProfileName))
               AND NOT EXISTS (SELECT 1 FROM dbo.fn_LabHomeCollectedTubes(@LabOrderId) ht WHERE ht.SampleCollectionId = sc.samplecollectionID AND ht.WithLab = 1))
        BEGIN RAISERROR(@HoldMsg, 16, 1); RETURN; END',
N'hold');
INSERT @p VALUES (N'usp_LabReporting_GetHeaderList',
N'    WITH EligibleOrders AS (',
N'    -- 2732: the collected tubes this branch does not have yet: Home Collection (Phlebotomist App branch), visit not handed over.
    -- Tube by tube (2419 held the whole bill): tubes of a visit already handed over come for reporting, the rest wait.
    CREATE TABLE #WithPhlebo (SampleCollectionId BIGINT NOT NULL PRIMARY KEY);
    INSERT INTO #WithPhlebo (SampleCollectionId)
    SELECT ht.SampleCollectionId
    FROM (SELECT DISTINCT s0.Laborderid AS LabOrderId
          FROM dbo.SampleCollection s0
          INNER JOIN dbo.LabOrder o0 ON o0.LabOrderId = s0.Laborderid AND o0.CollectionType = ''Home Collection''
          WHERE (s0.BranchID = @BranchId OR s0.TargetBranchID = @BranchId)
            AND s0.CollectionstatusID = 2 AND s0.Is_Active = 1 AND s0.Iscancelled = 0) ho
    CROSS APPLY dbo.fn_LabHomeCollectedTubes(ho.LabOrderId) ht
    WHERE ht.WithLab = 0 AND dbo.fn_LabHomeCollectionHold(ho.LabOrderId) IS NOT NULL;

    WITH EligibleOrders AS (',
N'tubes not here yet');
INSERT @p VALUES (N'usp_LabReporting_GetHeaderList',
N'            SUM(CASE WHEN sc.CollectionstatusID = 2 THEN 1 ELSE 0 END) AS CollectedInHouseTests,',
N'            SUM(CASE WHEN sc.CollectionstatusID = 2 AND wp.SampleCollectionId IS NULL THEN 1 ELSE 0 END) AS CollectedInHouseTests,',
N'collected count');
INSERT @p VALUES (N'usp_LabReporting_GetHeaderList',
N'            MIN(CASE WHEN sc.CollectionstatusID = 2 AND sc.Samplecollectiondate IS NOT NULL',
N'            MIN(CASE WHEN sc.CollectionstatusID = 2 AND wp.SampleCollectionId IS NULL AND sc.Samplecollectiondate IS NOT NULL',
N'collection time');
INSERT @p VALUES (N'usp_LabReporting_GetHeaderList',
N'        INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
        WHERE (
            -- Native non-transferred sample at this branch',
N'        INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
        LEFT JOIN #WithPhlebo wp ON wp.SampleCollectionId = sc.samplecollectionID
        WHERE (
            -- Native non-transferred sample at this branch',
N'join');
INSERT @p VALUES (N'usp_LabReporting_GetHeaderList',
N'        HAVING SUM(CASE WHEN sc.CollectionstatusID = 2 THEN 1 ELSE 0 END) > 0
           -- 2419: a Home Collection (Phlebotomist App branch) comes for reporting only once it is handed over to the lab
           AND dbo.fn_LabHomeCollectionHold(sc.Laborderid) IS NULL',
N'        -- 2419 / 2732: a Home Collection (Phlebotomist App branch) comes for reporting once a tube of it is handed over to the lab
        HAVING SUM(CASE WHEN sc.CollectionstatusID = 2 AND wp.SampleCollectionId IS NULL THEN 1 ELSE 0 END) > 0',
N'having');
INSERT @p VALUES (N'usp_LabReporting_GetHeaderList',
N'LOWER(LTRIM(RTRIM(@ReportingType))))
        GROUP BY eo.Laborderid',
N'LOWER(LTRIM(RTRIM(@ReportingType))))
          AND NOT EXISTS (SELECT 1 FROM #WithPhlebo wp WHERE wp.SampleCollectionId = sc.samplecollectionID)   -- 2732
        GROUP BY eo.Laborderid',
N'report counts');
INSERT @p VALUES (N'usp_LabReporting_GetDetail',
N'    -- Check if any sample was transferred for this order
',
N'    -- 2732: tubes a phlebotomist still holds (a further home visit of the booking, not handed over yet) are not for reporting
    DECLARE @WithPhlebo TABLE (SampleCollectionId BIGINT NOT NULL PRIMARY KEY);
    IF dbo.fn_LabHomeCollectionHold(@LabOrderId) IS NOT NULL
        INSERT INTO @WithPhlebo (SampleCollectionId)
        SELECT ht.SampleCollectionId FROM dbo.fn_LabHomeCollectedTubes(@LabOrderId) ht WHERE ht.WithLab = 0 AND ht.VisitId IS NOT NULL;

    -- Check if any sample was transferred for this order
',
N'tubes not here yet');
INSERT @p VALUES (N'usp_LabReporting_GetDetail',
N'    LEFT JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
    WHERE sc.Laborderid = @LabOrderId
      AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0
      AND sc.CollectionstatusID IN (2, 3, 4)
',
N'    LEFT JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
    WHERE sc.Laborderid = @LabOrderId
      AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0
      AND sc.CollectionstatusID IN (2, 3, 4)
      AND NOT EXISTS (SELECT 1 FROM @WithPhlebo wp WHERE wp.SampleCollectionId = sc.samplecollectionID)   -- 2732
',
N'overall status');
INSERT @p VALUES (N'usp_LabReporting_GetDetail',
N'    ) prev

    WHERE sc.Laborderid = @LabOrderId
      AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0
      AND sc.CollectionstatusID IN (2, 3, 4)
',
N'    ) prev

    WHERE sc.Laborderid = @LabOrderId
      AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0
      AND sc.CollectionstatusID IN (2, 3, 4)
      AND NOT EXISTS (SELECT 1 FROM @WithPhlebo wp WHERE wp.SampleCollectionId = sc.samplecollectionID)   -- 2732
',
N'tests');
INSERT @p VALUES (N'usp_LabReporting_SaveEntry',
N'    IF @HoldMsg IS NOT NULL BEGIN RAISERROR(@HoldMsg, 16, 1); RETURN; END',
N'    -- 2732: some tubes may be handed over while a further visit is open: those can be entered (each entry is checked below)
    IF @HoldMsg IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.fn_LabHomeCollectedTubes(@LabOrderId) ht WHERE ht.WithLab = 1)
    BEGIN RAISERROR(@HoldMsg, 16, 1); RETURN; END',
N'hold');
INSERT @p VALUES (N'usp_LabReporting_SaveEntry',
N'    -- 2252: a parameter whose internal QC is rejected',
N'    -- 2732: no result for a tube that is not handed over yet
    IF @HoldMsg IS NOT NULL AND EXISTS (
        SELECT 1 FROM #ParsedEntries pe
         WHERE (LTRIM(RTRIM(ISNULL(pe.TestValue, ''''))) <> '''' OR LTRIM(RTRIM(ISNULL(pe.Template_Html, ''''))) <> '''')
           AND NOT EXISTS (SELECT 1 FROM dbo.fn_LabHomeCollectedTubes(@LabOrderId) ht WHERE ht.SampleCollectionId = pe.SamplecollectionID AND ht.WithLab = 1))
    BEGIN RAISERROR(@HoldMsg, 16, 1); RETURN; END

    -- 2252: a parameter whose internal QC is rejected',
N'each entry');
INSERT @p VALUES (N'usp_Phlebo_Visit_Get',
N'     WHERE v.VisitId = @VisitId AND sc.Is_Active = 1 AND sc.Iscancelled = 0 AND ISNULL(cat.Is_Sample_Collection_Required, 1) = 1',
N'     WHERE v.VisitId = @VisitId AND sc.Is_Active = 1 AND sc.Iscancelled = 0 AND ISNULL(cat.Is_Sample_Collection_Required, 1) = 1
       -- 2732: not the tubes collected on another visit of this booking
       AND NOT EXISTS (SELECT 1 FROM dbo.fn_LabHomeCollectedTubes(v.LabOrderId) ht WHERE ht.SampleCollectionId = sc.samplecollectionID AND ht.VisitId <> v.VisitId)',
N'tubes of the visit');
INSERT @p VALUES (N'usp_Phlebo_Visit_List',
N'                   WHERE sc.Laborderid = o.LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0) t',
N'                   WHERE sc.Laborderid = o.LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0
                     -- 2732: not the tubes collected on another visit of this booking
                     AND NOT EXISTS (SELECT 1 FROM dbo.fn_LabHomeCollectedTubes(o.LabOrderId) ht WHERE ht.SampleCollectionId = sc.samplecollectionID AND ht.VisitId <> v.VisitId)) t',
N'tests of the visit');
INSERT @p VALUES (N'usp_Phlebo_Handover_Create',
N'              JOIN dbo.SampleCollection sc ON sc.Laborderid = v.LabOrderId
             WHERE',
N'              JOIN dbo.SampleCollection sc ON sc.Laborderid = v.LabOrderId
              -- 2732: only the tubes of this visit; not those of another visit of the booking, handed over on its own manifest
             CROSS APPLY dbo.fn_LabHomeCollectedTubes(v.LabOrderId) ht
             WHERE ht.SampleCollectionId = sc.samplecollectionID AND (ht.VisitId = v.VisitId OR (ht.VisitId IS NULL AND ht.WithLab = 0)) AND',
N'manifest');

UPDATE @p SET F = REPLACE(F, NCHAR(13), N''), T = REPLACE(T, NCHAR(13), N'');
DECLARE @obj SYSNAME, @d NVARCHAR(MAX), @d0 NVARCHAR(MAX), @id INT, @f NVARCHAR(MAX), @t NVARCHAR(MAX), @msg NVARCHAR(400), @c INT;
BEGIN TRAN;
DECLARE o CURSOR LOCAL STATIC FOR SELECT Obj FROM @p GROUP BY Obj ORDER BY MIN(Id);
OPEN o; FETCH NEXT FROM o INTO @obj;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @d = (SELECT REPLACE(definition, NCHAR(13), N'') FROM sys.sql_modules WHERE object_id = OBJECT_ID(N'dbo.' + @obj));
    IF @d IS NULL BEGIN SET @msg = N'2732: dbo.' + @obj + N' is missing.'; THROW 51000, @msg, 1; END
    SET @d0 = @d; SET @id = 0;
    WHILE 1 = 1
    BEGIN
        SELECT TOP (1) @id = Id, @f = F, @t = T FROM @p WHERE Obj = @obj AND Id > @id ORDER BY Id;
        IF @@ROWCOUNT = 0 BREAK;
        IF CHARINDEX(@t, @d) > 0 CONTINUE;   -- already applied
        SET @c = (DATALENGTH(@d) - DATALENGTH(REPLACE(@d, @f, N''))) / DATALENGTH(@f);
        IF @c <> 1
        BEGIN
            SET @msg = CONCAT(N'2732: dbo.', @obj, N' is not the expected version (', (SELECT What FROM @p WHERE Id = @id), N', found ', @c, N' times) - nothing changed.');
            THROW 51000, @msg, 1;
        END
        SET @d = REPLACE(@d, @f, @t);
    END
    IF @d = @d0 PRINT N'2732: ' + @obj + N' - already applied.';
    ELSE
    BEGIN
        IF @d NOT LIKE N'%CREATE OR ALTER%' SET @d = STUFF(@d, CHARINDEX(N'CREATE', @d), 6, N'CREATE OR ALTER');
        EXEC sys.sp_executesql @d;
        PRINT N'2732: ' + @obj + N' - updated.';
    END
    FETCH NEXT FROM o INTO @obj;
END
CLOSE o; DEALLOCATE o;
COMMIT;
PRINT '2732 handed-over tubes - done.';
GO
SET NOEXEC OFF;
GO
