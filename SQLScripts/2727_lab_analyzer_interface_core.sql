-- =============================================
-- Script : 2727_lab_analyzer_interface_core.sql
-- Purpose: Lab analyser interfacing, phase 1 - Connection master, Test-code mapping master (with bulk
--          upload and copy to another connection / branch), barcode order lookup, raw message log and
--          result staging (review queue). Accepting a result into labentrydetails is a later phase.
-- CAP/NABL: audit columns, soft delete, raw messages are insert-only, every result keeps the raw message it came from.
-- Design : Docs/LabAnalyserInterfacing/Lab_Analyser_Interfacing_Design.docx
-- =============================================

-- 1. TABLES ------------------------------------------------------------------------------------------------

IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'tbl_lab_analyzer_connection' AND schema_id = SCHEMA_ID('dbo'))
BEGIN
    CREATE TABLE dbo.tbl_lab_analyzer_connection
    (
        Connection_Id           INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_tbl_lab_analyzer_connection PRIMARY KEY,
        Connection_Code         NVARCHAR(30)  NOT NULL,
        CompanyId               INT           NOT NULL CONSTRAINT DF_lab_analyzer_conn_Company DEFAULT 1,
        BranchId                INT           NOT NULL,
        Connection_Name         NVARCHAR(150) NOT NULL,
        Analyzer_ID             INT           NOT NULL,
        Protocol                NVARCHAR(10)  NOT NULL,                 -- ASTM / HL7
        Transport               VARCHAR(20)   NOT NULL,                 -- TCP_SERVER / TCP_CLIENT / SERIAL
        Host                    NVARCHAR(200) NULL,
        Port                    INT           NULL,
        Serial_Port             NVARCHAR(50)  NULL,
        Baud_Rate               INT           NULL,
        Data_Bits               TINYINT       NULL,
        Parity                  CHAR(1)       NULL,                     -- N / E / O
        Stop_Bits               TINYINT       NULL,
        Direction               VARCHAR(3)    NOT NULL CONSTRAINT DF_lab_analyzer_conn_Dir DEFAULT 'UNI',   -- UNI / BI
        Driver_Profile          NVARCHAR(100) NULL,
        Profile_Overrides_Json  NVARCHAR(MAX) NULL,
        Log_Mode                VARCHAR(10)   NOT NULL CONSTRAINT DF_lab_analyzer_conn_Log DEFAULT 'ERRORS', -- OFF / ERRORS / FULL
        Status                  BIT           NOT NULL CONSTRAINT DF_lab_analyzer_conn_Status DEFAULT 1,
        IsDeleted               BIT           NOT NULL CONSTRAINT DF_lab_analyzer_conn_Del DEFAULT 0,
        CreatedBy               INT           NULL,
        CreatedDate             DATETIME2     NOT NULL CONSTRAINT DF_lab_analyzer_conn_Created DEFAULT GETDATE(),
        ModifiedBy              INT           NULL,
        ModifiedDate            DATETIME2     NULL,
        CONSTRAINT FK_lab_analyzer_conn_Analyzer FOREIGN KEY (Analyzer_ID) REFERENCES dbo.tbl_mst_analyzer(Analyzer_ID),
        CONSTRAINT FK_lab_analyzer_conn_Branch   FOREIGN KEY (BranchId)    REFERENCES dbo.BranchMaster(BranchID),
        CONSTRAINT CK_lab_analyzer_conn_Protocol  CHECK (Protocol IN ('ASTM','HL7')),
        CONSTRAINT CK_lab_analyzer_conn_Transport CHECK (Transport IN ('TCP_SERVER','TCP_CLIENT','SERIAL')),
        CONSTRAINT CK_lab_analyzer_conn_Direction CHECK (Direction IN ('UNI','BI')),
        CONSTRAINT CK_lab_analyzer_conn_LogMode   CHECK (Log_Mode IN ('OFF','ERRORS','FULL'))
    );
    CREATE UNIQUE INDEX UX_lab_analyzer_conn_Code ON dbo.tbl_lab_analyzer_connection(Connection_Code);
    CREATE UNIQUE INDEX UX_lab_analyzer_conn_Name ON dbo.tbl_lab_analyzer_connection(CompanyId, BranchId, Connection_Name) WHERE IsDeleted = 0;
    CREATE INDEX IX_lab_analyzer_conn_Branch ON dbo.tbl_lab_analyzer_connection(BranchId, Status) WHERE IsDeleted = 0;
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'tbl_lab_analyzer_test_mapping' AND schema_id = SCHEMA_ID('dbo'))
BEGIN
    CREATE TABLE dbo.tbl_lab_analyzer_test_mapping
    (
        Mapping_Id              INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_tbl_lab_analyzer_test_mapping PRIMARY KEY,
        Mapping_Code            NVARCHAR(30)  NOT NULL,
        CompanyId               INT           NOT NULL CONSTRAINT DF_lab_analyzer_map_Company DEFAULT 1,
        Connection_Id           INT           NOT NULL,
        Analyzer_Test_Code      NVARCHAR(50)  NOT NULL,
        Investigation_Id        INT           NOT NULL,
        Unit_Id                 INT           NULL,
        Multiplication_Factor   DECIMAL(18,6) NOT NULL CONSTRAINT DF_lab_analyzer_map_Factor DEFAULT 1,
        Decimal_Places          TINYINT       NULL,
        Send_In_Order           BIT           NOT NULL CONSTRAINT DF_lab_analyzer_map_Send DEFAULT 1,
        Status                  BIT           NOT NULL CONSTRAINT DF_lab_analyzer_map_Status DEFAULT 1,
        IsDeleted               BIT           NOT NULL CONSTRAINT DF_lab_analyzer_map_Del DEFAULT 0,
        CreatedBy               INT           NULL,
        CreatedDate             DATETIME2     NOT NULL CONSTRAINT DF_lab_analyzer_map_Created DEFAULT GETDATE(),
        ModifiedBy              INT           NULL,
        ModifiedDate            DATETIME2     NULL,
        CONSTRAINT FK_lab_analyzer_map_Conn FOREIGN KEY (Connection_Id)    REFERENCES dbo.tbl_lab_analyzer_connection(Connection_Id),
        CONSTRAINT FK_lab_analyzer_map_Inv  FOREIGN KEY (Investigation_Id) REFERENCES dbo.LabInvestigationMaster(Test_ID),
        CONSTRAINT FK_lab_analyzer_map_Unit FOREIGN KEY (Unit_Id)          REFERENCES dbo.LabUnitMaster(Unit_ID),
        CONSTRAINT CK_lab_analyzer_map_Factor CHECK (Multiplication_Factor <> 0)
    );
    CREATE UNIQUE INDEX UX_lab_analyzer_map_Code ON dbo.tbl_lab_analyzer_test_mapping(Mapping_Code);
    CREATE UNIQUE INDEX UX_lab_analyzer_map_ConnCode ON dbo.tbl_lab_analyzer_test_mapping(Connection_Id, Analyzer_Test_Code) WHERE IsDeleted = 0;
    CREATE INDEX IX_lab_analyzer_map_Inv ON dbo.tbl_lab_analyzer_test_mapping(Investigation_Id) WHERE IsDeleted = 0;
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'tbl_lab_analyzer_raw_message' AND schema_id = SCHEMA_ID('dbo'))
BEGIN
    CREATE TABLE dbo.tbl_lab_analyzer_raw_message
    (
        Message_Id          BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_tbl_lab_analyzer_raw_message PRIMARY KEY,
        Connection_Id       INT              NOT NULL,
        Direction           VARCHAR(3)       NOT NULL,                  -- IN / OUT
        Protocol            NVARCHAR(10)     NOT NULL,
        Message_Text        NVARCHAR(MAX)    NOT NULL,
        Agent_Message_Guid  UNIQUEIDENTIFIER NOT NULL,
        Received_At         DATETIME2        NOT NULL CONSTRAINT DF_lab_analyzer_raw_Received DEFAULT GETDATE(),
        Parse_Status        VARCHAR(10)      NOT NULL CONSTRAINT DF_lab_analyzer_raw_Parse DEFAULT 'OK',   -- OK / ERROR
        Parse_Error         NVARCHAR(500)    NULL,
        CONSTRAINT FK_lab_analyzer_raw_Conn FOREIGN KEY (Connection_Id) REFERENCES dbo.tbl_lab_analyzer_connection(Connection_Id),
        CONSTRAINT CK_lab_analyzer_raw_Dir   CHECK (Direction IN ('IN','OUT')),
        CONSTRAINT CK_lab_analyzer_raw_Parse CHECK (Parse_Status IN ('OK','ERROR'))
    );
    CREATE UNIQUE INDEX UX_lab_analyzer_raw_Guid ON dbo.tbl_lab_analyzer_raw_message(Agent_Message_Guid);
    CREATE INDEX IX_lab_analyzer_raw_Conn ON dbo.tbl_lab_analyzer_raw_message(Connection_Id, Received_At DESC);
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'tbl_lab_analyzer_result' AND schema_id = SCHEMA_ID('dbo'))
BEGIN
    CREATE TABLE dbo.tbl_lab_analyzer_result
    (
        Result_Id               BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_tbl_lab_analyzer_result PRIMARY KEY,
        Message_Id              BIGINT        NOT NULL,
        Connection_Id           INT           NOT NULL,
        Sample_Barcode          NVARCHAR(50)  NOT NULL,
        Analyzer_Test_Code      NVARCHAR(50)  NOT NULL,
        Mapping_Id              INT           NULL,
        Investigation_Id        INT           NULL,
        SampleCollection_Id     BIGINT        NULL,
        LabOrderId              INT           NULL,
        PatientId               INT           NULL,
        Result_Value            NVARCHAR(200) NULL,                     -- as sent by the analyser
        Numeric_Value           DECIMAL(18,6) NULL,                     -- after the multiplication factor
        Final_Value             NVARCHAR(200) NULL,                     -- what will be entered (factor and decimals applied)
        Unit                    NVARCHAR(50)  NULL,
        Abnormal_Flag           NVARCHAR(10)  NULL,
        Is_Critical             BIT           NOT NULL CONSTRAINT DF_lab_analyzer_res_Crit DEFAULT 0,
        Instrument_Result_Time  DATETIME2     NULL,
        Status                  VARCHAR(20)   NOT NULL CONSTRAINT DF_lab_analyzer_res_Status DEFAULT 'RECEIVED',
        Reviewed_By             INT           NULL,
        Reviewed_Date           DATETIME2     NULL,
        Reject_Reason           NVARCHAR(300) NULL,
        CreatedDate             DATETIME2     NOT NULL CONSTRAINT DF_lab_analyzer_res_Created DEFAULT GETDATE(),
        CONSTRAINT FK_lab_analyzer_res_Msg  FOREIGN KEY (Message_Id)    REFERENCES dbo.tbl_lab_analyzer_raw_message(Message_Id),
        CONSTRAINT FK_lab_analyzer_res_Conn FOREIGN KEY (Connection_Id) REFERENCES dbo.tbl_lab_analyzer_connection(Connection_Id),
        CONSTRAINT CK_lab_analyzer_res_Status CHECK (Status IN ('RECEIVED','PENDING_REVIEW','ACCEPTED','REJECTED','UNMAPPED','NO_ORDER','SUPERSEDED'))
    );
    CREATE INDEX IX_lab_analyzer_res_Status ON dbo.tbl_lab_analyzer_result(Connection_Id, Status, CreatedDate DESC);
    CREATE INDEX IX_lab_analyzer_res_Barcode ON dbo.tbl_lab_analyzer_result(Sample_Barcode);
    CREATE INDEX IX_lab_analyzer_res_Sample ON dbo.tbl_lab_analyzer_result(SampleCollection_Id, Investigation_Id);
    CREATE INDEX IX_lab_analyzer_res_Msg ON dbo.tbl_lab_analyzer_result(Message_Id);
END
GO

-- 2. CONNECTION MASTER -------------------------------------------------------------------------------------

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerConnection_GetList
    @CompanyId INT,
    @BranchId  INT = NULL,
    @Status    BIT = NULL,
    @Search    NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT c.Connection_Id, c.Connection_Code, c.CompanyId, c.BranchId, b.BranchName, c.Connection_Name,
           c.Analyzer_ID, a.Analyzer_Name, c.Protocol, c.Transport, c.Host, c.Port, c.Serial_Port, c.Baud_Rate,
           c.Data_Bits, c.Parity, c.Stop_Bits, c.Direction, c.Driver_Profile, c.Profile_Overrides_Json, c.Log_Mode,
           c.Status, c.CreatedDate, c.CreatedBy, c.ModifiedDate, c.ModifiedBy,
           (SELECT COUNT(1) FROM dbo.tbl_lab_analyzer_test_mapping m WHERE m.Connection_Id = c.Connection_Id AND m.IsDeleted = 0) AS MappingCount,
           (SELECT MAX(r.Received_At) FROM dbo.tbl_lab_analyzer_raw_message r WHERE r.Connection_Id = c.Connection_Id AND r.Direction = 'IN') AS LastMessageAt
    FROM dbo.tbl_lab_analyzer_connection c
    INNER JOIN dbo.tbl_mst_analyzer a ON a.Analyzer_ID = c.Analyzer_ID
    LEFT JOIN dbo.BranchMaster b ON b.BranchID = c.BranchId
    WHERE c.IsDeleted = 0 AND c.CompanyId = @CompanyId
      AND (@BranchId IS NULL OR c.BranchId = @BranchId)
      AND (@Status IS NULL OR c.Status = @Status)
      AND (@Search IS NULL OR c.Connection_Name LIKE '%' + @Search + '%' OR c.Connection_Code LIKE '%' + @Search + '%'
           OR a.Analyzer_Name LIKE '%' + @Search + '%' OR c.Host LIKE '%' + @Search + '%')
    ORDER BY b.BranchName, c.Connection_Name;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerConnection_GetById
    @Connection_Id INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT c.Connection_Id, c.Connection_Code, c.CompanyId, c.BranchId, b.BranchName, c.Connection_Name,
           c.Analyzer_ID, a.Analyzer_Name, c.Protocol, c.Transport, c.Host, c.Port, c.Serial_Port, c.Baud_Rate,
           c.Data_Bits, c.Parity, c.Stop_Bits, c.Direction, c.Driver_Profile, c.Profile_Overrides_Json, c.Log_Mode,
           c.Status, c.CreatedDate, c.CreatedBy, c.ModifiedDate, c.ModifiedBy,
           (SELECT COUNT(1) FROM dbo.tbl_lab_analyzer_test_mapping m WHERE m.Connection_Id = c.Connection_Id AND m.IsDeleted = 0) AS MappingCount,
           (SELECT MAX(r.Received_At) FROM dbo.tbl_lab_analyzer_raw_message r WHERE r.Connection_Id = c.Connection_Id AND r.Direction = 'IN') AS LastMessageAt
    FROM dbo.tbl_lab_analyzer_connection c
    INNER JOIN dbo.tbl_mst_analyzer a ON a.Analyzer_ID = c.Analyzer_ID
    LEFT JOIN dbo.BranchMaster b ON b.BranchID = c.BranchId
    WHERE c.Connection_Id = @Connection_Id AND c.IsDeleted = 0;
END
GO

-- Analysers that can be connected: HL7 / ASTM only (Manual Entry has nothing to connect).
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerConnection_GetAnalyzerOptions
    @CompanyId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT a.Analyzer_ID, a.Analyzer_Name, a.Interface_Protocol
    FROM dbo.tbl_mst_analyzer a
    WHERE a.CompanyId = @CompanyId AND a.IsDeleted = 0 AND a.Status = 1 AND a.Interface_Protocol IN ('HL7','ASTM')
    ORDER BY a.Analyzer_Name;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerConnection_Upsert
    @Connection_Id          INT = 0,
    @CompanyId              INT,
    @BranchId               INT,
    @Connection_Name        NVARCHAR(150),
    @Analyzer_ID            INT,
    @Transport              VARCHAR(20),
    @Host                   NVARCHAR(200) = NULL,
    @Port                   INT = NULL,
    @Serial_Port            NVARCHAR(50) = NULL,
    @Baud_Rate              INT = NULL,
    @Data_Bits              TINYINT = NULL,
    @Parity                 CHAR(1) = NULL,
    @Stop_Bits              TINYINT = NULL,
    @Direction              VARCHAR(3) = 'UNI',
    @Driver_Profile         NVARCHAR(100) = NULL,
    @Profile_Overrides_Json NVARCHAR(MAX) = NULL,
    @Log_Mode               VARCHAR(10) = 'ERRORS',
    @Status                 BIT = 1,
    @UserId                 INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @Connection_Name = LTRIM(RTRIM(@Connection_Name));
    SET @Host = NULLIF(LTRIM(RTRIM(@Host)), '');
    SET @Serial_Port = NULLIF(LTRIM(RTRIM(@Serial_Port)), '');

    IF @Connection_Name = '' THROW 50001, 'Connection name is required.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.BranchMaster WHERE BranchID = @BranchId AND CompanyId = @CompanyId)
        THROW 50001, 'Branch is not valid for this company.', 1;

    DECLARE @Protocol NVARCHAR(10);
    SELECT @Protocol = Interface_Protocol FROM dbo.tbl_mst_analyzer
    WHERE Analyzer_ID = @Analyzer_ID AND CompanyId = @CompanyId AND IsDeleted = 0;
    IF @Protocol IS NULL THROW 50001, 'Analyser not found.', 1;
    IF @Protocol NOT IN ('HL7','ASTM') THROW 50001, 'Only analysers with an HL7 or ASTM protocol can be connected.', 1;

    IF @Transport NOT IN ('TCP_SERVER','TCP_CLIENT','SERIAL') THROW 50001, 'Transport must be TCP_SERVER, TCP_CLIENT or SERIAL.', 1;
    IF @Direction NOT IN ('UNI','BI') THROW 50001, 'Direction must be UNI or BI.', 1;
    IF @Log_Mode NOT IN ('OFF','ERRORS','FULL') THROW 50001, 'Log mode must be OFF, ERRORS or FULL.', 1;
    IF @Profile_Overrides_Json IS NOT NULL AND ISJSON(@Profile_Overrides_Json) = 0
        THROW 50001, 'Profile overrides must be valid JSON.', 1;

    IF @Transport IN ('TCP_SERVER','TCP_CLIENT')
    BEGIN
        IF @Port IS NULL OR @Port < 1 OR @Port > 65535 THROW 50001, 'A port between 1 and 65535 is required for a TCP connection.', 1;
        IF @Transport = 'TCP_CLIENT' AND @Host IS NULL THROW 50001, 'Host / IP address is required when the agent connects to the analyser.', 1;
        SELECT @Serial_Port = NULL, @Baud_Rate = NULL, @Data_Bits = NULL, @Parity = NULL, @Stop_Bits = NULL;
        IF @Transport = 'TCP_SERVER' SET @Host = NULL;
    END
    ELSE
    BEGIN
        IF @Serial_Port IS NULL THROW 50001, 'Serial (COM) port is required.', 1;
        IF @Baud_Rate IS NULL OR @Baud_Rate NOT IN (1200,2400,4800,9600,19200,38400,57600,115200)
            THROW 50001, 'Baud rate must be one of 1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200.', 1;
        SET @Data_Bits = ISNULL(@Data_Bits, 8);
        SET @Parity = ISNULL(@Parity, 'N');
        SET @Stop_Bits = ISNULL(@Stop_Bits, 1);
        IF @Data_Bits NOT IN (7,8) THROW 50001, 'Data bits must be 7 or 8.', 1;
        IF @Parity NOT IN ('N','E','O') THROW 50001, 'Parity must be N, E or O.', 1;
        IF @Stop_Bits NOT IN (1,2) THROW 50001, 'Stop bits must be 1 or 2.', 1;
        SELECT @Host = NULL, @Port = NULL;
    END

    IF EXISTS (SELECT 1 FROM dbo.tbl_lab_analyzer_connection
               WHERE CompanyId = @CompanyId AND BranchId = @BranchId AND Connection_Name = @Connection_Name
                 AND IsDeleted = 0 AND Connection_Id <> ISNULL(@Connection_Id, 0))
        THROW 50001, 'A connection with this name already exists for the branch.', 1;

    IF ISNULL(@Connection_Id, 0) = 0
    BEGIN
        INSERT INTO dbo.tbl_lab_analyzer_connection
            (Connection_Code, CompanyId, BranchId, Connection_Name, Analyzer_ID, Protocol, Transport, Host, Port, Serial_Port,
             Baud_Rate, Data_Bits, Parity, Stop_Bits, Direction, Driver_Profile, Profile_Overrides_Json, Log_Mode, Status, CreatedBy)
        VALUES
            (LEFT(CONVERT(NVARCHAR(36), NEWID()), 30), @CompanyId, @BranchId, @Connection_Name, @Analyzer_ID, @Protocol, @Transport, @Host, @Port, @Serial_Port,
             @Baud_Rate, @Data_Bits, @Parity, @Stop_Bits, @Direction, @Driver_Profile, @Profile_Overrides_Json, @Log_Mode, @Status, @UserId);
        SET @Connection_Id = CAST(SCOPE_IDENTITY() AS INT);
        UPDATE dbo.tbl_lab_analyzer_connection
        SET Connection_Code = 'LAC' + RIGHT('0000' + CAST(@Connection_Id AS VARCHAR(10)), 4)
        WHERE Connection_Id = @Connection_Id;
    END
    ELSE
    BEGIN
        UPDATE dbo.tbl_lab_analyzer_connection
        SET BranchId = @BranchId, Connection_Name = @Connection_Name, Analyzer_ID = @Analyzer_ID, Protocol = @Protocol,
            Transport = @Transport, Host = @Host, Port = @Port, Serial_Port = @Serial_Port, Baud_Rate = @Baud_Rate,
            Data_Bits = @Data_Bits, Parity = @Parity, Stop_Bits = @Stop_Bits, Direction = @Direction,
            Driver_Profile = @Driver_Profile, Profile_Overrides_Json = @Profile_Overrides_Json, Log_Mode = @Log_Mode,
            Status = @Status, ModifiedBy = @UserId, ModifiedDate = GETDATE()
        WHERE Connection_Id = @Connection_Id AND CompanyId = @CompanyId AND IsDeleted = 0;
        IF @@ROWCOUNT = 0 THROW 50001, 'Connection not found.', 1;
    END
    SELECT @Connection_Id AS Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerConnection_ToggleStatus
    @Connection_Id INT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.tbl_lab_analyzer_connection
    SET Status = CASE WHEN Status = 1 THEN 0 ELSE 1 END, ModifiedBy = @UserId, ModifiedDate = GETDATE()
    OUTPUT INSERTED.Status
    WHERE Connection_Id = @Connection_Id AND IsDeleted = 0;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerConnection_Delete
    @Connection_Id INT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRANSACTION;
    UPDATE dbo.tbl_lab_analyzer_connection
    SET IsDeleted = 1, Status = 0, ModifiedBy = @UserId, ModifiedDate = GETDATE()
    WHERE Connection_Id = @Connection_Id AND IsDeleted = 0;
    DECLARE @n INT = @@ROWCOUNT;
    UPDATE dbo.tbl_lab_analyzer_test_mapping
    SET IsDeleted = 1, Status = 0, ModifiedBy = @UserId, ModifiedDate = GETDATE()
    WHERE Connection_Id = @Connection_Id AND IsDeleted = 0;
    COMMIT TRANSACTION;
    SELECT @n AS Affected;
END
GO

-- Copy a connection to another branch (same company): the settings and, optionally, its test mapping.
-- The copy starts INACTIVE with the host / serial port cleared, because those belong to the target branch's PC.
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerConnection_CopyToBranch
    @SourceConnectionId INT,
    @TargetBranchId     INT,
    @NewName            NVARCHAR(150) = NULL,
    @CopyMappings       BIT = 1,
    @UserId             INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Company INT, @Name NVARCHAR(150), @NewId INT;
    SELECT @Company = CompanyId, @Name = Connection_Name FROM dbo.tbl_lab_analyzer_connection
    WHERE Connection_Id = @SourceConnectionId AND IsDeleted = 0;
    IF @Company IS NULL THROW 50001, 'Source connection not found.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.BranchMaster WHERE BranchID = @TargetBranchId AND CompanyId = @Company)
        THROW 50001, 'Target branch is not valid for this company.', 1;

    SET @NewName = LTRIM(RTRIM(ISNULL(NULLIF(@NewName, ''), @Name)));
    IF EXISTS (SELECT 1 FROM dbo.tbl_lab_analyzer_connection
               WHERE CompanyId = @Company AND BranchId = @TargetBranchId AND Connection_Name = @NewName AND IsDeleted = 0)
        THROW 50001, 'The target branch already has a connection with this name. Give the copy a different name.', 1;

    BEGIN TRANSACTION;
    INSERT INTO dbo.tbl_lab_analyzer_connection
        (Connection_Code, CompanyId, BranchId, Connection_Name, Analyzer_ID, Protocol, Transport, Host, Port, Serial_Port,
         Baud_Rate, Data_Bits, Parity, Stop_Bits, Direction, Driver_Profile, Profile_Overrides_Json, Log_Mode, Status, CreatedBy)
    SELECT LEFT(CONVERT(NVARCHAR(36), NEWID()), 30), CompanyId, @TargetBranchId, @NewName, Analyzer_ID, Protocol, Transport,
           NULL, Port, NULL, Baud_Rate, Data_Bits, Parity, Stop_Bits, Direction, Driver_Profile, Profile_Overrides_Json, Log_Mode, 0, @UserId
    FROM dbo.tbl_lab_analyzer_connection WHERE Connection_Id = @SourceConnectionId;
    SET @NewId = CAST(SCOPE_IDENTITY() AS INT);
    UPDATE dbo.tbl_lab_analyzer_connection
    SET Connection_Code = 'LAC' + RIGHT('0000' + CAST(@NewId AS VARCHAR(10)), 4) WHERE Connection_Id = @NewId;

    DECLARE @Copied INT = 0;
    IF @CopyMappings = 1
    BEGIN
        INSERT INTO dbo.tbl_lab_analyzer_test_mapping
            (Mapping_Code, CompanyId, Connection_Id, Analyzer_Test_Code, Investigation_Id, Unit_Id, Multiplication_Factor,
             Decimal_Places, Send_In_Order, Status, CreatedBy)
        SELECT LEFT(CONVERT(NVARCHAR(36), NEWID()), 30), m.CompanyId, @NewId, m.Analyzer_Test_Code, m.Investigation_Id, m.Unit_Id,
               m.Multiplication_Factor, m.Decimal_Places, m.Send_In_Order, m.Status, @UserId
        FROM dbo.tbl_lab_analyzer_test_mapping m
        WHERE m.Connection_Id = @SourceConnectionId AND m.IsDeleted = 0;
        SET @Copied = @@ROWCOUNT;
        UPDATE dbo.tbl_lab_analyzer_test_mapping
        SET Mapping_Code = 'LAM' + RIGHT('00000' + CAST(Mapping_Id AS VARCHAR(10)), 5)
        WHERE Connection_Id = @NewId;
    END
    COMMIT TRANSACTION;
    SELECT @NewId AS Id, @Copied AS MappingsCopied;
END
GO

-- 3. TEST MAPPING MASTER -----------------------------------------------------------------------------------

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerMapping_GetList
    @ConnectionId INT,
    @Search       NVARCHAR(100) = NULL,
    @Status       BIT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT m.Mapping_Id, m.Mapping_Code, m.Connection_Id, m.Analyzer_Test_Code, m.Investigation_Id,
           i.Test_Code, i.Test_Name, m.Unit_Id, u.Unit_Name, m.Multiplication_Factor, m.Decimal_Places,
           m.Send_In_Order, m.Status, m.CreatedDate, m.ModifiedDate
    FROM dbo.tbl_lab_analyzer_test_mapping m
    INNER JOIN dbo.LabInvestigationMaster i ON i.Test_ID = m.Investigation_Id
    LEFT JOIN dbo.LabUnitMaster u ON u.Unit_ID = m.Unit_Id
    WHERE m.Connection_Id = @ConnectionId AND m.IsDeleted = 0
      AND (@Status IS NULL OR m.Status = @Status)
      AND (@Search IS NULL OR m.Analyzer_Test_Code LIKE '%' + @Search + '%' OR i.Test_Code LIKE '%' + @Search + '%'
           OR i.Test_Name LIKE '%' + @Search + '%')
    ORDER BY m.Analyzer_Test_Code;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerMapping_GetById
    @Mapping_Id INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT m.Mapping_Id, m.Mapping_Code, m.Connection_Id, m.Analyzer_Test_Code, m.Investigation_Id,
           i.Test_Code, i.Test_Name, m.Unit_Id, u.Unit_Name, m.Multiplication_Factor, m.Decimal_Places,
           m.Send_In_Order, m.Status, m.CreatedDate, m.ModifiedDate
    FROM dbo.tbl_lab_analyzer_test_mapping m
    INNER JOIN dbo.LabInvestigationMaster i ON i.Test_ID = m.Investigation_Id
    LEFT JOIN dbo.LabUnitMaster u ON u.Unit_ID = m.Unit_Id
    WHERE m.Mapping_Id = @Mapping_Id AND m.IsDeleted = 0;
END
GO

-- Investigations still without a code on this connection (and any search hit), for the add / edit picker.
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerMapping_SearchInvestigations
    @ConnectionId INT,
    @Search       NVARCHAR(100) = NULL,
    @Top          INT = 30
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Company INT;
    SELECT @Company = CompanyId FROM dbo.tbl_lab_analyzer_connection WHERE Connection_Id = @ConnectionId;
    SELECT TOP (@Top) i.Test_ID AS Investigation_Id, i.Test_Code, i.Test_Name,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.tbl_lab_analyzer_test_mapping m
                                  WHERE m.Connection_Id = @ConnectionId AND m.Investigation_Id = i.Test_ID AND m.IsDeleted = 0)
                     THEN 1 ELSE 0 END AS BIT) AS AlreadyMapped
    FROM dbo.LabInvestigationMaster i
    WHERE i.CompanyId = @Company AND i.IsDeleted = 0 AND i.Status = 1
      AND (@Search IS NULL OR i.Test_Code LIKE '%' + @Search + '%' OR i.Test_Name LIKE '%' + @Search + '%')
    ORDER BY i.Test_Name;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerMapping_Upsert
    @Mapping_Id            INT = 0,
    @Connection_Id         INT,
    @Analyzer_Test_Code    NVARCHAR(50),
    @Investigation_Id      INT,
    @Unit_Id               INT = NULL,
    @Multiplication_Factor DECIMAL(18,6) = 1,
    @Decimal_Places        TINYINT = NULL,
    @Send_In_Order         BIT = 1,
    @Status                BIT = 1,
    @UserId                INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @Analyzer_Test_Code = UPPER(LTRIM(RTRIM(@Analyzer_Test_Code)));
    IF @Analyzer_Test_Code = '' THROW 50001, 'Analyser test code is required.', 1;
    IF @Multiplication_Factor IS NULL OR @Multiplication_Factor = 0 THROW 50001, 'Multiplication factor cannot be zero.', 1;
    IF @Decimal_Places IS NOT NULL AND @Decimal_Places > 6 THROW 50001, 'Decimal places cannot exceed 6.', 1;

    DECLARE @Company INT;
    SELECT @Company = CompanyId FROM dbo.tbl_lab_analyzer_connection WHERE Connection_Id = @Connection_Id AND IsDeleted = 0;
    IF @Company IS NULL THROW 50001, 'Connection not found.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.LabInvestigationMaster WHERE Test_ID = @Investigation_Id AND CompanyId = @Company AND IsDeleted = 0 AND Status = 1)
        THROW 50001, 'Investigation not found or inactive.', 1;
    IF @Unit_Id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.LabUnitMaster WHERE Unit_ID = @Unit_Id AND IsDeleted = 0)
        THROW 50001, 'Unit not found.', 1;

    IF EXISTS (SELECT 1 FROM dbo.tbl_lab_analyzer_test_mapping
               WHERE Connection_Id = @Connection_Id AND Analyzer_Test_Code = @Analyzer_Test_Code AND IsDeleted = 0
                 AND Mapping_Id <> ISNULL(@Mapping_Id, 0))
        THROW 50001, 'This analyser test code is already mapped on the connection.', 1;
    IF @Send_In_Order = 1 AND EXISTS (SELECT 1 FROM dbo.tbl_lab_analyzer_test_mapping
               WHERE Connection_Id = @Connection_Id AND Investigation_Id = @Investigation_Id AND Send_In_Order = 1
                 AND IsDeleted = 0 AND Mapping_Id <> ISNULL(@Mapping_Id, 0))
        THROW 50001, 'Another code of this investigation is already the one sent to the analyser in orders.', 1;

    IF ISNULL(@Mapping_Id, 0) = 0
    BEGIN
        INSERT INTO dbo.tbl_lab_analyzer_test_mapping
            (Mapping_Code, CompanyId, Connection_Id, Analyzer_Test_Code, Investigation_Id, Unit_Id, Multiplication_Factor,
             Decimal_Places, Send_In_Order, Status, CreatedBy)
        VALUES (LEFT(CONVERT(NVARCHAR(36), NEWID()), 30), @Company, @Connection_Id, @Analyzer_Test_Code, @Investigation_Id, @Unit_Id,
                @Multiplication_Factor, @Decimal_Places, @Send_In_Order, @Status, @UserId);
        SET @Mapping_Id = CAST(SCOPE_IDENTITY() AS INT);
        UPDATE dbo.tbl_lab_analyzer_test_mapping
        SET Mapping_Code = 'LAM' + RIGHT('00000' + CAST(@Mapping_Id AS VARCHAR(10)), 5) WHERE Mapping_Id = @Mapping_Id;
    END
    ELSE
    BEGIN
        UPDATE dbo.tbl_lab_analyzer_test_mapping
        SET Analyzer_Test_Code = @Analyzer_Test_Code, Investigation_Id = @Investigation_Id, Unit_Id = @Unit_Id,
            Multiplication_Factor = @Multiplication_Factor, Decimal_Places = @Decimal_Places, Send_In_Order = @Send_In_Order,
            Status = @Status, ModifiedBy = @UserId, ModifiedDate = GETDATE()
        WHERE Mapping_Id = @Mapping_Id AND Connection_Id = @Connection_Id AND IsDeleted = 0;
        IF @@ROWCOUNT = 0 THROW 50001, 'Mapping not found.', 1;
    END
    SELECT @Mapping_Id AS Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerMapping_Delete
    @Mapping_Id INT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.tbl_lab_analyzer_test_mapping
    SET IsDeleted = 1, Status = 0, ModifiedBy = @UserId, ModifiedDate = GETDATE()
    WHERE Mapping_Id = @Mapping_Id AND IsDeleted = 0;
    SELECT @@ROWCOUNT AS Affected;
END
GO

-- BULK: @RowsJson = [{"AnalyzerTestCode":"GLU","TestCode":"BIO001","UnitName":"mg/dL","Factor":1,"Decimals":0,"SendInOrder":true}, ...]
-- TestCode is the Investigation Master test code. @Overwrite = 1 updates codes that are already mapped, 0 skips them.
-- @ValidateOnly = 1 returns the per-row outcome without saving (the preview step). One result row per input row.
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerMapping_BulkUpsert
    @ConnectionId INT,
    @RowsJson     NVARCHAR(MAX),
    @Overwrite    BIT = 0,
    @ValidateOnly BIT = 1,
    @UserId       INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Company INT;
    SELECT @Company = CompanyId FROM dbo.tbl_lab_analyzer_connection WHERE Connection_Id = @ConnectionId AND IsDeleted = 0;
    IF @Company IS NULL THROW 50001, 'Connection not found.', 1;
    IF @RowsJson IS NULL OR ISJSON(@RowsJson) = 0 THROW 50001, 'Rows must be a JSON array.', 1;

    CREATE TABLE #Rows
    (
        RowNo INT NOT NULL, AnalyzerTestCode NVARCHAR(50) NULL, TestCode NVARCHAR(50) NULL, UnitName NVARCHAR(150) NULL,
        Factor DECIMAL(18,6) NULL, Decimals TINYINT NULL, SendInOrder BIT NULL,
        InvestigationId INT NULL, UnitId INT NULL, ExistingMappingId INT NULL,
        Outcome VARCHAR(12) NOT NULL DEFAULT 'PENDING', Message NVARCHAR(300) NULL
    );

    INSERT INTO #Rows (RowNo, AnalyzerTestCode, TestCode, UnitName, Factor, Decimals, SendInOrder)
    SELECT CAST(j.[key] AS INT) + 1,
           UPPER(LTRIM(RTRIM(JSON_VALUE(j.value, '$.AnalyzerTestCode')))),
           LTRIM(RTRIM(JSON_VALUE(j.value, '$.TestCode'))),
           NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.UnitName'))), ''),
           TRY_CAST(NULLIF(JSON_VALUE(j.value, '$.Factor'), '') AS DECIMAL(18,6)),
           TRY_CAST(NULLIF(JSON_VALUE(j.value, '$.Decimals'), '') AS TINYINT),
           CASE WHEN LOWER(ISNULL(JSON_VALUE(j.value, '$.SendInOrder'), 'true')) IN ('false','0','no','n') THEN 0 ELSE 1 END
    FROM OPENJSON(@RowsJson) j;

    IF NOT EXISTS (SELECT 1 FROM #Rows) THROW 50001, 'No rows to process.', 1;

    UPDATE r SET InvestigationId = i.Test_ID
    FROM #Rows r
    LEFT JOIN dbo.LabInvestigationMaster i ON i.Test_Code = r.TestCode AND i.CompanyId = @Company AND i.IsDeleted = 0 AND i.Status = 1;

    UPDATE r SET UnitId = u.Unit_ID
    FROM #Rows r
    LEFT JOIN dbo.LabUnitMaster u ON u.Unit_Name = r.UnitName AND u.IsDeleted = 0 AND u.Status = 1
    WHERE r.UnitName IS NOT NULL;

    UPDATE r SET ExistingMappingId = m.Mapping_Id
    FROM #Rows r
    INNER JOIN dbo.tbl_lab_analyzer_test_mapping m
        ON m.Connection_Id = @ConnectionId AND m.Analyzer_Test_Code = r.AnalyzerTestCode AND m.IsDeleted = 0;

    UPDATE #Rows SET Outcome = 'ERROR', Message = 'Analyser test code is blank.' WHERE ISNULL(AnalyzerTestCode, '') = '';
    UPDATE #Rows SET Outcome = 'ERROR', Message = 'Test code ''' + ISNULL(TestCode, '') + ''' not found in Investigation Master.'
        WHERE Outcome = 'PENDING' AND InvestigationId IS NULL;
    UPDATE #Rows SET Outcome = 'ERROR', Message = 'Unit ''' + UnitName + ''' not found in Unit Master.'
        WHERE Outcome = 'PENDING' AND UnitName IS NOT NULL AND UnitId IS NULL;
    UPDATE #Rows SET Outcome = 'ERROR', Message = 'Factor cannot be zero.' WHERE Outcome = 'PENDING' AND Factor = 0;
    UPDATE #Rows SET Outcome = 'ERROR', Message = 'Decimals cannot exceed 6.' WHERE Outcome = 'PENDING' AND Decimals > 6;
    -- the same analyser code twice in the upload: the first one wins
    UPDATE r SET Outcome = 'ERROR', Message = 'Duplicate analyser test code in this upload (row ' + CAST(f.RowNo AS VARCHAR(10)) + ' is used).'
    FROM #Rows r
    INNER JOIN (SELECT AnalyzerTestCode, MIN(RowNo) AS RowNo FROM #Rows WHERE Outcome = 'PENDING' GROUP BY AnalyzerTestCode HAVING COUNT(1) > 1) f
        ON f.AnalyzerTestCode = r.AnalyzerTestCode AND r.RowNo > f.RowNo
    WHERE r.Outcome = 'PENDING';
    -- only one order-sent code per investigation, inside the upload
    UPDATE r SET SendInOrder = 0, Message = 'Not sent in orders: another code of this investigation already is.'
    FROM #Rows r
    INNER JOIN (SELECT InvestigationId, MIN(RowNo) AS RowNo FROM #Rows WHERE Outcome = 'PENDING' AND SendInOrder = 1 GROUP BY InvestigationId HAVING COUNT(1) > 1) f
        ON f.InvestigationId = r.InvestigationId AND r.RowNo > f.RowNo
    WHERE r.Outcome = 'PENDING' AND r.SendInOrder = 1;
    -- ... and against what the connection already holds
    UPDATE r SET SendInOrder = 0, Message = 'Not sent in orders: another code of this investigation already is.'
    FROM #Rows r
    WHERE r.Outcome = 'PENDING' AND r.SendInOrder = 1 AND EXISTS
        (SELECT 1 FROM dbo.tbl_lab_analyzer_test_mapping m
         WHERE m.Connection_Id = @ConnectionId AND m.Investigation_Id = r.InvestigationId AND m.Send_In_Order = 1 AND m.IsDeleted = 0
           AND m.Mapping_Id <> ISNULL(r.ExistingMappingId, 0));

    UPDATE #Rows SET Outcome = 'SKIPPED', Message = 'Already mapped (overwrite is off).'
        WHERE Outcome = 'PENDING' AND ExistingMappingId IS NOT NULL AND @Overwrite = 0;
    UPDATE #Rows SET Outcome = CASE WHEN ExistingMappingId IS NULL THEN 'INSERTED' ELSE 'UPDATED' END WHERE Outcome = 'PENDING';

    IF @ValidateOnly = 0
    BEGIN
        BEGIN TRANSACTION;
        UPDATE m
        SET Investigation_Id = r.InvestigationId, Unit_Id = r.UnitId, Multiplication_Factor = ISNULL(r.Factor, 1),
            Decimal_Places = r.Decimals, Send_In_Order = r.SendInOrder, Status = 1, ModifiedBy = @UserId, ModifiedDate = GETDATE()
        FROM dbo.tbl_lab_analyzer_test_mapping m
        INNER JOIN #Rows r ON r.ExistingMappingId = m.Mapping_Id AND r.Outcome = 'UPDATED';

        INSERT INTO dbo.tbl_lab_analyzer_test_mapping
            (Mapping_Code, CompanyId, Connection_Id, Analyzer_Test_Code, Investigation_Id, Unit_Id, Multiplication_Factor,
             Decimal_Places, Send_In_Order, Status, CreatedBy)
        SELECT LEFT(CONVERT(NVARCHAR(36), NEWID()), 30), @Company, @ConnectionId, r.AnalyzerTestCode, r.InvestigationId, r.UnitId,
               ISNULL(r.Factor, 1), r.Decimals, r.SendInOrder, 1, @UserId
        FROM #Rows r WHERE r.Outcome = 'INSERTED';

        UPDATE dbo.tbl_lab_analyzer_test_mapping
        SET Mapping_Code = 'LAM' + RIGHT('00000' + CAST(Mapping_Id AS VARCHAR(10)), 5)
        WHERE Connection_Id = @ConnectionId AND Mapping_Code NOT LIKE 'LAM[0-9][0-9][0-9][0-9][0-9]%';
        COMMIT TRANSACTION;
    END

    SELECT RowNo, AnalyzerTestCode, TestCode, UnitName, Factor, Decimals, SendInOrder, Outcome, Message FROM #Rows ORDER BY RowNo;
END
GO

-- COPY mappings from one connection to another (same company; the target may be in another branch).
-- @Overwrite = 1 updates codes the target already has, 0 leaves them. Only codes whose investigation is still active are copied.
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerMapping_Copy
    @SourceConnectionId INT,
    @TargetConnectionId INT,
    @Overwrite          BIT = 0,
    @UserId             INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @SourceConnectionId = @TargetConnectionId THROW 50001, 'Source and target connection are the same.', 1;
    DECLARE @SrcCo INT, @TgtCo INT;
    SELECT @SrcCo = CompanyId FROM dbo.tbl_lab_analyzer_connection WHERE Connection_Id = @SourceConnectionId AND IsDeleted = 0;
    SELECT @TgtCo = CompanyId FROM dbo.tbl_lab_analyzer_connection WHERE Connection_Id = @TargetConnectionId AND IsDeleted = 0;
    IF @SrcCo IS NULL OR @TgtCo IS NULL THROW 50001, 'Source or target connection not found.', 1;
    IF @SrcCo <> @TgtCo THROW 50001, 'Mappings can only be copied inside the same company.', 1;

    DECLARE @Inserted INT = 0, @Updated INT = 0;

    BEGIN TRANSACTION;
    IF @Overwrite = 1
    BEGIN
        UPDATE t
        SET Investigation_Id = s.Investigation_Id, Unit_Id = s.Unit_Id, Multiplication_Factor = s.Multiplication_Factor,
            Decimal_Places = s.Decimal_Places, Status = s.Status, ModifiedBy = @UserId, ModifiedDate = GETDATE(),
            Send_In_Order = CASE WHEN s.Send_In_Order = 1 AND EXISTS
                (SELECT 1 FROM dbo.tbl_lab_analyzer_test_mapping x WHERE x.Connection_Id = @TargetConnectionId AND x.IsDeleted = 0
                   AND x.Investigation_Id = s.Investigation_Id AND x.Send_In_Order = 1 AND x.Mapping_Id <> t.Mapping_Id)
                THEN 0 ELSE s.Send_In_Order END
        FROM dbo.tbl_lab_analyzer_test_mapping t
        INNER JOIN dbo.tbl_lab_analyzer_test_mapping s ON s.Analyzer_Test_Code = t.Analyzer_Test_Code
        INNER JOIN dbo.LabInvestigationMaster i ON i.Test_ID = s.Investigation_Id AND i.IsDeleted = 0 AND i.Status = 1
        WHERE t.Connection_Id = @TargetConnectionId AND t.IsDeleted = 0 AND s.Connection_Id = @SourceConnectionId AND s.IsDeleted = 0;
        SET @Updated = @@ROWCOUNT;
    END

    INSERT INTO dbo.tbl_lab_analyzer_test_mapping
        (Mapping_Code, CompanyId, Connection_Id, Analyzer_Test_Code, Investigation_Id, Unit_Id, Multiplication_Factor,
         Decimal_Places, Send_In_Order, Status, CreatedBy)
    SELECT LEFT(CONVERT(NVARCHAR(36), NEWID()), 30), s.CompanyId, @TargetConnectionId, s.Analyzer_Test_Code, s.Investigation_Id, s.Unit_Id,
           s.Multiplication_Factor, s.Decimal_Places,
           CASE WHEN s.Send_In_Order = 1 AND NOT EXISTS
               (SELECT 1 FROM dbo.tbl_lab_analyzer_test_mapping x WHERE x.Connection_Id = @TargetConnectionId AND x.IsDeleted = 0
                  AND x.Investigation_Id = s.Investigation_Id AND x.Send_In_Order = 1) THEN 1 ELSE 0 END,
           s.Status, @UserId
    FROM dbo.tbl_lab_analyzer_test_mapping s
    INNER JOIN dbo.LabInvestigationMaster i ON i.Test_ID = s.Investigation_Id AND i.IsDeleted = 0 AND i.Status = 1
    WHERE s.Connection_Id = @SourceConnectionId AND s.IsDeleted = 0
      AND NOT EXISTS (SELECT 1 FROM dbo.tbl_lab_analyzer_test_mapping t
                      WHERE t.Connection_Id = @TargetConnectionId AND t.Analyzer_Test_Code = s.Analyzer_Test_Code AND t.IsDeleted = 0);
    SET @Inserted = @@ROWCOUNT;

    UPDATE dbo.tbl_lab_analyzer_test_mapping
    SET Mapping_Code = 'LAM' + RIGHT('00000' + CAST(Mapping_Id AS VARCHAR(10)), 5)
    WHERE Connection_Id = @TargetConnectionId AND Mapping_Code NOT LIKE 'LAM[0-9][0-9][0-9][0-9][0-9]%';
    COMMIT TRANSACTION;

    SELECT @Inserted AS Inserted, @Updated AS Updated,
           (SELECT COUNT(1) FROM dbo.tbl_lab_analyzer_test_mapping WHERE Connection_Id = @SourceConnectionId AND IsDeleted = 0) - @Inserted - @Updated AS Skipped;
END
GO

-- 4. MATCHING (internal) - maps a result row to a mapping + the sample on the connection's branch -----------

CREATE OR ALTER PROCEDURE dbo.usp_LabAnalyzer_ApplyMatching
    @ConnectionId INT,
    @MessageId    BIGINT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Branch INT;
    SELECT @Branch = BranchId FROM dbo.tbl_lab_analyzer_connection WHERE Connection_Id = @ConnectionId;

    -- 1. analyser code -> mapping, unit and the value after factor / decimals
    UPDATE r
    SET Mapping_Id = m.Mapping_Id,
        Investigation_Id = m.Investigation_Id,
        Numeric_Value = CASE WHEN n.V IS NULL THEN NULL ELSE ROUND(n.V * m.Multiplication_Factor, ISNULL(m.Decimal_Places, 6)) END,
        Final_Value = CASE WHEN n.V IS NULL THEN r.Result_Value
                           WHEN m.Decimal_Places IS NULL THEN FORMAT(n.V * m.Multiplication_Factor, '0.######', 'en-US')
                           ELSE FORMAT(ROUND(n.V * m.Multiplication_Factor, m.Decimal_Places), 'F' + CAST(m.Decimal_Places AS VARCHAR(2)), 'en-US') END,
        Unit = ISNULL(u.Unit_Name, r.Unit)
    FROM dbo.tbl_lab_analyzer_result r
    LEFT JOIN dbo.tbl_lab_analyzer_test_mapping m
        ON m.Connection_Id = r.Connection_Id AND m.Analyzer_Test_Code = UPPER(r.Analyzer_Test_Code) AND m.IsDeleted = 0 AND m.Status = 1
    LEFT JOIN dbo.LabUnitMaster u ON u.Unit_ID = m.Unit_Id
    OUTER APPLY (SELECT TRY_CAST(r.Result_Value AS DECIMAL(18,6)) AS V) n
    WHERE r.Connection_Id = @ConnectionId AND r.Status IN ('RECEIVED','UNMAPPED','NO_ORDER')
      AND (@MessageId IS NULL OR r.Message_Id = @MessageId);

    UPDATE dbo.tbl_lab_analyzer_result SET Status = 'UNMAPPED'
    WHERE Connection_Id = @ConnectionId AND Status IN ('RECEIVED','UNMAPPED','NO_ORDER') AND Mapping_Id IS NULL
      AND (@MessageId IS NULL OR Message_Id = @MessageId);

    -- 2. barcode + investigation -> the sample line of THIS branch (a barcode of another branch never matches)
    UPDATE r
    SET SampleCollection_Id = sc.samplecollectionID, LabOrderId = sc.Laborderid, PatientId = sc.PatientID,
        Status = CASE WHEN sc.samplecollectionID IS NULL THEN 'NO_ORDER' ELSE 'PENDING_REVIEW' END
    FROM dbo.tbl_lab_analyzer_result r
    OUTER APPLY (SELECT TOP 1 s.samplecollectionID, s.Laborderid, s.PatientID
                 FROM dbo.SampleCollection s
                 WHERE s.BarcodeNo = r.Sample_Barcode AND s.BranchID = @Branch AND s.InvestigationID = r.Investigation_Id
                   AND s.Iscancelled = 0 AND s.Is_Active = 1
                 ORDER BY s.samplecollectionID DESC) sc
    WHERE r.Connection_Id = @ConnectionId AND r.Status IN ('RECEIVED','UNMAPPED','NO_ORDER') AND r.Mapping_Id IS NOT NULL
      AND (@MessageId IS NULL OR r.Message_Id = @MessageId);

    -- 3. a rerun replaces the earlier result still waiting for review
    UPDATE o SET Status = 'SUPERSEDED'
    FROM dbo.tbl_lab_analyzer_result o
    WHERE o.Connection_Id = @ConnectionId AND o.Status = 'PENDING_REVIEW'
      AND EXISTS (SELECT 1 FROM dbo.tbl_lab_analyzer_result n
                  WHERE n.SampleCollection_Id = o.SampleCollection_Id AND n.Investigation_Id = o.Investigation_Id
                    AND n.Status = 'PENDING_REVIEW' AND n.Result_Id > o.Result_Id);
END
GO

-- 5. AGENT SIDE: order lookup by barcode, message ingestion -------------------------------------------------

-- Host query: the tests still to run on a barcode, in the analyser's own codes. Bi-directional connections only.
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzer_GetOrdersByBarcode
    @ConnectionId INT,
    @Barcode      NVARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Branch INT, @Dir VARCHAR(3);
    SELECT @Branch = BranchId, @Dir = Direction FROM dbo.tbl_lab_analyzer_connection
    WHERE Connection_Id = @ConnectionId AND IsDeleted = 0 AND Status = 1;
    IF @Branch IS NULL THROW 50001, 'Connection not found or inactive.', 1;
    IF @Dir <> 'BI' THROW 50001, 'This connection is uni-directional; it does not answer order queries.', 1;

    SELECT sc.BarcodeNo AS Barcode, sc.samplecollectionID AS SampleCollectionId, sc.Laborderid AS LabOrderId, sc.PatientID AS PatientId,
           sc.InvestigationID AS InvestigationId, i.Test_Code AS TestCode, i.Test_Name AS TestName, m.Analyzer_Test_Code AS AnalyzerTestCode
    FROM dbo.SampleCollection sc
    INNER JOIN dbo.LabInvestigationMaster i ON i.Test_ID = sc.InvestigationID
    INNER JOIN dbo.tbl_lab_analyzer_test_mapping m
        ON m.Connection_Id = @ConnectionId AND m.Investigation_Id = sc.InvestigationID
       AND m.Send_In_Order = 1 AND m.IsDeleted = 0 AND m.Status = 1
    WHERE sc.BarcodeNo = @Barcode AND sc.BranchID = @Branch AND sc.Iscancelled = 0 AND sc.Is_Active = 1
      AND NOT EXISTS (SELECT 1 FROM dbo.tbl_lab_analyzer_result r
                      WHERE r.SampleCollection_Id = sc.samplecollectionID AND r.Investigation_Id = sc.InvestigationID
                        AND r.Status IN ('PENDING_REVIEW','ACCEPTED'))
    ORDER BY m.Analyzer_Test_Code;
END
GO

-- Stores one message and its parsed results. Idempotent on @AgentMessageGuid (a retried upload changes nothing).
-- @ResultsJson = [{"SampleBarcode":"BC00012-03","AnalyzerTestCode":"GLU","ResultValue":"98","Unit":"mg/dL","AbnormalFlag":"N","InstrumentResultTime":"2026-12-31T10:15:00"}]
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzer_SaveMessage
    @ConnectionId     INT,
    @AgentMessageGuid UNIQUEIDENTIFIER,
    @Direction        VARCHAR(3) = 'IN',
    @MessageText      NVARCHAR(MAX),
    @ParseStatus      VARCHAR(10) = 'OK',
    @ParseError       NVARCHAR(500) = NULL,
    @ReceivedAt       DATETIME2 = NULL,
    @ResultsJson      NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Protocol NVARCHAR(10);
    SELECT @Protocol = Protocol FROM dbo.tbl_lab_analyzer_connection WHERE Connection_Id = @ConnectionId AND IsDeleted = 0;
    IF @Protocol IS NULL THROW 50001, 'Connection not found.', 1;
    IF @ResultsJson IS NOT NULL AND ISJSON(@ResultsJson) = 0 THROW 50001, 'Results must be a JSON array.', 1;

    DECLARE @MessageId BIGINT;
    SELECT @MessageId = Message_Id FROM dbo.tbl_lab_analyzer_raw_message WHERE Agent_Message_Guid = @AgentMessageGuid;
    IF @MessageId IS NOT NULL
    BEGIN
        SELECT @MessageId AS MessageId, CAST(1 AS BIT) AS Duplicate, 0 AS ResultsStored;
        RETURN;
    END

    BEGIN TRANSACTION;
    INSERT INTO dbo.tbl_lab_analyzer_raw_message
        (Connection_Id, Direction, Protocol, Message_Text, Agent_Message_Guid, Received_At, Parse_Status, Parse_Error)
    VALUES (@ConnectionId, @Direction, @Protocol, @MessageText, @AgentMessageGuid, ISNULL(@ReceivedAt, GETDATE()), @ParseStatus, @ParseError);
    SET @MessageId = SCOPE_IDENTITY();

    DECLARE @Stored INT = 0;
    IF @ResultsJson IS NOT NULL AND @Direction = 'IN'
    BEGIN
        INSERT INTO dbo.tbl_lab_analyzer_result
            (Message_Id, Connection_Id, Sample_Barcode, Analyzer_Test_Code, Result_Value, Unit, Abnormal_Flag, Is_Critical, Instrument_Result_Time)
        SELECT @MessageId, @ConnectionId, LTRIM(RTRIM(x.SampleBarcode)), LTRIM(RTRIM(x.AnalyzerTestCode)), x.ResultValue, x.Unit, x.AbnormalFlag,
               CASE WHEN UPPER(ISNULL(x.AbnormalFlag, '')) IN ('HH','LL','C','CH','CL','AA') THEN 1 ELSE 0 END,
               TRY_CAST(x.InstrumentResultTime AS DATETIME2)
        FROM OPENJSON(@ResultsJson) WITH
        (
            SampleBarcode        NVARCHAR(50)  '$.SampleBarcode',
            AnalyzerTestCode     NVARCHAR(50)  '$.AnalyzerTestCode',
            ResultValue          NVARCHAR(200) '$.ResultValue',
            Unit                 NVARCHAR(50)  '$.Unit',
            AbnormalFlag         NVARCHAR(10)  '$.AbnormalFlag',
            InstrumentResultTime NVARCHAR(40)  '$.InstrumentResultTime'
        ) x
        WHERE ISNULL(x.SampleBarcode, '') <> '' AND ISNULL(x.AnalyzerTestCode, '') <> '';
        SET @Stored = @@ROWCOUNT;
        EXEC dbo.usp_LabAnalyzer_ApplyMatching @ConnectionId = @ConnectionId, @MessageId = @MessageId;
    END
    COMMIT TRANSACTION;

    SELECT @MessageId AS MessageId, CAST(0 AS BIT) AS Duplicate, @Stored AS ResultsStored;
END
GO

-- 6. RESULT STAGING (review queue) AND RAW MESSAGE LOG ---------------------------------------------------------

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerResult_GetList
    @CompanyId    INT,
    @BranchId     INT = NULL,
    @ConnectionId INT = NULL,
    @Status       VARCHAR(20) = NULL,
    @Search       NVARCHAR(100) = NULL,
    @FromDate     DATETIME2 = NULL,
    @ToDate       DATETIME2 = NULL,
    @PageNumber   INT = 1,
    @PageSize     INT = 50
AS
BEGIN
    SET NOCOUNT ON;
    IF @PageNumber < 1 SET @PageNumber = 1;
    IF @PageSize < 1 OR @PageSize > 500 SET @PageSize = 50;

    SELECT COUNT(1) AS TotalCount
    FROM dbo.tbl_lab_analyzer_result r
    INNER JOIN dbo.tbl_lab_analyzer_connection c ON c.Connection_Id = r.Connection_Id
    WHERE c.CompanyId = @CompanyId AND (@BranchId IS NULL OR c.BranchId = @BranchId)
      AND (@ConnectionId IS NULL OR r.Connection_Id = @ConnectionId) AND (@Status IS NULL OR r.Status = @Status)
      AND (@FromDate IS NULL OR r.CreatedDate >= @FromDate) AND (@ToDate IS NULL OR r.CreatedDate < @ToDate)
      AND (@Search IS NULL OR r.Sample_Barcode LIKE '%' + @Search + '%' OR r.Analyzer_Test_Code LIKE '%' + @Search + '%');

    SELECT r.Result_Id, r.Message_Id, r.Connection_Id, c.Connection_Name, c.BranchId, b.BranchName, r.Sample_Barcode, r.Analyzer_Test_Code,
           r.Investigation_Id, i.Test_Code, i.Test_Name, r.SampleCollection_Id, r.LabOrderId, r.PatientId,
           r.Result_Value, r.Numeric_Value, r.Final_Value, r.Unit, r.Abnormal_Flag, r.Is_Critical, r.Instrument_Result_Time,
           r.Status, r.Reviewed_By, r.Reviewed_Date, r.Reject_Reason, r.CreatedDate
    FROM dbo.tbl_lab_analyzer_result r
    INNER JOIN dbo.tbl_lab_analyzer_connection c ON c.Connection_Id = r.Connection_Id
    LEFT JOIN dbo.BranchMaster b ON b.BranchID = c.BranchId
    LEFT JOIN dbo.LabInvestigationMaster i ON i.Test_ID = r.Investigation_Id
    WHERE c.CompanyId = @CompanyId AND (@BranchId IS NULL OR c.BranchId = @BranchId)
      AND (@ConnectionId IS NULL OR r.Connection_Id = @ConnectionId) AND (@Status IS NULL OR r.Status = @Status)
      AND (@FromDate IS NULL OR r.CreatedDate >= @FromDate) AND (@ToDate IS NULL OR r.CreatedDate < @ToDate)
      AND (@Search IS NULL OR r.Sample_Barcode LIKE '%' + @Search + '%' OR r.Analyzer_Test_Code LIKE '%' + @Search + '%')
    ORDER BY r.Result_Id DESC
    OFFSET (@PageNumber - 1) * @PageSize ROWS FETCH NEXT @PageSize ROWS ONLY;

    SELECT r.Status, COUNT(1) AS Cnt
    FROM dbo.tbl_lab_analyzer_result r
    INNER JOIN dbo.tbl_lab_analyzer_connection c ON c.Connection_Id = r.Connection_Id
    WHERE c.CompanyId = @CompanyId AND (@BranchId IS NULL OR c.BranchId = @BranchId)
      AND (@ConnectionId IS NULL OR r.Connection_Id = @ConnectionId)
      AND (@FromDate IS NULL OR r.CreatedDate >= @FromDate) AND (@ToDate IS NULL OR r.CreatedDate < @ToDate)
    GROUP BY r.Status;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerResult_GetById
    @Result_Id BIGINT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT r.Result_Id, r.Message_Id, r.Connection_Id, c.CompanyId, c.Connection_Name, c.BranchId, b.BranchName, r.Sample_Barcode,
           r.Analyzer_Test_Code, r.Investigation_Id, i.Test_Code, i.Test_Name, r.SampleCollection_Id, r.LabOrderId, r.PatientId,
           r.Result_Value, r.Numeric_Value, r.Final_Value, r.Unit, r.Abnormal_Flag, r.Is_Critical, r.Instrument_Result_Time,
           r.Status, r.Reviewed_By, r.Reviewed_Date, r.Reject_Reason, r.CreatedDate,
           m.Message_Text, m.Received_At, m.Parse_Status, m.Parse_Error
    FROM dbo.tbl_lab_analyzer_result r
    INNER JOIN dbo.tbl_lab_analyzer_connection c ON c.Connection_Id = r.Connection_Id
    INNER JOIN dbo.tbl_lab_analyzer_raw_message m ON m.Message_Id = r.Message_Id
    LEFT JOIN dbo.BranchMaster b ON b.BranchID = c.BranchId
    LEFT JOIN dbo.LabInvestigationMaster i ON i.Test_ID = r.Investigation_Id
    WHERE r.Result_Id = @Result_Id;
END
GO

-- Reject a result waiting for review (a reason is required). Nothing else about a result is editable.
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerResult_Reject
    @Result_Id BIGINT, @Reason NVARCHAR(300), @UserId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF LTRIM(RTRIM(ISNULL(@Reason, ''))) = '' THROW 50001, 'A reject reason is required.', 1;
    UPDATE dbo.tbl_lab_analyzer_result
    SET Status = 'REJECTED', Reject_Reason = LTRIM(RTRIM(@Reason)), Reviewed_By = @UserId, Reviewed_Date = GETDATE()
    WHERE Result_Id = @Result_Id AND Status IN ('PENDING_REVIEW','UNMAPPED','NO_ORDER');
    IF @@ROWCOUNT = 0 THROW 50001, 'Only a result that is waiting, unmapped or without an order can be rejected.', 1;
    SELECT 1 AS Affected;
END
GO

-- After a mapping was added or an order arrived late: re-run the matching of the connection's UNMAPPED / NO_ORDER results.
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerResult_Reprocess
    @ConnectionId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Before INT;
    SELECT @Before = COUNT(1) FROM dbo.tbl_lab_analyzer_result WHERE Connection_Id = @ConnectionId AND Status IN ('UNMAPPED','NO_ORDER');
    EXEC dbo.usp_LabAnalyzer_ApplyMatching @ConnectionId = @ConnectionId, @MessageId = NULL;
    SELECT @Before - COUNT(1) AS Resolved, COUNT(1) AS StillOpen
    FROM dbo.tbl_lab_analyzer_result WHERE Connection_Id = @ConnectionId AND Status IN ('UNMAPPED','NO_ORDER');
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerMessage_GetList
    @CompanyId    INT,
    @BranchId     INT = NULL,
    @ConnectionId INT = NULL,
    @Direction    VARCHAR(3) = NULL,
    @ParseStatus  VARCHAR(10) = NULL,
    @FromDate     DATETIME2 = NULL,
    @ToDate       DATETIME2 = NULL,
    @PageNumber   INT = 1,
    @PageSize     INT = 50
AS
BEGIN
    SET NOCOUNT ON;
    IF @PageNumber < 1 SET @PageNumber = 1;
    IF @PageSize < 1 OR @PageSize > 500 SET @PageSize = 50;

    SELECT COUNT(1) AS TotalCount
    FROM dbo.tbl_lab_analyzer_raw_message m
    INNER JOIN dbo.tbl_lab_analyzer_connection c ON c.Connection_Id = m.Connection_Id
    WHERE c.CompanyId = @CompanyId AND (@BranchId IS NULL OR c.BranchId = @BranchId)
      AND (@ConnectionId IS NULL OR m.Connection_Id = @ConnectionId) AND (@Direction IS NULL OR m.Direction = @Direction)
      AND (@ParseStatus IS NULL OR m.Parse_Status = @ParseStatus)
      AND (@FromDate IS NULL OR m.Received_At >= @FromDate) AND (@ToDate IS NULL OR m.Received_At < @ToDate);

    SELECT m.Message_Id, m.Connection_Id, c.Connection_Name, c.BranchId, b.BranchName, m.Direction, m.Protocol,
           LEFT(m.Message_Text, 200) AS Message_Preview, m.Received_At, m.Parse_Status, m.Parse_Error,
           (SELECT COUNT(1) FROM dbo.tbl_lab_analyzer_result r WHERE r.Message_Id = m.Message_Id) AS ResultCount
    FROM dbo.tbl_lab_analyzer_raw_message m
    INNER JOIN dbo.tbl_lab_analyzer_connection c ON c.Connection_Id = m.Connection_Id
    LEFT JOIN dbo.BranchMaster b ON b.BranchID = c.BranchId
    WHERE c.CompanyId = @CompanyId AND (@BranchId IS NULL OR c.BranchId = @BranchId)
      AND (@ConnectionId IS NULL OR m.Connection_Id = @ConnectionId) AND (@Direction IS NULL OR m.Direction = @Direction)
      AND (@ParseStatus IS NULL OR m.Parse_Status = @ParseStatus)
      AND (@FromDate IS NULL OR m.Received_At >= @FromDate) AND (@ToDate IS NULL OR m.Received_At < @ToDate)
    ORDER BY m.Message_Id DESC
    OFFSET (@PageNumber - 1) * @PageSize ROWS FETCH NEXT @PageSize ROWS ONLY;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAnalyzerMessage_GetById
    @Message_Id BIGINT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT m.Message_Id, m.Connection_Id, c.CompanyId, c.Connection_Name, c.BranchId, b.BranchName, m.Direction, m.Protocol,
           m.Message_Text, m.Received_At, m.Parse_Status, m.Parse_Error, m.Agent_Message_Guid
    FROM dbo.tbl_lab_analyzer_raw_message m
    INNER JOIN dbo.tbl_lab_analyzer_connection c ON c.Connection_Id = m.Connection_Id
    LEFT JOIN dbo.BranchMaster b ON b.BranchID = c.BranchId
    WHERE m.Message_Id = @Message_Id;

    SELECT r.Result_Id, r.Sample_Barcode, r.Analyzer_Test_Code, i.Test_Name, r.Result_Value, r.Final_Value, r.Unit, r.Abnormal_Flag,
           r.Is_Critical, r.Status
    FROM dbo.tbl_lab_analyzer_result r
    LEFT JOIN dbo.LabInvestigationMaster i ON i.Test_ID = r.Investigation_Id
    WHERE r.Message_Id = @Message_Id
    ORDER BY r.Result_Id;
END
GO

PRINT 'Script 2727 applied: lab analyser interface core (connections, mapping, raw messages, result staging).';
GO
