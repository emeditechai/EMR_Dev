-- ============================================================================
-- Migration: 2634_ai_assist_learning.sql
-- Description: AI Assist (ML.NET) learns from use. Knowledge base and phrasings move to the database:
--   AiAssistEntry   - a topic of a page's assistant (Module 'PACKAGE' = Hospital Package page): title, answer, field
--   AiAssistPhrase  - ways of asking a topic: SEED (built in) or LEARNED (from users' questions marked helpful / corrected)
--   AiAssistLog     - every question asked, the topic matched, the score and the user's feedback
-- The built-in topics are seeded by EMR.Web on first start (PackageAssistant). Endpoints AssistFeedback / AssistTopics
-- follow the page's VIEW right. Re-runnable.
-- ============================================================================
SET NOCOUNT ON;
GO
IF OBJECT_ID(N'dbo.AiAssistEntry', N'U') IS NULL
CREATE TABLE dbo.AiAssistEntry
(
    EntryId     INT IDENTITY(1,1) CONSTRAINT PK_AiAssistEntry PRIMARY KEY,
    Module      VARCHAR(30)    NOT NULL,
    EntryKey    VARCHAR(60)    NOT NULL,
    Title       NVARCHAR(120)  NOT NULL,
    Answer      NVARCHAR(2000) NOT NULL,
    Field       VARCHAR(60)    NULL,
    IsActive    BIT            NOT NULL CONSTRAINT DF_AiAssistEntry_IsActive DEFAULT (1),
    CreatedDate DATETIME       NOT NULL CONSTRAINT DF_AiAssistEntry_Created DEFAULT (GETDATE()),
    CONSTRAINT UQ_AiAssistEntry UNIQUE (Module, EntryKey)
);
GO
IF OBJECT_ID(N'dbo.AiAssistPhrase', N'U') IS NULL
CREATE TABLE dbo.AiAssistPhrase
(
    PhraseId    INT IDENTITY(1,1) CONSTRAINT PK_AiAssistPhrase PRIMARY KEY,
    EntryId     INT           NOT NULL CONSTRAINT FK_AiAssistPhrase_Entry REFERENCES dbo.AiAssistEntry (EntryId) ON DELETE CASCADE,
    PhraseText  NVARCHAR(300) NOT NULL,
    Source      VARCHAR(10)   NOT NULL CONSTRAINT CK_AiAssistPhrase_Source CHECK (Source IN ('SEED', 'LEARNED')),
    CreatedBy   INT           NULL,
    CreatedDate DATETIME      NOT NULL CONSTRAINT DF_AiAssistPhrase_Created DEFAULT (GETDATE())
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_AiAssistPhrase_Text')
    CREATE UNIQUE INDEX UX_AiAssistPhrase_Text ON dbo.AiAssistPhrase (EntryId, PhraseText);
GO
IF OBJECT_ID(N'dbo.AiAssistLog', N'U') IS NULL
CREATE TABLE dbo.AiAssistLog
(
    LogId          BIGINT IDENTITY(1,1) CONSTRAINT PK_AiAssistLog PRIMARY KEY,
    Module         VARCHAR(30)   NOT NULL,
    Question       NVARCHAR(300) NOT NULL,
    MatchedEntryId INT           NULL,
    Score          DECIMAL(5,3)  NULL,
    Helpful        BIT           NULL,
    CorrectEntryId INT           NULL,
    CompanyId      INT           NULL,
    UserId         INT           NULL,
    CreatedDate    DATETIME      NOT NULL CONSTRAINT DF_AiAssistLog_Created DEFAULT (GETDATE())
);
GO
DECLARE @page INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'MASTER.HOSPITALPACKAGES' AND CompanyId = 1), @view INT;
SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
IF @page IS NOT NULL AND @view IS NOT NULL
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'POST', @Controller = N'HospitalPackages', @Action = N'AssistFeedback', @Source = 'SEED';
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'HospitalPackages', @Action = N'AssistTopics', @Source = 'SEED';
END
GO
PRINT '2634: AI Assist learning tables.';
GO
