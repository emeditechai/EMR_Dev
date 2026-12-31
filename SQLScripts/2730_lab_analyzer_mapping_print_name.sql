-- =============================================================================================================
-- 2730: Analyser Test Mapping - "Print Analyser Name" (Yes / No) for each mapping.
--   tbl_lab_analyzer_test_mapping.Print_Analyzer_Name   Yes for what is mapped already and for a new mapping
--   usp_LabReporting_GetDetail   the numeric report names the analyser only when it is Yes
--   Mapping list / add / edit / bulk upload / copy, and copy of a connection to a branch, carry it.
--   Needs 2727 and 2729. The procedures are patched from their live text (nothing else in them changes). Safe to re-run;
--   run it again if 2727 is ever run again, as that puts its own version of the mapping procedures back.
-- =============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF ISNULL(CHARINDEX(N'AS AnalyzerNames', OBJECT_DEFINITION(OBJECT_ID('dbo.usp_LabReporting_GetDetail'))), 0) = 0
BEGIN
    RAISERROR('2730: run 2727 and 2729_lab_report_analyser_name.sql first.', 16, 1);
    SET NOEXEC ON;
END
GO
IF COL_LENGTH('dbo.tbl_lab_analyzer_test_mapping', 'Print_Analyzer_Name') IS NULL
    ALTER TABLE dbo.tbl_lab_analyzer_test_mapping ADD Print_Analyzer_Name BIT NOT NULL CONSTRAINT DF_lab_analyzer_map_Print DEFAULT 1;
GO
SET XACT_ABORT ON;
SET NOCOUNT ON;
DECLARE @p TABLE (Id INT IDENTITY PRIMARY KEY, Obj SYSNAME NOT NULL, F NVARCHAR(MAX) NOT NULL, T NVARCHAR(MAX) NOT NULL, What NVARCHAR(100) NOT NULL);
INSERT @p VALUES (N'usp_LabReporting_GetDetail',
N'am.IsDeleted = 0 AND am.Status = 1',
N'am.IsDeleted = 0 AND am.Status = 1 AND am.Print_Analyzer_Name = 1',
N'report: only when switched on');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_GetList',
N'm.Send_In_Order, m.Status, m.CreatedDate',
N'm.Send_In_Order, m.Print_Analyzer_Name, m.Status, m.CreatedDate',
N'column');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_GetById',
N'm.Send_In_Order, m.Status, m.CreatedDate',
N'm.Send_In_Order, m.Print_Analyzer_Name, m.Status, m.CreatedDate',
N'column');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_Upsert',
N'    @Status                BIT = 1,
',
N'    @Print_Analyzer_Name   BIT = NULL,                      -- 2730: NULL keeps what is saved (new: 1)
    @Status                BIT = 1,
',
N'parameter');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_Upsert',
N'Decimal_Places, Send_In_Order, Status, CreatedBy)',
N'Decimal_Places, Send_In_Order, Print_Analyzer_Name, Status, CreatedBy)',
N'insert columns');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_Upsert',
N'@Decimal_Places, @Send_In_Order, @Status, @UserId);',
N'@Decimal_Places, @Send_In_Order, ISNULL(@Print_Analyzer_Name, 1), @Status, @UserId);',
N'insert values');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_Upsert',
N'            Status = @Status, ModifiedBy = @UserId',
N'            Print_Analyzer_Name = ISNULL(@Print_Analyzer_Name, Print_Analyzer_Name),
            Status = @Status, ModifiedBy = @UserId',
N'update');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_BulkUpsert',
N'Decimals TINYINT NULL, SendInOrder BIT NULL,',
N'Decimals TINYINT NULL, SendInOrder BIT NULL, PrintAnalyzerName BIT NULL,',
N'bulk rows');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_BulkUpsert',
N'INSERT INTO #Rows (RowNo, AnalyzerTestCode, TestCode, UnitName, Factor, Decimals, SendInOrder)',
N'INSERT INTO #Rows (RowNo, AnalyzerTestCode, TestCode, UnitName, Factor, Decimals, SendInOrder, PrintAnalyzerName)',
N'bulk read');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_BulkUpsert',
N'           CASE WHEN LOWER(ISNULL(JSON_VALUE(j.value, ''$.SendInOrder''), ''true'')) IN (''false'',''0'',''no'',''n'') THEN 0 ELSE 1 END',
N'           CASE WHEN LOWER(ISNULL(JSON_VALUE(j.value, ''$.SendInOrder''), ''true'')) IN (''false'',''0'',''no'',''n'') THEN 0 ELSE 1 END,
           CASE WHEN LOWER(JSON_VALUE(j.value, ''$.PrintAnalyzerName'')) IN (''false'',''0'',''no'',''n'') THEN 0 WHEN NULLIF(JSON_VALUE(j.value, ''$.PrintAnalyzerName''), '''') IS NOT NULL THEN 1 END',
N'bulk value');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_BulkUpsert',
N'        ON m.Connection_Id = @ConnectionId AND m.Analyzer_Test_Code = r.AnalyzerTestCode AND m.IsDeleted = 0;
',
N'        ON m.Connection_Id = @ConnectionId AND m.Analyzer_Test_Code = r.AnalyzerTestCode AND m.IsDeleted = 0;

    -- 2730: a sheet without "Print Analyser Name" keeps what is saved; a new code prints
    UPDATE r SET PrintAnalyzerName = ISNULL(m.Print_Analyzer_Name, 1)
    FROM #Rows r
    LEFT JOIN dbo.tbl_lab_analyzer_test_mapping m ON m.Mapping_Id = r.ExistingMappingId
    WHERE r.PrintAnalyzerName IS NULL;
',
N'bulk default');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_BulkUpsert',
N'Send_In_Order = r.SendInOrder, Status = 1,',
N'Send_In_Order = r.SendInOrder, Print_Analyzer_Name = r.PrintAnalyzerName, Status = 1,',
N'bulk update');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_BulkUpsert',
N'Decimal_Places, Send_In_Order, Status, CreatedBy)',
N'Decimal_Places, Send_In_Order, Print_Analyzer_Name, Status, CreatedBy)',
N'insert columns');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_BulkUpsert',
N'r.Decimals, r.SendInOrder, 1, @UserId',
N'r.Decimals, r.SendInOrder, r.PrintAnalyzerName, 1, @UserId',
N'bulk insert');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_BulkUpsert',
N'Factor, Decimals, SendInOrder, Outcome, Message FROM #Rows',
N'Factor, Decimals, SendInOrder, PrintAnalyzerName, Outcome, Message FROM #Rows',
N'bulk result');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_Copy',
N'Decimal_Places = s.Decimal_Places, Status = s.Status,',
N'Decimal_Places = s.Decimal_Places, Print_Analyzer_Name = s.Print_Analyzer_Name, Status = s.Status,',
N'copy update');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_Copy',
N'Decimal_Places, Send_In_Order, Status, CreatedBy)',
N'Decimal_Places, Send_In_Order, Print_Analyzer_Name, Status, CreatedBy)',
N'insert columns');
INSERT @p VALUES (N'usp_Api_LabAnalyzerMapping_Copy',
N'           s.Status, @UserId',
N'           s.Print_Analyzer_Name, s.Status, @UserId',
N'copy insert');
INSERT @p VALUES (N'usp_Api_LabAnalyzerConnection_CopyToBranch',
N'Decimal_Places, Send_In_Order, Status, CreatedBy)',
N'Decimal_Places, Send_In_Order, Print_Analyzer_Name, Status, CreatedBy)',
N'insert columns');
INSERT @p VALUES (N'usp_Api_LabAnalyzerConnection_CopyToBranch',
N'm.Send_In_Order, m.Status, @UserId',
N'm.Send_In_Order, m.Print_Analyzer_Name, m.Status, @UserId',
N'copy to branch');

UPDATE @p SET F = REPLACE(F, NCHAR(13), N''), T = REPLACE(T, NCHAR(13), N'');
DECLARE @obj SYSNAME, @d NVARCHAR(MAX), @d0 NVARCHAR(MAX), @id INT, @f NVARCHAR(MAX), @t NVARCHAR(MAX), @msg NVARCHAR(400), @c INT;
BEGIN TRAN;
DECLARE o CURSOR LOCAL STATIC FOR SELECT Obj FROM @p GROUP BY Obj ORDER BY MIN(Id);
OPEN o; FETCH NEXT FROM o INTO @obj;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @d = (SELECT REPLACE(definition, NCHAR(13), N'') FROM sys.sql_modules WHERE object_id = OBJECT_ID(N'dbo.' + @obj));
    IF @d IS NULL BEGIN SET @msg = N'2730: dbo.' + @obj + N' is missing.'; THROW 51000, @msg, 1; END
    SET @d0 = @d; SET @id = 0;
    WHILE 1 = 1
    BEGIN
        SELECT TOP (1) @id = Id, @f = F, @t = T FROM @p WHERE Obj = @obj AND Id > @id ORDER BY Id;
        IF @@ROWCOUNT = 0 BREAK;
        IF CHARINDEX(@t, @d) > 0 CONTINUE;   -- already applied
        SET @c = (DATALENGTH(@d) - DATALENGTH(REPLACE(@d, @f, N''))) / DATALENGTH(@f);
        IF @c <> 1
        BEGIN
            SET @msg = CONCAT(N'2730: dbo.', @obj, N' is not the expected version (', (SELECT What FROM @p WHERE Id = @id), N', found ', @c, N' times) - nothing changed.');
            THROW 51000, @msg, 1;
        END
        SET @d = REPLACE(@d, @f, @t);
    END
    IF @d = @d0 PRINT N'2730: ' + @obj + N' - already applied.';
    ELSE
    BEGIN
        IF @d NOT LIKE N'%CREATE OR ALTER%' SET @d = STUFF(@d, CHARINDEX(N'CREATE', @d), 6, N'CREATE OR ALTER');
        EXEC sys.sp_executesql @d;
        PRINT N'2730: ' + @obj + N' - updated.';
    END
    FETCH NEXT FROM o INTO @obj;
END
CLOSE o; DEALLOCATE o;
COMMIT;
PRINT '2730 print analyser name - done.';
GO
SET NOEXEC OFF;
GO
