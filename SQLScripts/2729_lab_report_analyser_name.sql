-- =============================================================================================================
-- 2729: Numeric lab report - "Investigation was performed on <analyser>" under the test name.
--   usp_LabReporting_GetDetail   + AnalyzerNames: the analyser(s) the test is mapped to (LAB > Analyser Test Mapping) at the
--   branch that tests the sample (the receiving branch of a transferred sample). NULL when not mapped, or sent to an outside lab.
--   The mapping decides: a connection that is switched off still names its analyser; a deleted or inactive mapping does not.
--   Needs 2726 and 2727. The procedure is patched from its live text (nothing else in it changes). Safe to re-run.
-- =============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID('dbo.tbl_lab_analyzer_test_mapping') IS NULL
BEGIN
    RAISERROR('2729: run 2727_lab_analyzer_interface_core.sql first.', 16, 1);
    SET NOEXEC ON;
END
GO
SET XACT_ABORT ON;
SET NOCOUNT ON;
DECLARE @p TABLE (Id INT IDENTITY PRIMARY KEY, Obj SYSNAME NOT NULL, F NVARCHAR(MAX) NOT NULL, T NVARCHAR(MAX) NOT NULL, What NVARCHAR(100) NOT NULL);
INSERT @p VALUES (N'usp_LabReporting_GetDetail',
N'        ref.Comment_Html AS CommentHtml,       -- 2726: "Comment" on the numeric report',
N'        ref.Comment_Html AS CommentHtml,       -- 2726: "Comment" on the numeric report
        -- 2729: the analyser(s) mapped to the test at the branch that tests the sample
        (SELECT STRING_AGG(x.Analyzer_Name, N'', '') WITHIN GROUP (ORDER BY x.Analyzer_Name)
         FROM (SELECT DISTINCT an.Analyzer_Name
               FROM dbo.tbl_lab_analyzer_test_mapping am
               INNER JOIN dbo.tbl_lab_analyzer_connection ac ON ac.Connection_Id = am.Connection_Id AND ac.IsDeleted = 0
               INNER JOIN dbo.tbl_mst_analyzer an ON an.Analyzer_ID = ac.Analyzer_ID AND an.IsDeleted = 0
               WHERE am.Investigation_Id = sc.InvestigationID AND am.IsDeleted = 0 AND am.Status = 1
                 AND ac.BranchId = CASE WHEN sc.IsTransferred = 1 THEN ISNULL(sc.TargetBranchID, sc.BranchID) ELSE sc.BranchID END
                 AND ISNULL(sc.IsoutSource, 0) = 0) x) AS AnalyzerNames,',
N'result columns');

-- already there (2730 may have added to it since): nothing to do
IF CHARINDEX(N'AS AnalyzerNames', OBJECT_DEFINITION(OBJECT_ID('dbo.usp_LabReporting_GetDetail'))) > 0 DELETE @p;

UPDATE @p SET F = REPLACE(F, NCHAR(13), N''), T = REPLACE(T, NCHAR(13), N'');
DECLARE @obj SYSNAME, @d NVARCHAR(MAX), @d0 NVARCHAR(MAX), @id INT, @f NVARCHAR(MAX), @t NVARCHAR(MAX), @msg NVARCHAR(400), @c INT;
BEGIN TRAN;
DECLARE o CURSOR LOCAL STATIC FOR SELECT Obj FROM @p GROUP BY Obj ORDER BY MIN(Id);
OPEN o; FETCH NEXT FROM o INTO @obj;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @d = (SELECT REPLACE(definition, NCHAR(13), N'') FROM sys.sql_modules WHERE object_id = OBJECT_ID(N'dbo.' + @obj));
    IF @d IS NULL BEGIN SET @msg = N'2729: dbo.' + @obj + N' is missing.'; THROW 51000, @msg, 1; END
    SET @d0 = @d; SET @id = 0;
    WHILE 1 = 1
    BEGIN
        SELECT TOP (1) @id = Id, @f = F, @t = T FROM @p WHERE Obj = @obj AND Id > @id ORDER BY Id;
        IF @@ROWCOUNT = 0 BREAK;
        IF CHARINDEX(@t, @d) > 0 CONTINUE;   -- already applied
        SET @c = (DATALENGTH(@d) - DATALENGTH(REPLACE(@d, @f, N''))) / DATALENGTH(@f);
        IF @c <> 1
        BEGIN
            SET @msg = CONCAT(N'2729: dbo.', @obj, N' is not the expected version (', (SELECT What FROM @p WHERE Id = @id), N', found ', @c, N' times) - nothing changed.');
            THROW 51000, @msg, 1;
        END
        SET @d = REPLACE(@d, @f, @t);
    END
    IF @d = @d0 PRINT N'2729: ' + @obj + N' - already applied.';
    ELSE
    BEGIN
        IF @d NOT LIKE N'%CREATE OR ALTER%' SET @d = STUFF(@d, CHARINDEX(N'CREATE', @d), 6, N'CREATE OR ALTER');
        EXEC sys.sp_executesql @d;
        PRINT N'2729: ' + @obj + N' - updated.';
    END
    FETCH NEXT FROM o INTO @obj;
END
CLOSE o; DEALLOCATE o;
COMMIT;
PRINT '2729 lab report analyser name - done.';
GO
SET NOEXEC OFF;
GO
