-- =============================================================================================================
-- 2726: Numeric lab report - "Note" and "Comment" from the Reference Range Master.
--   usp_LabReporting_GetDetail   + RangeSource (Range Source / Reference Guidelines), CommentHtml (Comment) of the matched range
--   Needs 2725 (column Comment_Html). The procedure is patched from its live text (nothing else in it changes).
--   Safe to re-run.
-- =============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.LabReferenceRangeMaster', 'Comment_Html') IS NULL
BEGIN
    RAISERROR('2726: run 2725_lab_reference_range_comment.sql first.', 16, 1);
    SET NOEXEC ON;
END
GO
SET XACT_ABORT ON;
SET NOCOUNT ON;
DECLARE @p TABLE (Id INT IDENTITY PRIMARY KEY, Obj SYSNAME NOT NULL, F NVARCHAR(MAX) NOT NULL, T NVARCHAR(MAX) NOT NULL, What NVARCHAR(100) NOT NULL);
INSERT @p VALUES (N'usp_LabReporting_GetDetail',
N'        ref.RefRange_ID AS RefRangeId,',
N'        ref.RefRange_ID AS RefRangeId,
        ref.Range_Source AS RangeSource,       -- 2726: "Note" on the numeric report
        ref.Comment_Html AS CommentHtml,       -- 2726: "Comment" on the numeric report',
N'result columns');
INSERT @p VALUES (N'usp_LabReporting_GetDetail',
N'            r.RefRange_ID,
            r.Method_ID AS RefMethodId,',
N'            r.RefRange_ID,
            r.Range_Source,                        -- 2726
            r.Comment_Html,                        -- 2726
            r.Method_ID AS RefMethodId,',
N'matched range');

UPDATE @p SET F = REPLACE(F, NCHAR(13), N''), T = REPLACE(T, NCHAR(13), N'');
DECLARE @obj SYSNAME, @d NVARCHAR(MAX), @d0 NVARCHAR(MAX), @id INT, @f NVARCHAR(MAX), @t NVARCHAR(MAX), @msg NVARCHAR(400), @c INT;
BEGIN TRAN;
DECLARE o CURSOR LOCAL STATIC FOR SELECT Obj FROM @p GROUP BY Obj ORDER BY MIN(Id);
OPEN o; FETCH NEXT FROM o INTO @obj;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @d = (SELECT REPLACE(definition, NCHAR(13), N'') FROM sys.sql_modules WHERE object_id = OBJECT_ID(N'dbo.' + @obj));
    IF @d IS NULL BEGIN SET @msg = N'2726: dbo.' + @obj + N' is missing.'; THROW 51000, @msg, 1; END
    SET @d0 = @d; SET @id = 0;
    WHILE 1 = 1
    BEGIN
        SELECT TOP (1) @id = Id, @f = F, @t = T FROM @p WHERE Obj = @obj AND Id > @id ORDER BY Id;
        IF @@ROWCOUNT = 0 BREAK;
        IF CHARINDEX(@t, @d) > 0 CONTINUE;   -- already applied
        SET @c = (DATALENGTH(@d) - DATALENGTH(REPLACE(@d, @f, N''))) / DATALENGTH(@f);
        IF @c <> 1
        BEGIN
            SET @msg = CONCAT(N'2726: dbo.', @obj, N' is not the expected version (', (SELECT What FROM @p WHERE Id = @id), N', found ', @c, N' times) - nothing changed.');
            THROW 51000, @msg, 1;
        END
        SET @d = REPLACE(@d, @f, @t);
    END
    IF @d = @d0 PRINT N'2726: ' + @obj + N' - already applied.';
    ELSE
    BEGIN
        IF @d NOT LIKE N'%CREATE OR ALTER%' SET @d = STUFF(@d, CHARINDEX(N'CREATE', @d), 6, N'CREATE OR ALTER');
        EXEC sys.sp_executesql @d;
        PRINT N'2726: ' + @obj + N' - updated.';
    END
    FETCH NEXT FROM o INTO @obj;
END
CLOSE o; DEALLOCATE o;
COMMIT;
PRINT '2726 lab report range note and comment - done.';
GO
SET NOEXEC OFF;
GO
