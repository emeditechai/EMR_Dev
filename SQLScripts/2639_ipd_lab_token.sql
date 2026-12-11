-- ============================================================================================================
-- 2639 IPD LAB tokens: own daily series IPD-<BranchCode>-0001 (2026-12-11)
--   An IPD LAB / radiology order (LabOrder.IsIPD = 1, SQLScripts/2637) used to take the next LAB counter token
--   (LAB-HO-0004). It now takes the next token of its own daily series, IPD-HO-0001, IPD-HO-0002, ... (OPDTokenSequence,
--   ModuleCode 'IPD_LAB'), as B2B orders have theirs (B2B-LAB-HO-0001, ModuleCode 'B2B_LAB'). LAB counter (B2C) and B2B
--   tokens are unchanged. Tokens already given are kept.
--   usp_LAB_GetNextIpdTokenNo  new
--   usp_LAB_AssignTokenOnPayment  IsIPD = 1 -> usp_LAB_GetNextIpdTokenNo (patched from the live definition; nothing else changed)
-- Run after 2637. Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO
IF COL_LENGTH('dbo.LabOrder', 'IsIPD') IS NULL THROW 51501, 'Run SQLScripts/2637 first (LabOrder.IsIPD).', 1;
GO

CREATE OR ALTER PROCEDURE dbo.usp_LAB_GetNextIpdTokenNo
    @BranchId  INT,
    @TokenDate DATE          = NULL,
    @TokenNo   NVARCHAR(20)  OUTPUT
AS
BEGIN
    -- 2639: IPD LAB token, its own daily series per branch (IPD-<BranchCode>-0001), as usp_LAB_GetNextTokenNo does for LAB
    SET NOCOUNT ON;
    SET @TokenDate = ISNULL(@TokenDate, CAST(GETDATE() AS DATE));

    DECLARE @BranchCode NVARCHAR(20);
    SELECT @BranchCode = UPPER(LTRIM(RTRIM(BranchCode))) FROM dbo.BranchMaster WHERE BranchID = @BranchId;
    IF @BranchCode IS NULL SET @BranchCode = 'BR';

    DECLARE @NewSeq INT = 0;

    UPDATE dbo.OPDTokenSequence WITH (UPDLOCK, ROWLOCK, SERIALIZABLE)
    SET @NewSeq = LastSeq = LastSeq + 1
    WHERE BranchId = @BranchId AND TokenDate = @TokenDate AND ModuleCode = 'IPD_LAB';

    IF @@ROWCOUNT = 0
    BEGIN
        BEGIN TRY
            INSERT INTO dbo.OPDTokenSequence (BranchId, TokenDate, ModuleCode, LastSeq, CompanyId)
            VALUES (@BranchId, @TokenDate, 'IPD_LAB', 1, ISNULL((SELECT CompanyId FROM dbo.BranchMaster WHERE BranchId = @BranchId), 1));
            SET @NewSeq = 1;
        END TRY
        BEGIN CATCH
            IF ERROR_NUMBER() = 2627 OR ERROR_NUMBER() = 2601
            BEGIN
                UPDATE dbo.OPDTokenSequence WITH (UPDLOCK, ROWLOCK, SERIALIZABLE)
                SET @NewSeq = LastSeq = LastSeq + 1
                WHERE BranchId = @BranchId AND TokenDate = @TokenDate AND ModuleCode = 'IPD_LAB';
            END
            ELSE THROW;
        END CATCH
    END

    SET @TokenNo = 'IPD-' + @BranchCode + '-' + RIGHT('0000' + CAST(@NewSeq AS VARCHAR(10)), 4);
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_LAB_AssignTokenOnPayment
    @LabOrderId     INT,
    @TokenNo        NVARCHAR(50)  OUTPUT
AS
BEGIN
    -- Separate token series: B2B (usp_B2B_LAB_GetNextTokenNo) and, 2639, IPD (usp_LAB_GetNextIpdTokenNo)
    SET NOCOUNT ON;

    DECLARE @BranchId        INT;
    DECLARE @AppointmentDate DATE;
    DECLARE @ExistingToken   NVARCHAR(50);
    DECLARE @IsB2B           BIT = 0;
    DECLARE @IsIPD           BIT = 0;

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT  @BranchId        = BranchId,
                @AppointmentDate = CAST(ISNULL(BookingDate, OrderDate) AS DATE),
                @ExistingToken   = TokenNo,
                @IsB2B           = ISNULL(IsB2B, 0),
                @IsIPD           = ISNULL(IsIPD, 0)
        FROM    dbo.LabOrder WITH (UPDLOCK, ROWLOCK)
        WHERE   LabOrderId = @LabOrderId;

        IF @ExistingToken IS NOT NULL
        BEGIN
            SET @TokenNo = @ExistingToken;

            -- Sync SampleCollection TokenNo
            UPDATE dbo.SampleCollection
            SET TokenNo = @ExistingToken
            WHERE Laborderid = @LabOrderId AND (TokenNo IS NULL OR TokenNo <> @ExistingToken);

            COMMIT TRANSACTION;
            RETURN;
        END

        -- Generate new token
        IF @IsIPD = 1
        BEGIN
            EXEC dbo.usp_LAB_GetNextIpdTokenNo @BranchId, @AppointmentDate, @TokenNo OUTPUT;
        END
        ELSE IF @IsB2B = 1
        BEGIN
            EXEC dbo.usp_B2B_LAB_GetNextTokenNo @BranchId, @AppointmentDate, @TokenNo OUTPUT;
        END
        ELSE
        BEGIN
            EXEC dbo.usp_LAB_GetNextTokenNo @BranchId, @AppointmentDate, @TokenNo OUTPUT;
        END

        UPDATE dbo.LabOrder
        SET    TokenNo = @TokenNo
        WHERE  LabOrderId = @LabOrderId;

        -- Sync SampleCollection TokenNo
        UPDATE dbo.SampleCollection
        SET TokenNo = @TokenNo
        WHERE Laborderid = @LabOrderId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
