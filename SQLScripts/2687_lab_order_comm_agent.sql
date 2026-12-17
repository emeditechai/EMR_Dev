/*
    2687 - LAB B2C bill: "Com Agent" (commission agent)

    The B2C booking page gets a "Com Agent" dropdown: the franchises that have an IP for Agent (Doctor IP master, 2682)
    in the bill's branch. The chosen franchise is stored on the bill in the new column LabOrder.AgentCommID
    (= LabFranchiseMaster.Franchise_ID). Optional; B2B bills never set it.

      - dbo.LabOrder.AgentCommID   INT NULL, FK to dbo.LabFranchiseMaster(Franchise_ID)
      - dbo.usp_Lab_GetCommAgents  the dropdown list of a branch
      - dbo.usp_LabOrder_SetAgentComm  checks the agent (@ValidateOnly = 1, before the bill exists) and stores it

    Needs 2682 (Agent_IP_Hdr). Safe to re-run.
*/
SET NOCOUNT ON;
GO

IF COL_LENGTH('dbo.LabOrder', 'AgentCommID') IS NULL
    ALTER TABLE dbo.LabOrder ADD AgentCommID INT NULL;
GO

IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = 'FK_LabOrder_AgentComm_Franchise')
    ALTER TABLE dbo.LabOrder WITH CHECK ADD CONSTRAINT FK_LabOrder_AgentComm_Franchise
        FOREIGN KEY (AgentCommID) REFERENCES dbo.LabFranchiseMaster (Franchise_ID);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_LabOrder_AgentCommID' AND object_id = OBJECT_ID('dbo.LabOrder'))
    CREATE NONCLUSTERED INDEX IX_LabOrder_AgentCommID ON dbo.LabOrder (AgentCommID) WHERE AgentCommID IS NOT NULL;
GO

/* Com Agent dropdown of a branch: franchises with an IP for Agent (Agent_IP_Hdr, Agent_Type 'F') in that branch */
CREATE OR ALTER PROCEDURE dbo.usp_Lab_GetCommAgents
    @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT f.Franchise_ID AS FranchiseId, f.Franchise_Name AS FranchiseName
      FROM dbo.Agent_IP_Hdr h
      JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = h.Agent_ID AND h.Agent_Type = 'F'
     WHERE h.IsDeleted = 0
       AND h.Branch_ID = @BranchId
     ORDER BY f.Franchise_Name;
END
GO

/* Com Agent of a B2C bill. @ValidateOnly = 1: only checks (called before the bill is created, so a wrong agent never
   leaves a half-saved bill). The agent must be in the branch's Com Agent list (usp_Lab_GetCommAgents). */
CREATE OR ALTER PROCEDURE dbo.usp_LabOrder_SetAgentComm
    @LabOrderId   INT = NULL,
    @BranchId     INT,
    @AgentCommId  INT = NULL,
    @ValidateOnly BIT = 0
AS
BEGIN
    SET NOCOUNT ON;

    IF @AgentCommId IS NOT NULL AND @AgentCommId <= 0 SET @AgentCommId = NULL;

    IF @AgentCommId IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.Agent_IP_Hdr h
         WHERE h.Agent_Type = 'F' AND h.Agent_ID = @AgentCommId AND h.Branch_ID = @BranchId AND h.IsDeleted = 0)
    BEGIN
        RAISERROR('The selected Com Agent has no IP for Agent in this branch. Please choose another agent.', 16, 1);
        RETURN;
    END

    IF @ValidateOnly = 1 RETURN;

    UPDATE dbo.LabOrder
       SET AgentCommID = @AgentCommId
     WHERE LabOrderId = @LabOrderId
       AND ISNULL(IsB2B, 0) = 0;
END
GO
