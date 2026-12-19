-- ============================================================================================================
-- Migration: 2693_tpa_desk_schema.sql  (2026-12-19)
-- TPA cashless plan, phases 2-9 in a simple form (Docs/TPA_Cashless_Development_Plan.docx). Tables, settings and
-- the shared functions. Procedures in 2694, patches of the pre-auth / claim procedures in 2695, pages in 2696.
--   * Hospital Settings > IPD > TPA / insurance (per branch). The TPA master's own hours / days (2670) win when set:
--       TpaIntimationHours (24)   - the TPA must be told within this many hours of admission
--       TpaPreAuthSlaMinutes (60) - IRDAI: cashless decision within 1 hour of the request (also enhancement)
--       TpaFinalSlaMinutes (180)  - IRDAI: final (discharge) authorisation within 3 hours
--       TpaClaimSubmitDays (15)   - claim file sent within this many days of the final bill
--       TpaQueryReplyDays (7)     - a TPA query answered within this many days
--       TpaWarnPercent (80)       - bill so far at this % of the approved amount: warning (100 % = over)
--       TpaPreAuthChecks (1)      - the pre-auth request needs intimation, policy check, consent (and MLC no. for MLC cases)
--       TpaRedFlagCheck (1)       - claim submit with a red flag needs a reason
--   * IpdTpaCase: one row per insurance admission - intimation, policy / eligibility check, data-sharing consent,
--     ICD-10 / procedure codes, investigation status, convert to cash, desk owner.
--   * IpdTpaCaseLog: notes, shift handover, investigator visits, financial counselling, grievance, red-flag overrides
--     and the case steps - one timeline with the pre-auth and claim events.
--   * IpdClaimSettlement: DeductionCode (reason of the disallowed part) and BatchRef (bulk settlement, one UTR).
--   * fn_Ipd_TpaSettings, fn_Ipd_TpaState (one status per admission with its clock), fn_Ipd_TpaRedFlags,
--     fn_Ipd_TpaPreAuthGaps.
-- Error numbers 58300-58399. Safe to re-run. Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ── 1. Hospital Settings ───────────────────────────────────────────────────────────────────────────────────────
IF COL_LENGTH('dbo.HospitalSettings', 'TpaIntimationHours') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD
        TpaIntimationHours   INT NOT NULL CONSTRAINT DF_HospitalSettings_TpaIntimationHours DEFAULT (24),
        TpaPreAuthSlaMinutes INT NOT NULL CONSTRAINT DF_HospitalSettings_TpaPreAuthSla DEFAULT (60),
        TpaFinalSlaMinutes   INT NOT NULL CONSTRAINT DF_HospitalSettings_TpaFinalSla DEFAULT (180),
        TpaClaimSubmitDays   INT NOT NULL CONSTRAINT DF_HospitalSettings_TpaClaimSubmitDays DEFAULT (15),
        TpaQueryReplyDays    INT NOT NULL CONSTRAINT DF_HospitalSettings_TpaQueryReplyDays DEFAULT (7),
        TpaWarnPercent       INT NOT NULL CONSTRAINT DF_HospitalSettings_TpaWarnPercent DEFAULT (80),
        TpaPreAuthChecks     BIT NOT NULL CONSTRAINT DF_HospitalSettings_TpaPreAuthChecks DEFAULT (1),
        TpaRedFlagCheck      BIT NOT NULL CONSTRAINT DF_HospitalSettings_TpaRedFlagCheck DEFAULT (1);
GO

-- ── 2. the TPA case of an admission ────────────────────────────────────────────────────────────────────────────
IF OBJECT_ID('dbo.IpdTpaCase', 'U') IS NULL
CREATE TABLE dbo.IpdTpaCase (
    AdmissionId        INT NOT NULL CONSTRAINT PK_IpdTpaCase PRIMARY KEY CONSTRAINT FK_IpdTpaCase_Adm REFERENCES dbo.IpdAdmission (AdmissionId),
    CompanyId          INT NOT NULL,
    BranchId           INT NOT NULL,
    IntimatedAt        DATETIME NULL,
    IntimationMode     VARCHAR(10) NULL,            -- PORTAL | EMAIL | PHONE | OTHER
    IntimationRef      NVARCHAR(60) NULL,
    PolicyFrom         DATE NULL,
    PolicyTo           DATE NULL,
    SumInsured         DECIMAL(18,2) NULL,
    BalanceSumInsured  DECIMAL(18,2) NULL,
    RoomEligibility    NVARCHAR(100) NULL,
    CoverNotes         NVARCHAR(500) NULL,          -- waiting periods, exclusions, sub-limits, maternity / newborn cover
    EligibilityAt      DATETIME NULL, EligibilityBy INT NULL,
    ConsentAt          DATETIME NULL, ConsentBy INT NULL,   -- patient consent to share records with the payer
    Icd10Code          NVARCHAR(20) NULL,
    ProcedureCode      NVARCHAR(30) NULL,
    InvestigationStatus VARCHAR(10) NULL,           -- UNDER | CLEARED
    ConvertedToCashAt  DATETIME NULL, ConvertReason NVARCHAR(300) NULL,
    OwnerUserId        INT NULL,
    CreatedBy INT NULL, CreatedDate DATETIME NOT NULL CONSTRAINT DF_IpdTpaCase_Created DEFAULT (GETDATE()),
    ModifiedBy INT NULL, ModifiedDate DATETIME NULL,
    CONSTRAINT CK_IpdTpaCase_Mode CHECK (IntimationMode IS NULL OR IntimationMode IN ('PORTAL', 'EMAIL', 'PHONE', 'OTHER')),
    CONSTRAINT CK_IpdTpaCase_Inv CHECK (InvestigationStatus IS NULL OR InvestigationStatus IN ('UNDER', 'CLEARED'))
);
GO
IF OBJECT_ID('dbo.IpdTpaCaseLog', 'U') IS NULL
CREATE TABLE dbo.IpdTpaCaseLog (
    LogId       INT IDENTITY(1,1) CONSTRAINT PK_IpdTpaCaseLog PRIMARY KEY,
    AdmissionId INT NOT NULL CONSTRAINT FK_IpdTpaCaseLog_Adm REFERENCES dbo.IpdAdmission (AdmissionId),
    Kind        VARCHAR(20) NOT NULL,
    EventAt     DATETIME NOT NULL,
    Remarks     NVARCHAR(1000) NULL,
    Extra       NVARCHAR(400) NULL,                 -- investigator name / agency, grievance level and reference ...
    CreatedBy INT NULL, CreatedDate DATETIME NOT NULL CONSTRAINT DF_IpdTpaCaseLog_Created DEFAULT (GETDATE()),
    CONSTRAINT CK_IpdTpaCaseLog_Kind CHECK (Kind IN ('NOTE', 'HANDOVER', 'INVESTIGATION', 'COUNSELLING', 'GRIEVANCE', 'REDFLAG_OVERRIDE',
                                                     'INTIMATION', 'ELIGIBILITY', 'CONSENT', 'CODES', 'CONVERT_CASH', 'OWNER'))
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_IpdTpaCaseLog_Adm' AND object_id = OBJECT_ID('dbo.IpdTpaCaseLog'))
    CREATE INDEX IX_IpdTpaCaseLog_Adm ON dbo.IpdTpaCaseLog (AdmissionId, EventAt);
GO

-- ── 3. settlement: reason of the deduction, bulk batch ─────────────────────────────────────────────────────────
IF COL_LENGTH('dbo.IpdClaimSettlement', 'DeductionCode') IS NULL
    ALTER TABLE dbo.IpdClaimSettlement ADD DeductionCode VARCHAR(20) NULL, BatchRef NVARCHAR(60) NULL;
GO

-- ── 4. settings of a branch for an admission's payer (the payer's own value wins) ──────────────────────────────
CREATE OR ALTER FUNCTION dbo.fn_Ipd_TpaSettings (@BranchId INT, @InsuranceTpaId INT)
RETURNS TABLE
AS RETURN
(
    SELECT CAST(COALESCE(NULLIF(m.IntimationHours, 0), hs.TpaIntimationHours, 24) AS INT) AS IntimationHours,
           CAST(ISNULL(hs.TpaPreAuthSlaMinutes, 60) AS INT) AS PreAuthSlaMinutes,
           CAST(ISNULL(hs.TpaFinalSlaMinutes, 180) AS INT) AS FinalSlaMinutes,
           CAST(COALESCE(NULLIF(m.ClaimSubmitDays, 0), hs.TpaClaimSubmitDays, 15) AS INT) AS ClaimSubmitDays,
           CAST(COALESCE(NULLIF(m.QueryReplyDays, 0), hs.TpaQueryReplyDays, 7) AS INT) AS QueryReplyDays,
           CAST(ISNULL(hs.TpaWarnPercent, 80) AS INT) AS WarnPercent,
           CAST(ISNULL(hs.TpaPreAuthChecks, 1) AS BIT) AS PreAuthChecks,
           CAST(ISNULL(hs.TpaRedFlagCheck, 1) AS BIT) AS RedFlagCheck
    FROM (SELECT 1 AS One) o
    OUTER APPLY (SELECT TOP 1 * FROM dbo.HospitalSettings x WHERE x.BranchID = @BranchId ORDER BY x.Id DESC) hs
    LEFT JOIN dbo.InsuranceTPAMaster m ON m.InsuranceTPA_ID = @InsuranceTpaId
);
GO

-- ── 5. one TPA status per admission, with the time it is in it and when it is due ──────────────────────────────
-- Step (for the step bar): 0 Intimated, 1 Policy check, 2 Pre-auth, 3 Approved, 4 Enhancement, 5 Final auth,
-- 6 Claim, 7 Submitted, 8 Settled; 9 = all done.
CREATE OR ALTER FUNCTION dbo.fn_Ipd_TpaState (@AdmissionId INT)
RETURNS TABLE
AS RETURN
(
    SELECT x.AdmissionId, x.Status, x.Step, x.Since, x.DueAt,
           CAST(CASE WHEN x.DueAt IS NOT NULL AND x.DueAt < GETDATE() THEN 1 ELSE 0 END AS BIT) AS Overdue,
           DATEDIFF(MINUTE, x.Since, GETDATE()) AS MinutesInStatus,
           x.InsuranceTpaId, x.PreAuthId, x.ClaimId
    FROM (
        SELECT a.AdmissionId, py.InsuranceTpaId, pa.PreAuthId, cl.ClaimId,
               CASE WHEN c.ConvertedToCashAt IS NOT NULL THEN 'CASH'
                    WHEN cl.ClaimId IS NOT NULL THEN CASE cl.Status WHEN 'SETTLED' THEN 'SETTLED' WHEN 'PART_SETTLED' THEN 'PART_SETTLED'
                                                                    WHEN 'QUERY' THEN 'CLAIM_QUERY' WHEN 'SUBMITTED' THEN 'CLAIM_SUBMITTED' ELSE 'CLAIM_PENDING' END
                    WHEN pa.PreAuthId IS NOT NULL AND pa.IsLive = 1 THEN CASE pa.Status WHEN 'DRAFT' THEN 'PREAUTH_DRAFT' WHEN 'REQUESTED' THEN 'PREAUTH_SENT'
                                                                    WHEN 'QUERY' THEN 'PREAUTH_QUERY' WHEN 'APPROVED' THEN 'APPROVED'
                                                                    WHEN 'ENHANCE_REQUESTED' THEN 'ENHANCE_SENT' WHEN 'FINAL_REQUESTED' THEN 'FINAL_SENT'
                                                                    ELSE 'FINAL_APPROVED' END
                    WHEN pa.Status = 'REJECTED' THEN 'REJECTED'
                    WHEN c.IntimatedAt IS NULL THEN 'INTIMATION_PENDING'
                    WHEN c.EligibilityAt IS NULL THEN 'ELIGIBILITY_PENDING'
                    ELSE 'PREAUTH_PENDING' END AS Status,
               CASE WHEN c.ConvertedToCashAt IS NOT NULL THEN -1
                    WHEN cl.ClaimId IS NOT NULL THEN CASE cl.Status WHEN 'SETTLED' THEN 9 WHEN 'OPEN' THEN 6 WHEN 'PART_SETTLED' THEN 8 ELSE 7 END
                    WHEN pa.PreAuthId IS NOT NULL AND pa.IsLive = 1 THEN CASE pa.Status WHEN 'DRAFT' THEN 2 WHEN 'REQUESTED' THEN 2
                                                                    WHEN 'QUERY' THEN CASE pa.PrevStatus WHEN 'FINAL_REQUESTED' THEN 5 WHEN 'ENHANCE_REQUESTED' THEN 4 ELSE 2 END
                                                                    WHEN 'APPROVED' THEN 4 WHEN 'ENHANCE_REQUESTED' THEN 4 WHEN 'FINAL_REQUESTED' THEN 5 ELSE 6 END
                    WHEN pa.Status = 'REJECTED' THEN 2
                    WHEN c.IntimatedAt IS NULL THEN 0
                    WHEN c.EligibilityAt IS NULL THEN 1
                    ELSE 2 END AS Step,
               CASE WHEN c.ConvertedToCashAt IS NOT NULL THEN c.ConvertedToCashAt
                    WHEN cl.ClaimId IS NOT NULL THEN CASE cl.Status WHEN 'OPEN' THEN cl.CreatedDate
                                                                    WHEN 'QUERY' THEN ISNULL(cq.LastQueryAt, cl.SubmittedAt)
                                                                    WHEN 'SUBMITTED' THEN cl.SubmittedAt
                                                                    ELSE ISNULL(CAST(cl.LastSettledOn AS DATETIME), cl.SubmittedAt) END
                    WHEN pa.PreAuthId IS NOT NULL AND pa.IsLive = 1 THEN ISNULL(pe.LastEventAt, pa.CreatedDate)
                    WHEN pa.Status = 'REJECTED' THEN pe.LastEventAt
                    WHEN c.IntimatedAt IS NULL THEN a.AdmissionAt
                    WHEN c.EligibilityAt IS NULL THEN c.IntimatedAt
                    ELSE c.EligibilityAt END AS Since,
               CASE WHEN c.ConvertedToCashAt IS NOT NULL THEN NULL
                    WHEN cl.ClaimId IS NOT NULL THEN CASE cl.Status WHEN 'OPEN' THEN DATEADD(DAY, st.ClaimSubmitDays, cl.CreatedDate)
                                                                    WHEN 'QUERY' THEN DATEADD(DAY, st.QueryReplyDays, ISNULL(cq.LastQueryAt, cl.SubmittedAt)) END
                    WHEN pa.PreAuthId IS NOT NULL AND pa.IsLive = 1 THEN CASE pa.Status WHEN 'REQUESTED' THEN DATEADD(MINUTE, st.PreAuthSlaMinutes, pa.RequestedAt)
                                                                    WHEN 'ENHANCE_REQUESTED' THEN DATEADD(MINUTE, st.PreAuthSlaMinutes, pe.LastEventAt)
                                                                    WHEN 'FINAL_REQUESTED' THEN DATEADD(MINUTE, st.FinalSlaMinutes, pa.FinalRequestedAt) END
                    WHEN pa.Status = 'REJECTED' THEN NULL
                    WHEN c.IntimatedAt IS NULL THEN DATEADD(HOUR, st.IntimationHours, a.AdmissionAt) END AS DueAt
        FROM dbo.IpdAdmission a
        LEFT JOIN dbo.IpdAdmissionPayer py ON py.AdmissionId = a.AdmissionId AND py.Seq = 1 AND py.PayerType = 'INSURANCE'
        LEFT JOIN dbo.IpdTpaCase c ON c.AdmissionId = a.AdmissionId
        OUTER APPLY (SELECT TOP 1 p.PreAuthId, p.Status, p.PrevStatus, p.IsLive, p.RequestedAt, p.FinalRequestedAt, p.CreatedDate
                     FROM dbo.IpdPreAuth p WHERE p.AdmissionId = a.AdmissionId AND p.Status <> 'CANCELLED'
                     ORDER BY p.IsLive DESC, p.PreAuthId DESC) pa
        OUTER APPLY (SELECT MAX(e.EventAt) AS LastEventAt FROM dbo.IpdPreAuthEvent e WHERE e.PreAuthId = pa.PreAuthId AND e.EventType <> 'NOTE') pe
        OUTER APPLY (SELECT TOP 1 k.ClaimId, k.Status, k.CreatedDate, k.SubmittedAt, k.LastSettledAt AS LastSettledOn
                     FROM dbo.IpdClaim k WHERE k.AdmissionId = a.AdmissionId AND k.IsLive = 1 ORDER BY k.ClaimId DESC) cl
        OUTER APPLY (SELECT MAX(e.EventAt) AS LastQueryAt FROM dbo.IpdClaimEvent e WHERE e.ClaimId = cl.ClaimId AND e.EventType = 'QUERY') cq
        CROSS APPLY dbo.fn_Ipd_TpaSettings(a.BranchId, py.InsuranceTpaId) st
        WHERE a.AdmissionId = @AdmissionId
    ) x
);
GO

-- ── 6. what the pre-auth request still needs (NULL = nothing) ──────────────────────────────────────────────────
CREATE OR ALTER FUNCTION dbo.fn_Ipd_TpaPreAuthGaps (@AdmissionId INT)
RETURNS TABLE
AS RETURN
(
    SELECT NULLIF(CONCAT(
               CASE WHEN c.IntimatedAt IS NULL THEN N'TPA intimation; ' ELSE N'' END,
               CASE WHEN c.EligibilityAt IS NULL THEN N'policy / eligibility check; ' ELSE N'' END,
               CASE WHEN c.ConsentAt IS NULL THEN N'patient consent to share records with the payer; ' ELSE N'' END,
               CASE WHEN a.IsMlc = 1 AND NULLIF(LTRIM(RTRIM(m.MlcNo)), N'') IS NULL THEN N'MLC number (accident / MLC case); ' ELSE N'' END), N'') AS Gaps
    FROM dbo.IpdAdmission a
    LEFT JOIN dbo.IpdTpaCase c ON c.AdmissionId = a.AdmissionId
    LEFT JOIN dbo.IpdMlc m ON m.AdmissionId = a.AdmissionId
    WHERE a.AdmissionId = @AdmissionId
);
GO

-- ── 7. red flags checked before the claim goes (hospital's own checks) ─────────────────────────────────────────
CREATE OR ALTER FUNCTION dbo.fn_Ipd_TpaRedFlags (@AdmissionId INT)
RETURNS TABLE
AS RETURN
(
    SELECT f.Code, f.Label
    FROM dbo.IpdAdmission a
    LEFT JOIN dbo.IpdTpaCase c ON c.AdmissionId = a.AdmissionId
    LEFT JOIN dbo.IpdMlc m ON m.AdmissionId = a.AdmissionId
    LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId AND b.Status = 'FINAL'
    OUTER APPLY (SELECT TOP 1 Authorised FROM dbo.fn_Ipd_PreAuthAuthorised(a.AdmissionId)) pa
    CROSS APPLY (VALUES
        ('SHORT_STAY', N'Stay under 24 hours (not day care)',
         CASE WHEN a.AdmissionType <> 'DAYCARE' AND DATEDIFF(MINUTE, a.AdmissionAt, ISNULL(a.DischargeAt, GETDATE())) < 1440 THEN 1 ELSE 0 END),
        ('READMIT', N'Re-admission within 30 days of an earlier stay',
         CASE WHEN a.ReadmitOfAdmissionId IS NOT NULL OR EXISTS (SELECT 1 FROM dbo.IpdAdmission p WHERE p.PatientId = a.PatientId AND p.AdmissionId <> a.AdmissionId
                    AND p.Status = 'DISCHARGED' AND p.DischargeAt BETWEEN DATEADD(DAY, -30, a.AdmissionAt) AND a.AdmissionAt) THEN 1 ELSE 0 END),
        ('MLC_MISSING', N'MLC case without the MLC number',
         CASE WHEN a.IsMlc = 1 AND NULLIF(LTRIM(RTRIM(m.MlcNo)), N'') IS NULL THEN 1 ELSE 0 END),
        ('POLICY_NEW', N'Admission within 30 days of the policy start',
         CASE WHEN c.PolicyFrom IS NOT NULL AND CAST(a.AdmissionAt AS DATE) < DATEADD(DAY, 30, c.PolicyFrom) THEN 1 ELSE 0 END),
        ('OVER_APPROVAL', N'Bill is more than the approved amount',
         CASE WHEN b.BillId IS NOT NULL AND ISNULL(pa.Authorised, 0) > 0 AND b.Net > pa.Authorised THEN 1 ELSE 0 END),
        ('INVESTIGATION', N'Under TPA investigation (not cleared)',
         CASE WHEN c.InvestigationStatus = 'UNDER' THEN 1 ELSE 0 END),
        ('NO_SUMMARY', N'Discharge summary not signed',
         CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.IpdDischargeSummary s WHERE s.AdmissionId = a.AdmissionId AND s.Status = 'SIGNED') THEN 1 ELSE 0 END)
    ) f (Code, Label, Hit)
    WHERE a.AdmissionId = @AdmissionId AND f.Hit = 1
);
GO
-- ── 8. open doctor queries of a case (2697 option TpaDoctorQuery), shown on the desk ───────────────────────────
CREATE OR ALTER FUNCTION dbo.fn_Ipd_TpaDoctorQueriesOpen (@AdmissionId INT)
RETURNS TABLE
AS RETURN
(
    SELECT CAST(CASE WHEN x.Q > x.R THEN x.Q - x.R ELSE 0 END AS INT) AS OpenQueries
    FROM (SELECT ISNULL(SUM(CASE WHEN Kind = 'DOCTOR_QUERY' THEN 1 ELSE 0 END), 0) AS Q, ISNULL(SUM(CASE WHEN Kind = 'DOCTOR_REPLY' THEN 1 ELSE 0 END), 0) AS R
          FROM dbo.IpdTpaCaseLog WHERE AdmissionId = @AdmissionId AND Kind IN ('DOCTOR_QUERY', 'DOCTOR_REPLY')) x
);
GO
PRINT 'Script 2693 applied: TPA desk tables, settings and functions.';
GO
