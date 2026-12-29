-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
-- 2719  IPD workflow "Bed cleaned and ready for the next patient": Go opens the bed's cleaning job
--   usp_Api_IpdBed_Board, 4th set (cleaning jobs): + AdmissionId, so IPD > Bed Board > Housekeeping can find and blink the
--   job of the discharged patient the Go came from. Patched from the live procedure; nothing else changes. Safe to re-run.
-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

DECLARE @d NVARCHAR(MAX) = (SELECT definition FROM sys.sql_modules WHERE object_id = OBJECT_ID(N'dbo.usp_Api_IpdBed_Board'));
DECLARE @from NVARCHAR(100) = N'SELECT c.CleaningTaskId, c.BedId, ', @to NVARCHAR(100) = N'SELECT c.CleaningTaskId, c.AdmissionId, c.BedId, ';
IF @d IS NULL
    THROW 51000, '2719: usp_Api_IpdBed_Board is missing (run 2431 / 2645 first).', 1;
IF CHARINDEX(@to, @d) > 0
    PRINT '2719: already applied.';
ELSE IF CHARINDEX(@from, @d) = 0
    THROW 51000, '2719: usp_Api_IpdBed_Board is not the expected version - nothing changed.', 1;
ELSE
BEGIN
    SET @d = REPLACE(@d, @from, @to);
    IF @d NOT LIKE N'%CREATE OR ALTER%' SET @d = STUFF(@d, CHARINDEX(N'CREATE', @d), 6, N'CREATE OR ALTER');
    EXEC sys.sp_executesql @d;
    PRINT '2719: usp_Api_IpdBed_Board - AdmissionId added to the cleaning jobs.';
END
GO
