-- ============================================================================================================
-- 2617: Investigation Master - every numeric test gets a proper standard reference range.
--   1. Fills the missing ranges: a numeric test (not a profile) with no active reference range gets the standard
--      range of the test with that name (standard adult textbook values; by gender and age where they differ).
--      A test with no unit gets the standard unit; a test whose unit differs from the standard one is skipped
--      and listed, so a lab that reports in other units is not given a wrong range.
--   2. Corrects the known-wrong ranges an earlier seed left behind - only where the rows still hold those exact
--      values, so a range the lab edited itself is never touched (old rows are soft-deleted, not removed):
--        Hemoglobin (Hb)   hand-entered test rows (female 12-26 y: 8 - 13 ...) -> infant / child / adult male /
--                          adult female ranges
--        Platelet Count    150000 - 450000 under the unit 10^3/uL -> unit cells/cu.mm; critical limits
--                          32000 / 200000 (every normal count was critical) -> below 20,000 or above 10,00,000
--        Serum Creatinine  critical 0.5 / 1.5 -> male 0.7 - 1.3, female 0.6 - 1.1, critical above 7.4 mg/dL
--        RBC, PCV, Uric Acid, ESR   one range for both -> male and female ranges
--        MCH               unit pg/mL -> pg;  HbA1c  test unit mg/dL -> % (its range is in %)
--        Vitamin D3, Vitamin B12, hs-CRP, ESR   test unit mg/dL (never had a range) -> ng/mL, pg/mL, mg/L, mm/hr
--        Dengue NS1 Antigen & IgM/IgG   the range 11 - 22 mg/dL on a qualitative test is removed (2618 makes the
--                          test a profile of Dengue NS1 Antigen / IgM / IgG)
--   3. Lists the numeric tests still without a range (custom tests with no standard by name).
--   Units are one global list in the app (usp_Api_LabUnitMaster_GetList): a unit is found by symbol, the company's
--   own first, then company 1's; a missing one (pg) is created.
--   Reference ranges are standard adult textbook values: have the pathologist review them before going live.
--   Settings at the top of the run:
--     @OnlyCompanyId  NULL = every active company; a CompanyId = only that company.
--     @PreviewOnly    1 = change nothing, only list what would change; 0 = apply.
-- Needs 2550. Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

-- ════════ SETTINGS ════════
DECLARE @OnlyCompanyId INT = NULL;   -- NULL = every active company; e.g. 3 = only company 3
DECLARE @PreviewOnly   BIT = 0;      -- 1 = preview only (nothing is changed); 0 = apply
-- ══════════════════════════

-- standard ranges by test name
DECLARE @R TABLE (Name NVARCHAR(200), Sym NVARCHAR(30), Gender VARCHAR(10), AF DECIMAL(6,2), AT DECIMAL(6,2), AU VARCHAR(10),
                  Lo DECIMAL(18,4), Hi DECIMAL(18,4), Tier VARCHAR(30), LoT DECIMAL(18,4), HiT DECIMAL(18,4),
                  Src NVARCHAR(200), Rem NVARCHAR(500), Common BIT, Notif BIT, Ack BIT);
INSERT @R VALUES
 (N'17-Hydroxy Progesterone', N'ng/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 2.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'24 Hour Urine Calcium', N'mg/24hr', 'All', 0.00, 100.00, 'Years', 100.0000, 300.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'24 Hour Urine Protein', N'mg/24hr', 'All', 0.00, 100.00, 'Years', 0.0000, 150.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Absolute Eosinophil Count (AEC)', N'cells/cu.mm', 'All', 0.00, 100.00, 'Years', 40.0000, 440.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Absolute Lymphocyte Count (ALC)', N'10^3/µL', 'All', 0.00, 100.00, 'Years', 1.0000, 3.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Absolute Neutrophil Count (ANC)', N'10^3/µL', 'All', 0.00, 100.00, 'Years', 2.0000, 7.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'ACTH (Adrenocorticotropic Hormone)', N'pg/mL', 'All', 0.00, 100.00, 'Years', 7.2000, 63.3000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Activated Partial Thromboplastin Time (APTT)', N'sec', 'All', 0.00, 100.00, 'Years', 25.0000, 35.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'AFP (Alpha Fetoprotein)', N'ng/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 10.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Albumin / Globulin (A/G) Ratio', N'Ratio', 'All', 0.00, 100.00, 'Years', 1.2000, 2.2000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 1.2 - 2.2', 1, 0, 0),
 (N'Aldosterone', N'ng/dL', 'All', 0.00, 100.00, 'Years', 3.0000, 16.0000, NULL, NULL, NULL, N'Standard adult reference', N'Upright position.', 1, 0, 0),
 (N'Alkaline Phosphatase (ALP)', N'U/L', 'All', 0.00, 100.00, 'Years', 44.0000, 147.0000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 44 - 147 U/L', 1, 0, 0),
 (N'Anti-CCP Antibody', N'U/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 17.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Anti-dsDNA Antibody', N'IU/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 100.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Anti-HBs Antibody (Quantitative)', N'mIU/mL', 'All', 0.00, 100.00, 'Years', 10.0000, NULL, NULL, NULL, NULL, N'Standard adult reference', N'10 mIU/mL and above: protective (immune).', 1, 0, 0),
 (N'Anti-Mullerian Hormone (AMH)', N'ng/mL', 'Female', 0.00, 100.00, 'Years', 1.0000, 3.5000, NULL, NULL, NULL, N'Standard adult reference', N'Below 1.0: low ovarian reserve; above 3.5: high (consider PCOS).', 0, 0, 0),
 (N'Anti-Thyroglobulin Antibody', N'IU/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 115.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Anti-TPO Antibody', N'IU/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 34.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Anti-tTG IgA (Celiac)', N'U/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 20.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Antithrombin III Activity', N'%', 'All', 0.00, 100.00, 'Years', 80.0000, 120.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Apolipoprotein A1', N'mg/dL', 'Female', 0.00, 100.00, 'Years', 108.0000, 225.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Apolipoprotein A1', N'mg/dL', 'Male', 0.00, 100.00, 'Years', 104.0000, 202.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Apolipoprotein B', N'mg/dL', 'Female', 0.00, 100.00, 'Years', 60.0000, 117.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Apolipoprotein B', N'mg/dL', 'Male', 0.00, 100.00, 'Years', 66.0000, 133.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'ASO Titre (Anti-Streptolysin O)', N'IU/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 200.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Average Blood Glucose (eAG)', N'mg/dL', 'All', 0.00, 100.00, 'Years', 70.0000, 126.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Basophils', N'%', 'All', 0.00, 100.00, 'Years', 0.0000, 1.0000, NULL, NULL, NULL, N'Standard Hematology', N'Normal: 0 - 1%', 1, 0, 0),
 (N'Beta hCG (Serum)', N'mIU/mL', 'Female', 0.00, 100.00, 'Years', 0.0000, 5.0000, NULL, NULL, NULL, N'CLIA Method', N'Non-pregnant: below 5 mIU/mL (negative). 5 - 25 mIU/mL: borderline, repeat after 48 hours. 25 mIU/mL and above: suggests pregnancy.', 0, 0, 0),
 (N'Beta hCG (Serum)', N'mIU/mL', 'Male', 0.00, 100.00, 'Years', 0.0000, 2.0000, NULL, NULL, NULL, N'CLIA Method', N'Male: below 2 mIU/mL.', 0, 0, 0),
 (N'Beta-2 Microglobulin', N'mg/L', 'All', 0.00, 100.00, 'Years', 0.8000, 2.2000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Bleeding Time (BT)', N'min', 'All', 0.00, 100.00, 'Years', 1.0000, 6.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Blood Urea', N'mg/dL', 'All', 0.00, 100.00, 'Years', 15.0000, 45.0000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 15 - 45 mg/dL', 1, 0, 0),
 (N'Blood Urea Nitrogen (BUN)', N'mg/dL', 'All', 0.00, 100.00, 'Years', 7.0000, 20.0000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 7 - 20 mg/dL', 1, 0, 0),
 (N'Body Fluid ADA', N'U/L', 'All', 0.00, 100.00, 'Years', 0.0000, 40.0000, NULL, NULL, NULL, N'Clinical practice', N'>= 40 U/L suggests tuberculous effusion.', 1, 0, 0),
 (N'Body Fluid ADA (Adenosine Deaminase)', N'U/L', 'All', 0.00, 100.00, 'Years', 0.0000, 40.0000, NULL, NULL, NULL, N'Standard adult reference', N'Pleural fluid: 40 U/L and above supports tuberculosis.', 1, 0, 0),
 (N'Body Fluid Glucose', N'mg/dL', 'All', 0.00, 100.00, 'Years', 60.0000, NULL, NULL, NULL, NULL, N'Clinical practice', N'< 60 mg/dL seen in infection, malignancy, rheumatoid effusion.', 1, 0, 0),
 (N'Body Fluid LDH', N'U/L', 'All', 0.00, 100.00, 'Years', 0.0000, 200.0000, NULL, NULL, NULL, N'Light''s criteria / clinical practice', N'Transudate usually < 200 U/L; confirm with Light''s criteria using serum LDH.', 1, 0, 0),
 (N'Body Fluid Lymphocytes', N'%', 'All', 0.00, 100.00, 'Years', 0.0000, 100.0000, NULL, NULL, NULL, N'Clinical practice', N'No normal range; interpret with total cell count.', 1, 0, 0),
 (N'Body Fluid Neutrophils', N'%', 'All', 0.00, 100.00, 'Years', 0.0000, 100.0000, NULL, NULL, NULL, N'Clinical practice', N'No normal range; interpret with total cell count.', 1, 0, 0),
 (N'Body Fluid Protein', N'g/dL', 'All', 0.00, 100.00, 'Years', 0.0000, 3.0000, NULL, NULL, NULL, N'Light''s criteria / clinical practice', N'< 3 g/dL suggests transudate; confirm with Light''s criteria using serum values.', 1, 0, 0),
 (N'Body Fluid Total Cell Count', N'cells/cu.mm', 'All', 0.00, 100.00, 'Years', 0.0000, 1000.0000, NULL, NULL, NULL, N'Clinical practice', N'Transudate usually < 1000/cu.mm. Ascitic neutrophils >= 250/cu.mm suggests SBP.', 1, 0, 0),
 (N'C-Peptide (Fasting)', N'ng/mL', 'All', 0.00, 100.00, 'Years', 1.1000, 4.4000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'C-Reactive Protein (CRP, Quantitative)', N'mg/L', 'All', 0.00, 100.00, 'Years', 0.0000, 6.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'CA 15-3', N'U/mL', 'Female', 0.00, 100.00, 'Years', 0.0000, 25.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'CA 19-9', N'U/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 37.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'CA-125', N'U/mL', 'Female', 0.00, 100.00, 'Years', 0.0000, 35.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Calcitonin', N'pg/mL', 'Female', 0.00, 100.00, 'Years', 0.0000, 5.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Calcitonin', N'pg/mL', 'Male', 0.00, 100.00, 'Years', 0.0000, 8.4000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'CEA (Carcinoembryonic Antigen)', N'ng/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 5.0000, NULL, NULL, NULL, N'Standard adult reference', N'Non-smokers below 5; smokers may be up to 10.', 1, 0, 0),
 (N'CK-MB', N'U/L', 'All', 0, 100, 'Years', 0, 25, NULL, NULL, NULL, N'Standard adult reference', N'CK-MB activity. Rises 4 - 6 hours after myocardial injury.', 1, 0, 0),
 (N'Clotting Time (CT)', N'min', 'All', 0.00, 100.00, 'Years', 4.0000, 10.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Complement C3', N'mg/dL', 'All', 0.00, 100.00, 'Years', 90.0000, 180.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Complement C4', N'mg/dL', 'All', 0.00, 100.00, 'Years', 10.0000, 40.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Cortisol (Evening, 4 PM)', N'µg/dL', 'All', 0.00, 100.00, 'Years', 2.3000, 11.9000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Cortisol (Morning, 8 AM)', N'µg/dL', 'All', 0.00, 100.00, 'Years', 6.2000, 19.4000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Creatine Phosphokinase (CPK) Total', N'U/L', 'Female', 0.00, 100.00, 'Years', 26.0000, 192.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Creatine Phosphokinase (CPK) Total', N'U/L', 'Male', 0.00, 100.00, 'Years', 39.0000, 308.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Creatinine Clearance (24 Hour Urine)', N'mL/min', 'Female', 0.00, 100.00, 'Years', 88.0000, 128.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Creatinine Clearance (24 Hour Urine)', N'mL/min', 'Male', 0.00, 100.00, 'Years', 97.0000, 137.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'CSF Chloride', N'mmol/L', 'All', 0.00, 100.00, 'Years', 118.0000, 132.0000, NULL, NULL, NULL, N'Standard Clinical Pathology', NULL, 1, 0, 0),
 (N'CSF Glucose', N'mg/dL', 'All', 0.00, 100.00, 'Years', 40.0000, 70.0000, NULL, NULL, NULL, N'Standard Clinical Pathology', N'About 60% of blood glucose; interpret with a simultaneous blood glucose.', 1, 0, 0),
 (N'CSF Lymphocytes', N'%', 'All', 0.00, 100.00, 'Years', 40.0000, 80.0000, NULL, NULL, NULL, N'Standard Clinical Pathology', N'Adult differential.', 1, 0, 0),
 (N'CSF Neutrophils', N'%', 'All', 0.00, 100.00, 'Years', 0.0000, 6.0000, NULL, NULL, NULL, N'Standard Clinical Pathology', N'Adult differential.', 1, 0, 0),
 (N'CSF Protein', N'mg/dL', 'All', 0.00, 100.00, 'Years', 15.0000, 45.0000, NULL, NULL, NULL, N'Standard Clinical Pathology', N'Adult reference; neonatal and paediatric values are higher - add age bands.', 1, 0, 0),
 (N'CSF Total Cell Count', N'cells/cu.mm', 'All', 0.00, 100.00, 'Years', 0.0000, 5.0000, NULL, NULL, NULL, N'Standard Clinical Pathology', N'Adult reference; neonates may have up to 30 cells/cu.mm.', 1, 0, 0),
 (N'Cystatin C', N'mg/L', 'All', 0.00, 100.00, 'Years', 0.6000, 1.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'D-Dimer', N'ng/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 500.0000, NULL, NULL, NULL, N'Standard adult reference', N'FEU; below 500 ng/mL makes DVT / PE unlikely.', 1, 0, 0),
 (N'DHEA-S (Dehydroepiandrosterone Sulphate)', N'µg/dL', 'Female', 0.00, 100.00, 'Years', 35.0000, 430.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'DHEA-S (Dehydroepiandrosterone Sulphate)', N'µg/dL', 'Male', 0.00, 100.00, 'Years', 80.0000, 560.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Eosinophils', N'%', 'All', 0.00, 100.00, 'Years', 1.0000, 6.0000, NULL, NULL, NULL, N'Standard Hematology', N'Normal: 1 - 6%', 1, 0, 0),
 (N'Erythrocyte Sedimentation Rate (ESR)', N'mm/hr', 'Female', 0, 100, 'Years', 0, 20, NULL, NULL, NULL, N'Westergren Method', N'Westergren, 1st hour. Adult female.', 0, 0, 0),
 (N'Erythrocyte Sedimentation Rate (ESR)', N'mm/hr', 'Male', 0, 100, 'Years', 0, 15, NULL, NULL, NULL, N'Westergren Method', N'Westergren, 1st hour. Adult male.', 0, 0, 0),
 (N'ESR', N'mm/hr', 'Female', 0, 100, 'Years', 0, 20, NULL, NULL, NULL, N'Westergren Method', N'Westergren, 1st hour. Adult female.', 0, 0, 0),
 (N'ESR', N'mm/hr', 'Male', 0, 100, 'Years', 0, 15, NULL, NULL, NULL, N'Westergren Method', N'Westergren, 1st hour. Adult male.', 0, 0, 0),
 (N'Estradiol (E2)', N'pg/mL', 'Female', 0.00, 100.00, 'Years', 12.5000, 166.0000, NULL, NULL, NULL, N'Standard adult reference', N'Female: follicular 12.5 - 166; ovulation 85.8 - 498; luteal 43.8 - 211; post-menopause below 54.7.', 0, 0, 0),
 (N'Estradiol (E2)', N'pg/mL', 'Male', 0.00, 100.00, 'Years', 11.0000, 44.0000, NULL, NULL, NULL, N'Standard adult reference', N'Female: follicular 12.5 - 166; ovulation 85.8 - 498; luteal 43.8 - 211; post-menopause below 54.7.', 0, 0, 0),
 (N'Factor IX Assay', N'%', 'All', 0.00, 100.00, 'Years', 50.0000, 150.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Factor VIII Assay', N'%', 'All', 0.00, 100.00, 'Years', 50.0000, 150.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Fasting Blood Sugar (FBS)', N'mg/dL', 'All', 0.00, 100.00, 'Years', 70.0000, 100.0000, NULL, NULL, NULL, N'ADA Guidelines', N'Normal: 70-100 mg/dL, Impaired: 101-125 mg/dL, Diabetic: >=126 mg/dL', 1, 0, 0),
 (N'Fasting Insulin', N'µIU/mL', 'All', 0.00, 100.00, 'Years', 2.6000, 24.9000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Fibrin Degradation Products (FDP)', N'µg/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 5.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Folic Acid (Serum Folate)', N'ng/mL', 'All', 0.00, 100.00, 'Years', 3.1000, 17.5000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Follicle Stimulating Hormone (FSH)', N'mIU/mL', 'Female', 0.00, 100.00, 'Years', 3.5000, 12.5000, NULL, NULL, NULL, N'Standard adult reference', N'Female: follicular 3.5 - 12.5; mid-cycle 4.7 - 21.5; luteal 1.7 - 7.7; post-menopause 25.8 - 134.8.', 0, 0, 0),
 (N'Follicle Stimulating Hormone (FSH)', N'mIU/mL', 'Male', 0.00, 100.00, 'Years', 1.5000, 12.4000, NULL, NULL, NULL, N'Standard adult reference', N'Female: follicular 3.5 - 12.5; mid-cycle 4.7 - 21.5; luteal 1.7 - 7.7; post-menopause 25.8 - 134.8.', 0, 0, 0),
 (N'Free T3 (FT3)', N'pg/mL', 'All', 0.00, 100.00, 'Years', 2.0000, 4.4000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Free T4 (FT4)', N'ng/dL', 'All', 0.00, 100.00, 'Years', 0.9300, 1.7000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Fructosamine', N'µmol/L', 'All', 0.00, 100.00, 'Years', 205.0000, 285.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'G6PD (Quantitative)', N'U/g Hb', 'All', 0.00, 100.00, 'Years', 6.9700, 20.5000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Gamma Glutamyl Transferase (GGT)', N'U/L', 'Female', 0.00, 100.00, 'Years', 6.0000, 42.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Gamma Glutamyl Transferase (GGT)', N'U/L', 'Male', 0.00, 100.00, 'Years', 10.0000, 71.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Glucose Challenge Test (GCT, 50 g)', N'mg/dL', 'Female', 0.00, 100.00, 'Years', 0.0000, 140.0000, NULL, NULL, NULL, N'Standard adult reference', N'1 hour after 50 g glucose; 140 and above needs a full OGTT.', 0, 0, 0),
 (N'Growth Hormone (GH)', N'ng/mL', 'Female', 0.00, 100.00, 'Years', 0.0000, 8.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Growth Hormone (GH)', N'ng/mL', 'Male', 0.00, 100.00, 'Years', 0.0000, 3.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'HbA1c (Glycated Hemoglobin)', N'%', 'All', 0.00, 100.00, 'Years', 4.0000, 5.6000, NULL, NULL, NULL, N'ADA Guidelines', N'Normal: <5.7%, Prediabetes: 5.7-6.4%, Diabetes: >=6.5%', 1, 0, 0),
 (N'HDL Cholesterol (Good Cholesterol)', N'mg/dL', 'All', 0.00, 100.00, 'Years', 40.0000, 60.0000, NULL, NULL, NULL, N'NCEP Guidelines', N'Major risk factor: <40 mg/dL, Protective: >=60 mg/dL', 1, 0, 0),
 (N'Hemoglobin (Hb)', N'g/dL', 'All', 0, 0, 'Years', 9.5, 13.5, NULL, NULL, NULL, N'Standard Hematology', N'Infant (under 1 year). Newborn (first 2 weeks): 14.5 - 22.5 g/dL.', 0, 0, 0),
 (N'Hemoglobin (Hb)', N'g/dL', 'All', 1, 5, 'Years', 11.0, 14.0, NULL, NULL, NULL, N'Standard Hematology', N'Child 1 - 5 years.', 0, 0, 0),
 (N'Hemoglobin (Hb)', N'g/dL', 'All', 6, 11, 'Years', 11.5, 15.5, NULL, NULL, NULL, N'Standard Hematology', N'Child 6 - 11 years.', 0, 0, 0),
 (N'Hemoglobin (Hb)', N'g/dL', 'Female', 12, 100, 'Years', 12.0, 15.0, NULL, NULL, NULL, N'Standard Hematology', N'Adult female. Pregnancy: 11.0 g/dL and above.', 0, 0, 0),
 (N'Hemoglobin (Hb)', N'g/dL', 'Male', 12, 100, 'Years', 13.0, 17.0, NULL, NULL, NULL, N'Standard Hematology', N'Adult male.', 0, 0, 0),
 (N'High Sensitivity C-Reactive Protein (hs-CRP)', N'mg/L', 'All', 0, 100, 'Years', 0, 3.0, NULL, NULL, NULL, N'American Heart Association', N'Cardiac risk: below 1.0 low; 1.0 - 3.0 average; above 3.0 high. Above 10: acute inflammation.', 1, 0, 0),
 (N'Homocysteine', N'µmol/L', 'All', 0.00, 100.00, 'Years', 5.0000, 15.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'IGF-1 (Insulin-like Growth Factor 1)', N'ng/mL', 'All', 0.00, 100.00, 'Years', 115.0000, 307.0000, NULL, NULL, NULL, N'Standard adult reference', N'Adult 21 - 50 years; varies with age.', 1, 0, 0),
 (N'Immotile Sperm (IM)', N'%', 'All', 0.00, 100.00, 'Years', 0.0000, 100.0000, NULL, NULL, NULL, N'WHO Laboratory Manual 6th Ed. (2021)', N'No WHO reference limit.', 1, 0, 0),
 (N'Immunoglobulin A (IgA)', N'mg/dL', 'All', 0.00, 100.00, 'Years', 70.0000, 400.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Immunoglobulin G (IgG)', N'mg/dL', 'All', 0.00, 100.00, 'Years', 700.0000, 1600.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Immunoglobulin M (IgM)', N'mg/dL', 'All', 0.00, 100.00, 'Years', 40.0000, 230.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'International Normalized Ratio (INR)', N'Ratio', 'All', 0.00, 100.00, 'Years', 0.8000, 1.1000, NULL, NULL, NULL, N'Standard adult reference', N'On oral anticoagulants the target is usually 2.0 - 3.0.', 1, 0, 0),
 (N'Ionized Calcium', N'mmol/L', 'All', 0.00, 100.00, 'Years', 1.1200, 1.3200, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Lactate Dehydrogenase (LDH)', N'U/L', 'All', 0.00, 100.00, 'Years', 140.0000, 280.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'LDL / HDL Ratio', N'Ratio', 'All', 0.00, 100.00, 'Years', 0.0000, 3.5000, NULL, NULL, NULL, N'American Heart Association', N'Desirable: <3.0, Borderline: 3.0-3.5, High risk: >3.5', 1, 0, 0),
 (N'LDL Cholesterol (Bad Cholesterol)', N'mg/dL', 'All', 0.00, 100.00, 'Years', 0.0000, 100.0000, NULL, NULL, NULL, N'NCEP Guidelines', N'Optimal: <100 mg/dL, Near optimal: 100-129, Borderline: 130-159, High: 160-189, Very high: >=190', 1, 0, 0),
 (N'Lipoprotein (a)', N'mg/dL', 'All', 0.00, 100.00, 'Years', 0.0000, 30.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Luteinizing Hormone (LH)', N'mIU/mL', 'Female', 0.00, 100.00, 'Years', 2.4000, 12.6000, NULL, NULL, NULL, N'Standard adult reference', N'Female: follicular phase 2.4 - 12.6; mid-cycle 14 - 96; luteal 1.0 - 11.4; post-menopause 7.7 - 59.', 0, 0, 0),
 (N'Luteinizing Hormone (LH)', N'mIU/mL', 'Male', 0.00, 100.00, 'Years', 1.7000, 8.6000, NULL, NULL, NULL, N'Standard adult reference', N'Female: follicular phase 2.4 - 12.6; mid-cycle 14 - 96; luteal 1.0 - 11.4; post-menopause 7.7 - 59.', 0, 0, 0),
 (N'Lymphocytes', N'%', 'All', 0.00, 100.00, 'Years', 20.0000, 45.0000, NULL, NULL, NULL, N'Standard Hematology', N'Normal: 20 - 45%', 1, 0, 0),
 (N'Mantoux Test (Tuberculin Skin Test)', N'mm', 'All', 0.00, 100.00, 'Years', 0.0000, 10.0000, NULL, NULL, NULL, N'Standard adult reference', N'Induration below 10 mm: negative (below 5 mm in immunocompromised).', 1, 0, 0),
 (N'MCHC', N'g/dL', 'All', 0.00, 100.00, 'Years', 32.0000, 36.0000, NULL, NULL, NULL, N'Standard Hematology', N'Normal: 32 - 36 g/dL', 1, 0, 0),
 (N'Mean Corpuscular Hemoglobin (MCH)', N'pg', 'All', 0.00, 100.00, 'Years', 27.0000, 32.0000, NULL, NULL, NULL, N'Standard Hematology', N'Normal: 27 - 32 pg', 1, 0, 0),
 (N'Mean Corpuscular Volume (MCV)', N'fL', 'All', 0.00, 100.00, 'Years', 80.0000, 100.0000, NULL, NULL, NULL, N'Standard Hematology', N'Normal: 80 - 100 fL', 1, 0, 0),
 (N'Mean Platelet Volume (MPV)', N'fL', 'All', 0.00, 100.00, 'Years', 7.5000, 11.5000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Monocytes', N'%', 'All', 0.00, 100.00, 'Years', 2.0000, 10.0000, NULL, NULL, NULL, N'Standard Hematology', N'Normal: 2 - 10%', 1, 0, 0),
 (N'Neutrophils', N'%', 'All', 0.00, 100.00, 'Years', 40.0000, 75.0000, NULL, NULL, NULL, N'Standard Hematology', N'Normal: 40 - 75%', 1, 0, 0),
 (N'Non-HDL Cholesterol', N'mg/dL', 'All', 0.00, 100.00, 'Years', 0.0000, 130.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Non-Progressive Motility (NP)', N'%', 'All', 0.00, 100.00, 'Years', 0.0000, 100.0000, NULL, NULL, NULL, N'WHO Laboratory Manual 6th Ed. (2021)', N'No separate WHO reference limit; interpret with total motility (>= 42%).', 1, 0, 0),
 (N'Normal Morphology', N'%', 'All', 0.00, 100.00, 'Years', 4.0000, NULL, NULL, NULL, NULL, N'WHO Laboratory Manual 6th Ed. (2021)', N'Lower reference limit (strict criteria).', 1, 0, 0),
 (N'NT-proBNP', N'pg/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 125.0000, NULL, NULL, NULL, N'Standard adult reference', N'Below 125 pg/mL (under 75 years); below 450 pg/mL (75 years and above).', 1, 0, 0),
 (N'Packed Cell Volume (PCV / Hematocrit)', N'%', 'Female', 0, 100, 'Years', 36, 46, NULL, NULL, NULL, N'Standard Hematology', N'Adult female.', 0, 0, 0),
 (N'Packed Cell Volume (PCV / Hematocrit)', N'%', 'Male', 0, 100, 'Years', 40, 50, NULL, NULL, NULL, N'Standard Hematology', N'Adult male.', 0, 0, 0),
 (N'Parathyroid Hormone (PTH, Intact)', N'pg/mL', 'All', 0.00, 100.00, 'Years', 15.0000, 65.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Plasma Ammonia', N'µmol/L', 'All', 0.00, 100.00, 'Years', 11.0000, 32.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Plasma Fibrinogen', N'mg/dL', 'All', 0.00, 100.00, 'Years', 200.0000, 400.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Plasma Lactate', N'mmol/L', 'All', 0.00, 100.00, 'Years', 0.5000, 2.2000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Platelet Count', N'cells/cu.mm', 'All', 0, 100, 'Years', 150000, 450000, 'Critical Value', 20000, 1000000, N'Standard Hematology', N'Normal: 1.5 - 4.5 lakhs/cu.mm. Critical: below 20,000 or above 10,00,000 /cu.mm.', 1, 0, 0),
 (N'Post Prandial Blood Sugar (PPBS)', N'mg/dL', 'All', 0.00, 100.00, 'Years', 70.0000, 140.0000, NULL, NULL, NULL, N'ADA Guidelines', N'Normal: <140 mg/dL, Impaired: 140-199 mg/dL, Diabetic: >=200 mg/dL', 1, 0, 0),
 (N'Post Prandial Insulin', N'µIU/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 60.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Procalcitonin (PCT)', N'ng/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 0.5000, NULL, NULL, NULL, N'Standard adult reference', N'Below 0.5 ng/mL: systemic bacterial infection unlikely; 2 and above: likely sepsis.', 1, 0, 0),
 (N'Progesterone', N'ng/mL', 'Female', 0.00, 100.00, 'Years', 0.2000, 1.5000, NULL, NULL, NULL, N'Standard adult reference', N'Female: follicular 0.2 - 1.5; luteal 1.7 - 27.0; post-menopause below 0.8.', 0, 0, 0),
 (N'Progesterone', N'ng/mL', 'Male', 0.00, 100.00, 'Years', 0.2000, 1.4000, NULL, NULL, NULL, N'Standard adult reference', N'Female: follicular 0.2 - 1.5; luteal 1.7 - 27.0; post-menopause below 0.8.', 0, 0, 0),
 (N'Progressive Motility (PR)', N'%', 'All', 0.00, 100.00, 'Years', 30.0000, NULL, NULL, NULL, NULL, N'WHO Laboratory Manual 6th Ed. (2021)', N'Lower reference limit. Total motility (PR + NP) lower limit is 42%.', 1, 0, 0),
 (N'Prolactin', N'ng/mL', 'Female', 0.00, 100.00, 'Years', 4.8000, 23.3000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Prolactin', N'ng/mL', 'Male', 0.00, 100.00, 'Years', 4.0000, 15.2000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Protein C Activity', N'%', 'All', 0.00, 100.00, 'Years', 70.0000, 140.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Protein S Activity', N'%', 'All', 0.00, 100.00, 'Years', 65.0000, 140.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Prothrombin Time (PT)', N'sec', 'All', 0.00, 100.00, 'Years', 11.0000, 13.5000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'PSA (Free)', N'ng/mL', 'Male', 0.00, 100.00, 'Years', 0.0000, 0.9300, NULL, NULL, NULL, N'Standard adult reference', N'Free / total PSA ratio above 25% favours a benign cause.', 0, 0, 0),
 (N'PSA (Prostate Specific Antigen, Total)', N'ng/mL', 'Male', 0.00, 100.00, 'Years', 0.0000, 4.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Random Blood Sugar (RBS)', N'mg/dL', 'All', 0.00, 100.00, 'Years', 70.0000, 140.0000, NULL, NULL, NULL, N'Standard adult reference', N'Random: below 140 mg/dL normal; 200 and above with symptoms suggests diabetes.', 1, 0, 0),
 (N'Red Blood Cell Count (RBC)', N'10^6/µL', 'Female', 0, 100, 'Years', 3.8, 4.8, NULL, NULL, NULL, N'Standard Hematology', N'Adult female: 3.8 - 4.8 million/cu.mm.', 0, 0, 0),
 (N'Red Blood Cell Count (RBC)', N'10^6/µL', 'Male', 0, 100, 'Years', 4.5, 5.5, NULL, NULL, NULL, N'Standard Hematology', N'Adult male: 4.5 - 5.5 million/cu.mm.', 0, 0, 0),
 (N'Red Cell Distribution Width (RDW-CV)', N'%', 'All', 0.00, 100.00, 'Years', 11.6000, 14.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Reticulocyte Count', N'%', 'All', 0.00, 100.00, 'Years', 0.5000, 2.5000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Rheumatoid Factor (RA, Quantitative)', N'IU/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 14.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Semen pH', N'-', 'All', 0.00, 100.00, 'Years', 7.2000, 8.0000, NULL, NULL, NULL, N'WHO Laboratory Manual 6th Ed. (2021)', N'Lower reference limit 7.2.', 1, 0, 0),
 (N'Semen Round Cells', N'10^6/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 5.0000, NULL, NULL, NULL, N'Laboratory practice', N'No WHO reference limit; commonly used cut-off - lab to confirm.', 1, 0, 0),
 (N'Semen Volume', N'mL', 'All', 0.00, 100.00, 'Years', 1.4000, NULL, NULL, NULL, NULL, N'WHO Laboratory Manual 6th Ed. (2021)', N'Lower reference limit.', 1, 0, 0),
 (N'Semen WBC (Pus Cells)', N'10^6/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 1.0000, NULL, NULL, NULL, N'WHO Laboratory Manual 6th Ed. (2021)', N'Peroxidase-positive leukocytes < 1 x 10^6/mL.', 1, 0, 0),
 (N'Serum Albumin', N'g/dL', 'All', 0.00, 100.00, 'Years', 3.5000, 5.0000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 3.5 - 5.0 g/dL', 1, 0, 0),
 (N'Serum Amylase', N'U/L', 'All', 0.00, 100.00, 'Years', 28.0000, 100.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Serum Bicarbonate', N'mEq/L', 'All', 0.00, 100.00, 'Years', 22.0000, 29.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Serum Bilirubin Direct', N'mg/dL', 'All', 0.00, 100.00, 'Years', 0.0000, 0.3000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 0.0 - 0.3 mg/dL', 1, 0, 0),
 (N'Serum Bilirubin Indirect', N'mg/dL', 'All', 0.00, 100.00, 'Years', 0.2000, 0.8000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 0.2 - 0.8 mg/dL', 1, 0, 0),
 (N'Serum Bilirubin Total', N'mg/dL', 'All', 0.00, 100.00, 'Years', 0.2000, 1.2000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 0.2 - 1.2 mg/dL', 1, 0, 0),
 (N'Serum Calcium', N'mg/dL', 'All', 0.00, 100.00, 'Years', 8.5000, 10.5000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 8.5 - 10.5 mg/dL', 1, 0, 0),
 (N'Serum Carbamazepine', N'µg/mL', 'All', 0.00, 100.00, 'Years', 4.0000, 12.0000, NULL, NULL, NULL, N'Standard adult reference', N'Therapeutic range.', 1, 0, 0),
 (N'Serum Ceruloplasmin', N'mg/dL', 'All', 0.00, 100.00, 'Years', 20.0000, 60.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Serum Chloride (Cl-)', N'mEq/L', 'All', 0.00, 100.00, 'Years', 96.0000, 106.0000, NULL, NULL, NULL, N'ISE Method', N'Normal: 96 - 106 mEq/L', 1, 0, 0),
 (N'Serum Creatinine', N'mg/dL', 'Female', 0, 100, 'Years', 0.6, 1.1, 'Critical Value', NULL, 7.4, N'Standard Biochemistry', N'Adult female. Critical: above 7.4 mg/dL.', 0, 0, 0),
 (N'Serum Creatinine', N'mg/dL', 'Male', 0, 100, 'Years', 0.7, 1.3, 'Critical Value', NULL, 7.4, N'Standard Biochemistry', N'Adult male. Critical: above 7.4 mg/dL.', 0, 0, 0),
 (N'Serum Ferritin', N'ng/mL', 'Female', 0.00, 100.00, 'Years', 13.0000, 150.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Serum Ferritin', N'ng/mL', 'Male', 0.00, 100.00, 'Years', 30.0000, 400.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Serum Globulin', N'g/dL', 'All', 0.00, 100.00, 'Years', 2.0000, 3.5000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 2.0 - 3.5 g/dL', 1, 0, 0),
 (N'Serum Iron', N'µg/dL', 'Female', 0.00, 100.00, 'Years', 50.0000, 170.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Serum Iron', N'µg/dL', 'Male', 0.00, 100.00, 'Years', 65.0000, 175.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Serum Lipase', N'U/L', 'All', 0.00, 100.00, 'Years', 13.0000, 60.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Serum Lithium', N'mEq/L', 'All', 0.00, 100.00, 'Years', 0.6000, 1.2000, NULL, NULL, NULL, N'Standard adult reference', N'Therapeutic range; above 1.5 mEq/L toxic.', 1, 0, 0),
 (N'Serum Magnesium', N'mg/dL', 'All', 0.00, 100.00, 'Years', 1.7000, 2.4000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Serum Osmolality', N'mOsm/kg', 'All', 0.00, 100.00, 'Years', 275.0000, 295.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Serum Phenytoin', N'µg/mL', 'All', 0.00, 100.00, 'Years', 10.0000, 20.0000, NULL, NULL, NULL, N'Standard adult reference', N'Therapeutic range.', 1, 0, 0),
 (N'Serum Phosphorus', N'mg/dL', 'All', 0.00, 100.00, 'Years', 2.5000, 4.5000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 2.5 - 4.5 mg/dL', 1, 0, 0),
 (N'Serum Potassium (K+)', N'mEq/L', 'All', 0.00, 100.00, 'Years', 3.5000, 5.0000, NULL, NULL, NULL, N'ISE Method', N'Normal: 3.5 - 5.0 mEq/L', 1, 0, 0),
 (N'Serum Sodium (Na+)', N'mEq/L', 'All', 0.00, 100.00, 'Years', 135.0000, 145.0000, NULL, NULL, NULL, N'ISE Method', N'Normal: 135 - 145 mEq/L', 1, 0, 0),
 (N'Serum Transferrin', N'mg/dL', 'All', 0.00, 100.00, 'Years', 200.0000, 360.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Serum Triglycerides', N'mg/dL', 'All', 0.00, 100.00, 'Years', 0.0000, 150.0000, NULL, NULL, NULL, N'NCEP Guidelines', N'Normal: <150 mg/dL, Borderline: 150-199, High: 200-499, Critical: >=500', 1, 0, 0),
 (N'Serum Uric Acid', N'mg/dL', 'Female', 0, 100, 'Years', 2.6, 6.0, NULL, NULL, NULL, N'Standard Biochemistry', N'Adult female.', 0, 0, 0),
 (N'Serum Uric Acid', N'mg/dL', 'Male', 0, 100, 'Years', 3.5, 7.2, NULL, NULL, NULL, N'Standard Biochemistry', N'Adult male.', 0, 0, 0),
 (N'Serum Valproic Acid', N'µg/mL', 'All', 0.00, 100.00, 'Years', 50.0000, 100.0000, NULL, NULL, NULL, N'Standard adult reference', N'Therapeutic range.', 1, 0, 0),
 (N'Serum Zinc', N'µg/dL', 'All', 0.00, 100.00, 'Years', 60.0000, 120.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Sex Hormone Binding Globulin (SHBG)', N'nmol/L', 'Female', 0.00, 100.00, 'Years', 18.0000, 144.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Sex Hormone Binding Globulin (SHBG)', N'nmol/L', 'Male', 0.00, 100.00, 'Years', 18.0000, 54.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'SGOT / AST', N'U/L', 'All', 0.00, 100.00, 'Years', 5.0000, 40.0000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 5 - 40 U/L', 1, 0, 0),
 (N'SGPT / ALT', N'U/L', 'All', 0.00, 100.00, 'Years', 7.0000, 56.0000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 7 - 56 U/L', 1, 0, 0),
 (N'Sperm Concentration', N'10^6/mL', 'All', 0.00, 100.00, 'Years', 16.0000, NULL, NULL, NULL, NULL, N'WHO Laboratory Manual 6th Ed. (2021)', N'Lower reference limit.', 1, 0, 0),
 (N'Sperm Vitality', N'%', 'All', 0.00, 100.00, 'Years', 54.0000, NULL, NULL, NULL, NULL, N'WHO Laboratory Manual 6th Ed. (2021)', N'Lower reference limit.', 1, 0, 0),
 (N'Stool Pus Cells', N'/HPF', 'All', 0.00, 100.00, 'Years', 0.0000, 2.0000, NULL, NULL, NULL, N'Standard Clinical Pathology', N'Normally absent or occasional.', 1, 0, 0),
 (N'Stool RBC', N'/HPF', 'All', 0.00, 100.00, 'Years', 0.0000, 2.0000, NULL, NULL, NULL, N'Standard Clinical Pathology', N'Normally absent.', 1, 0, 0),
 (N'Testosterone (Free)', N'pg/mL', 'Female', 0.00, 100.00, 'Years', 0.3000, 1.9000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Testosterone (Free)', N'pg/mL', 'Male', 0.00, 100.00, 'Years', 46.0000, 224.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Testosterone (Total)', N'ng/dL', 'Female', 0.00, 100.00, 'Years', 8.0000, 48.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Testosterone (Total)', N'ng/dL', 'Male', 0.00, 100.00, 'Years', 249.0000, 836.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Thrombin Time (TT)', N'sec', 'All', 0.00, 100.00, 'Years', 14.0000, 19.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Thyroglobulin', N'ng/mL', 'All', 0.00, 100.00, 'Years', 3.5000, 77.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Thyroid Stimulating Hormone (TSH, Ultrasensitive)', N'µIU/mL', 'All', 0.00, 100.00, 'Years', 0.2700, 4.2000, NULL, NULL, NULL, N'CLIA Method', N'Normal: 0.27 - 4.20 uIU/mL', 1, 0, 0),
 (N'Total Cholesterol', N'mg/dL', 'All', 0.00, 100.00, 'Years', 125.0000, 200.0000, NULL, NULL, NULL, N'NCEP Guidelines', N'Desirable: <200 mg/dL, Borderline high: 200-239 mg/dL, High: >=240 mg/dL', 1, 0, 0),
 (N'Total Cholesterol / HDL Ratio', N'Ratio', 'All', 0.00, 100.00, 'Years', 0.0000, 5.0000, NULL, NULL, NULL, N'American Heart Association', N'Average risk: 4.5-5.0, Moderate to high risk: >5.0', 1, 0, 0),
 (N'Total IgE', N'IU/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 100.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Total Iron Binding Capacity (TIBC)', N'µg/dL', 'All', 0.00, 100.00, 'Years', 250.0000, 450.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Total Leukocyte Count (TLC / WBC)', N'cells/cu.mm', 'All', 0.00, 100.00, 'Years', 4000.0000, 11000.0000, NULL, NULL, NULL, N'Standard Hematology', N'Normal: 4,000 - 11,000 /cumm', 1, 0, 0),
 (N'Total Protein', N'g/dL', 'All', 0.00, 100.00, 'Years', 6.0000, 8.3000, NULL, NULL, NULL, N'Standard Biochemistry', N'Normal: 6.0 - 8.3 g/dL', 1, 0, 0),
 (N'Total Sperm Count', N'10^6/ejaculate', 'All', 0.00, 100.00, 'Years', 39.0000, NULL, NULL, NULL, NULL, N'WHO Laboratory Manual 6th Ed. (2021)', N'Lower reference limit.', 1, 0, 0),
 (N'Total Thyroxine (T4)', N'µg/dL', 'All', 0.00, 100.00, 'Years', 5.1000, 14.1000, NULL, NULL, NULL, N'Standard Endocrinology', N'Normal: 5.1 - 14.1 ug/dL', 1, 0, 0),
 (N'Total Triiodothyronine (T3)', N'ng/mL', 'All', 0.00, 100.00, 'Years', 0.8000, 2.0000, NULL, NULL, NULL, N'Standard Endocrinology', N'Normal: 0.8 - 2.0 ng/mL', 1, 0, 0),
 (N'Transferrin Saturation', N'%', 'All', 0.00, 100.00, 'Years', 20.0000, 50.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Troponin I (Quantitative)', N'ng/mL', 'All', 0.00, 100.00, 'Years', 0.0000, 0.0400, NULL, NULL, NULL, N'Standard adult reference', N'Above 0.04 ng/mL suggests myocardial injury; correlate clinically.', 1, 0, 0),
 (N'Troponin T (High Sensitive)', N'ng/L', 'All', 0.00, 100.00, 'Years', 0.0000, 14.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'TSH Receptor Antibody (TRAb)', N'IU/L', 'All', 0.00, 100.00, 'Years', 0.0000, 1.7500, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Urine Albumin Creatinine Ratio (ACR)', N'mg/g', 'All', 0.00, 100.00, 'Years', 0.0000, 30.0000, NULL, NULL, NULL, N'Standard adult reference', N'30 - 300 mg/g: moderately increased; above 300: severely increased.', 1, 0, 0),
 (N'Urine Creatinine (Spot)', N'mg/dL', 'Female', 0.00, 100.00, 'Years', 28.0000, 217.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Urine Creatinine (Spot)', N'mg/dL', 'Male', 0.00, 100.00, 'Years', 39.0000, 259.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 0, 0, 0),
 (N'Urine Epithelial Cells', N'/HPF', 'All', 0.00, 100.00, 'Years', 0.0000, 5.0000, NULL, NULL, NULL, N'Standard Urinalysis', NULL, 1, 0, 0),
 (N'Urine Microalbumin', N'mg/L', 'All', 0.00, 100.00, 'Years', 0.0000, 30.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Urine pH', N'-', 'All', 0.00, 100.00, 'Years', 4.5000, 8.0000, NULL, NULL, NULL, N'Standard Urinalysis', NULL, 1, 0, 0),
 (N'Urine Potassium (Spot)', N'mEq/L', 'All', 0.00, 100.00, 'Years', 25.0000, 125.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Urine Protein Creatinine Ratio (PCR)', N'mg/g', 'All', 0.00, 100.00, 'Years', 0.0000, 150.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Urine Pus Cells', N'/HPF', 'All', 0.00, 100.00, 'Years', 0.0000, 5.0000, NULL, NULL, NULL, N'Standard Urinalysis', NULL, 1, 0, 0),
 (N'Urine RBC', N'/HPF', 'All', 0.00, 100.00, 'Years', 0.0000, 2.0000, NULL, NULL, NULL, N'Standard Urinalysis', NULL, 1, 0, 0),
 (N'Urine Sodium (Spot)', N'mEq/L', 'All', 0.00, 100.00, 'Years', 40.0000, 220.0000, NULL, NULL, NULL, N'Standard adult reference', NULL, 1, 0, 0),
 (N'Urine Specific Gravity', N'-', 'All', 0.00, 100.00, 'Years', 1.0050, 1.0300, NULL, NULL, NULL, N'Standard Urinalysis', NULL, 1, 0, 0),
 (N'Vitamin B12 (Cyanocobalamin)', N'pg/mL', 'All', 0, 100, 'Years', 211, 911, NULL, NULL, NULL, N'Standard adult reference', N'Below 200 pg/mL: deficient; 200 - 300: borderline.', 1, 0, 0),
 (N'Vitamin D3 (25-Hydroxy)', N'ng/mL', 'All', 0, 100, 'Years', 30, 100, NULL, NULL, NULL, N'Endocrine Society guideline', N'Deficient: below 20; insufficient: 20 - 29; sufficient: 30 - 100; toxic: above 150 ng/mL.', 1, 0, 0),
 (N'VLDL Cholesterol', N'mg/dL', 'All', 0.00, 100.00, 'Years', 2.0000, 30.0000, NULL, NULL, NULL, N'Standard Clinical Pathology', N'Normal VLDL level is between 2 and 30 mg/dL', 1, 0, 0);

-- known-wrong range sets (replaced only when a test's active ranges are exactly these rows)
DECLARE @Old TABLE (Name NVARCHAR(200), Gender VARCHAR(10), AF DECIMAL(6,2), AT DECIMAL(6,2), Lo DECIMAL(18,4), Hi DECIMAL(18,4), LoT DECIMAL(18,4), HiT DECIMAL(18,4));
INSERT @Old VALUES
 (N'Hemoglobin (Hb)', 'Female', 0, 11, 9, 12, NULL, NULL),
 (N'Hemoglobin (Hb)', 'Female', 12, 26, 8, 13, NULL, NULL),
 (N'Hemoglobin (Hb)', 'Female', 27, 99, 13, 15, NULL, NULL),
 (N'Hemoglobin (Hb)', 'Male', 0, 11, 10, 13, NULL, NULL),
 (N'Hemoglobin (Hb)', 'Male', 12, 25, 11, 14, NULL, NULL),
 (N'Hemoglobin (Hb)', 'Male', 26, 99, 13, 15, NULL, NULL),
 (N'Serum Creatinine', 'All', 0, 100, 0.7, 1.3, 0.5, 1.5),
 (N'Red Blood Cell Count (RBC)', 'All', 0, 100, 4.5, 5.5, NULL, NULL),
 (N'Packed Cell Volume (PCV / Hematocrit)', 'All', 0, 100, 36, 48, NULL, NULL),
 (N'Serum Uric Acid', 'All', 0, 100, 3.5, 7.2, NULL, NULL),
 (N'Erythrocyte Sedimentation Rate (ESR)', 'All', 0, 100, 0, 20, NULL, NULL);

-- wrong test units on tests that never had a range: from -> standard unit
DECLARE @UnitFix TABLE (Name NVARCHAR(200), FromSym NVARCHAR(30));
INSERT @UnitFix VALUES (N'Vitamin D3 (25-Hydroxy)', N'mg/dL'), (N'Vitamin B12 (Cyanocobalamin)', N'mg/dL'),
 (N'High Sensitivity C-Reactive Protein (hs-CRP)', N'mg/dL'), (N'ESR', N'mg/dL');

DECLARE @Log TABLE (Seq INT IDENTITY, CompanyId INT, Step VARCHAR(40), Test_ID INT, Test_Name NVARCHAR(200), Detail NVARCHAR(400));
DECLARE @W NVARCHAR(20) = CASE WHEN @PreviewOnly = 1 THEN N'Would ' ELSE N'' END;

BEGIN TRAN;

-- missing units (the unit master is global): created once
INSERT dbo.LabUnitMaster (CompanyId, Unit_Name, Unit_Code, Unit_Symbol, Conversion_Factor, Display_Order, Status, CreatedDate, IsDeleted)
OUTPUT NULL, '0 Unit', NULL, inserted.Unit_Symbol, @W + N'create unit ' + inserted.Unit_Name INTO @Log (CompanyId, Step, Test_ID, Test_Name, Detail)
SELECT ISNULL(@OnlyCompanyId, 1), CASE s.Sym WHEN N'pg' THEN N'Picograms' ELSE s.Sym END,
       'UNT' + RIGHT('0000' + CAST(ISNULL((SELECT MAX(TRY_CAST(SUBSTRING(Unit_Code, 4, 10) AS INT)) FROM dbo.LabUnitMaster WHERE Unit_Code LIKE 'UNT%'), 0) + ROW_NUMBER() OVER (ORDER BY s.Sym) AS VARCHAR(10)), 4),
       s.Sym, 1, ISNULL((SELECT MAX(Display_Order) FROM dbo.LabUnitMaster), 0) + ROW_NUMBER() OVER (ORDER BY s.Sym), 1, GETDATE(), 0
FROM (SELECT DISTINCT Sym FROM @R) s
WHERE NOT EXISTS (SELECT 1 FROM dbo.LabUnitMaster u WHERE u.IsDeleted = 0 AND u.Unit_Symbol = s.Sym);

DECLARE @co INT;
DECLARE cc CURSOR LOCAL FAST_FORWARD FOR
    SELECT CompanyId FROM dbo.CompanyMaster WHERE IsActive = 1 AND (@OnlyCompanyId IS NULL OR CompanyId = @OnlyCompanyId) ORDER BY CompanyId;
OPEN cc; FETCH NEXT FROM cc INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    -- the company's numeric tests (not profiles)
    DECLARE @T TABLE (Test_ID INT PRIMARY KEY, Name NVARCHAR(200), Unit_ID INT, Sym NVARCHAR(30));
    DELETE @T;
    INSERT @T SELECT i.Test_ID, LTRIM(RTRIM(i.Test_Name)), i.Unit_ID, u.Unit_Symbol
    FROM dbo.LabInvestigationMaster i LEFT JOIN dbo.LabUnitMaster u ON u.Unit_ID = i.Unit_ID
    WHERE i.CompanyId = @co AND i.IsDeleted = 0 AND i.Reporting_Type = 'Numeric' AND ISNULL(i.Is_Profile_Test, 0) = 0;

    -- unit by symbol: the company's own first, then company 1's
    DECLARE @U TABLE (Sym NVARCHAR(30) PRIMARY KEY, Unit_ID INT);
    DELETE @U;
    INSERT @U SELECT s.Sym, x.Unit_ID FROM (SELECT DISTINCT Sym FROM @R) s
    CROSS APPLY (SELECT TOP 1 Unit_ID FROM dbo.LabUnitMaster u WHERE u.IsDeleted = 0 AND u.Unit_Symbol = s.Sym
                 ORDER BY CASE WHEN u.CompanyId = @co THEN 0 WHEN u.CompanyId = 1 THEN 1 ELSE 2 END, u.Unit_ID) x;

    -- ── 1. corrections ────────────────────────────────────────────────────────────────────────────────────
    -- Platelet Count: counts per cu.mm stored under 10^3/uL; critical limits that flag normal counts
    INSERT @Log SELECT @co, '1 Correct', t.Test_ID, t.Name, @W + N'set range unit 10^3/µL -> cells/cu.mm (' + CONVERT(NVARCHAR(30), CAST(r.Low_Value AS DECIMAL(18,0))) + N' - ' + CONVERT(NVARCHAR(30), CAST(r.High_Value AS DECIMAL(18,0))) + N')'
    FROM @T t JOIN dbo.LabReferenceRangeMaster r ON r.Test_ID = t.Test_ID AND r.IsDeleted = 0 JOIN dbo.LabUnitMaster u ON u.Unit_ID = r.Unit_ID
    WHERE t.Name = N'Platelet Count' AND u.Unit_Symbol = N'10^3/µL' AND r.Low_Value >= 1000;
    UPDATE r SET Unit_ID = (SELECT Unit_ID FROM @U WHERE Sym = N'cells/cu.mm'), ModifiedDate = GETDATE()
    FROM @T t JOIN dbo.LabReferenceRangeMaster r ON r.Test_ID = t.Test_ID AND r.IsDeleted = 0 JOIN dbo.LabUnitMaster u ON u.Unit_ID = r.Unit_ID
    WHERE t.Name = N'Platelet Count' AND u.Unit_Symbol = N'10^3/µL' AND r.Low_Value >= 1000;

    INSERT @Log SELECT @co, '1 Correct', t.Test_ID, t.Name, @W + N'set critical limits ' + CONVERT(NVARCHAR(30), CAST(r.Low_Threshold AS DECIMAL(18,0))) + N' / ' + CONVERT(NVARCHAR(30), CAST(r.High_Threshold AS DECIMAL(18,0))) + N' -> 20000 / 1000000'
    FROM @T t JOIN dbo.LabReferenceRangeMaster r ON r.Test_ID = t.Test_ID AND r.IsDeleted = 0
    WHERE t.Name = N'Platelet Count' AND r.Low_Value >= 1000 AND r.Low_Threshold = 32000 AND r.High_Threshold IN (200000, 800000);
    UPDATE r SET Low_Threshold = 20000, High_Threshold = 1000000,
           Special_Remarks = N'Normal: 1.5 - 4.5 lakhs/cu.mm. Critical: below 20,000 or above 10,00,000 /cu.mm.', ModifiedDate = GETDATE()
    FROM @T t JOIN dbo.LabReferenceRangeMaster r ON r.Test_ID = t.Test_ID AND r.IsDeleted = 0
    WHERE t.Name = N'Platelet Count' AND r.Low_Value >= 1000 AND r.Low_Threshold = 32000 AND r.High_Threshold IN (200000, 800000);

    -- MCH: pg/mL -> pg (range and test)
    INSERT @Log SELECT @co, '1 Correct', t.Test_ID, t.Name, @W + N'set unit pg/mL -> pg' FROM @T t WHERE t.Name = N'Mean Corpuscular Hemoglobin (MCH)' AND t.Sym = N'pg/mL';
    UPDATE r SET Unit_ID = (SELECT Unit_ID FROM @U WHERE Sym = N'pg'), ModifiedDate = GETDATE()
    FROM @T t JOIN dbo.LabReferenceRangeMaster r ON r.Test_ID = t.Test_ID AND r.IsDeleted = 0 JOIN dbo.LabUnitMaster u ON u.Unit_ID = r.Unit_ID
    WHERE t.Name = N'Mean Corpuscular Hemoglobin (MCH)' AND u.Unit_Symbol = N'pg/mL';
    UPDATE t SET Unit_ID = (SELECT Unit_ID FROM @U WHERE Sym = N'pg'), Sym = N'pg' FROM @T t WHERE t.Name = N'Mean Corpuscular Hemoglobin (MCH)' AND t.Sym = N'pg/mL';

    -- Platelet test unit, when all its ranges are per cu.mm
    INSERT @Log SELECT @co, '1 Correct', t.Test_ID, t.Name, @W + N'set test unit 10^3/µL -> cells/cu.mm' FROM @T t
    WHERE t.Name = N'Platelet Count' AND t.Sym = N'10^3/µL' AND NOT EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster r WHERE r.Test_ID = t.Test_ID AND r.IsDeleted = 0 AND r.Low_Value < 1000);
    UPDATE t SET Unit_ID = (SELECT Unit_ID FROM @U WHERE Sym = N'cells/cu.mm'), Sym = N'cells/cu.mm' FROM @T t
    WHERE t.Name = N'Platelet Count' AND t.Sym = N'10^3/µL' AND NOT EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster r WHERE r.Test_ID = t.Test_ID AND r.IsDeleted = 0 AND r.Low_Value < 1000);

    -- HbA1c: test unit mg/dL while its ranges are in %
    INSERT @Log SELECT @co, '1 Correct', t.Test_ID, t.Name, @W + N'set test unit mg/dL -> %' FROM @T t
    WHERE t.Name = N'HbA1c (Glycated Hemoglobin)' AND t.Sym = N'mg/dL'
      AND EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster r JOIN dbo.LabUnitMaster u ON u.Unit_ID = r.Unit_ID WHERE r.Test_ID = t.Test_ID AND r.IsDeleted = 0 AND u.Unit_Symbol = N'%')
      AND NOT EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster r JOIN dbo.LabUnitMaster u ON u.Unit_ID = r.Unit_ID WHERE r.Test_ID = t.Test_ID AND r.IsDeleted = 0 AND u.Unit_Symbol <> N'%');
    UPDATE t SET Unit_ID = (SELECT Unit_ID FROM @U WHERE Sym = N'%'), Sym = N'%' FROM @T t
    WHERE t.Name = N'HbA1c (Glycated Hemoglobin)' AND t.Sym = N'mg/dL'
      AND EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster r JOIN dbo.LabUnitMaster u ON u.Unit_ID = r.Unit_ID WHERE r.Test_ID = t.Test_ID AND r.IsDeleted = 0 AND u.Unit_Symbol = N'%')
      AND NOT EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster r JOIN dbo.LabUnitMaster u ON u.Unit_ID = r.Unit_ID WHERE r.Test_ID = t.Test_ID AND r.IsDeleted = 0 AND u.Unit_Symbol <> N'%');

    -- wrong units on tests that never had a range
    INSERT @Log SELECT @co, '1 Correct', t.Test_ID, t.Name, @W + N'set test unit ' + t.Sym + N' -> ' + s.Sym
    FROM @T t JOIN @UnitFix f ON f.Name = t.Name AND f.FromSym = t.Sym CROSS APPLY (SELECT TOP 1 Sym FROM @R r WHERE r.Name = t.Name) s
    WHERE NOT EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster r WHERE r.Test_ID = t.Test_ID AND r.IsDeleted = 0);
    UPDATE t SET Sym = s.Sym, Unit_ID = u.Unit_ID
    FROM @T t JOIN @UnitFix f ON f.Name = t.Name AND f.FromSym = t.Sym CROSS APPLY (SELECT TOP 1 Sym FROM @R r WHERE r.Name = t.Name) s JOIN @U u ON u.Sym = s.Sym
    WHERE NOT EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster r WHERE r.Test_ID = t.Test_ID AND r.IsDeleted = 0);

    -- Dengue NS1 Antigen & IgM/IgG: a numeric range on a qualitative test
    INSERT @Log SELECT @co, '1 Correct', t.Test_ID, t.Name, @W + N'remove range 11 - 22 mg/dL (qualitative test)'
    FROM @T t JOIN dbo.LabReferenceRangeMaster r ON r.Test_ID = t.Test_ID AND r.IsDeleted = 0
    WHERE t.Name = N'Dengue NS1 Antigen & IgM/IgG' AND r.Low_Value = 11 AND r.High_Value = 22;
    UPDATE r SET IsDeleted = 1, ModifiedDate = GETDATE()
    FROM @T t JOIN dbo.LabReferenceRangeMaster r ON r.Test_ID = t.Test_ID AND r.IsDeleted = 0
    WHERE t.Name = N'Dengue NS1 Antigen & IgM/IgG' AND r.Low_Value = 11 AND r.High_Value = 22;

    -- known-wrong range sets: replaced when the test's active ranges are exactly the old rows
    DECLARE @Repl TABLE (Test_ID INT PRIMARY KEY);
    DELETE @Repl;
    INSERT @Repl SELECT t.Test_ID FROM @T t
    WHERE EXISTS (SELECT 1 FROM @Old o WHERE o.Name = t.Name)
      AND (SELECT COUNT(*) FROM dbo.LabReferenceRangeMaster r WHERE r.Test_ID = t.Test_ID AND r.IsDeleted = 0) = (SELECT COUNT(*) FROM @Old o WHERE o.Name = t.Name)
      AND NOT EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster r WHERE r.Test_ID = t.Test_ID AND r.IsDeleted = 0
                      AND NOT EXISTS (SELECT 1 FROM @Old o WHERE o.Name = t.Name AND o.Gender = r.Gender AND o.AF = r.Age_From AND o.AT = r.Age_To
                                      AND o.Lo = r.Low_Value AND o.Hi = r.High_Value
                                      AND ISNULL(o.LoT, -1) = ISNULL(r.Low_Threshold, -1) AND ISNULL(o.HiT, -1) = ISNULL(r.High_Threshold, -1)));
    INSERT @Log SELECT @co, '1 Correct', t.Test_ID, t.Name, @W + N'replace ' + CAST((SELECT COUNT(*) FROM @Old o WHERE o.Name = t.Name) AS NVARCHAR(5)) + N' wrong range row(s) with the standard'
    FROM @Repl p JOIN @T t ON t.Test_ID = p.Test_ID;
    UPDATE r SET IsDeleted = 1, ModifiedDate = GETDATE() FROM dbo.LabReferenceRangeMaster r JOIN @Repl p ON p.Test_ID = r.Test_ID WHERE r.IsDeleted = 0;

    -- ── 2. fill the missing ranges ────────────────────────────────────────────────────────────────────────
    DECLARE @Fill TABLE (Test_ID INT PRIMARY KEY, Name NVARCHAR(200), Unit_ID INT, SetUnit BIT);
    DELETE @Fill;
    INSERT @Fill
    SELECT t.Test_ID, t.Name, u.Unit_ID, CASE WHEN t.Unit_ID IS NULL OR t.Unit_ID <> u.Unit_ID THEN 1 ELSE 0 END
    FROM @T t
    CROSS APPLY (SELECT TOP 1 Sym FROM @R r WHERE r.Name = t.Name) s
    JOIN @U u ON u.Sym = s.Sym
    WHERE (t.Sym IS NULL OR t.Sym = s.Sym)
      AND NOT EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster r WHERE r.Test_ID = t.Test_ID AND r.IsDeleted = 0);

    INSERT @Log SELECT @co, '2 Add range', f.Test_ID, f.Name,
           @W + N'add ' + CAST((SELECT COUNT(*) FROM @R r WHERE r.Name = f.Name) AS NVARCHAR(5)) + N' range row(s): '
           + (SELECT STRING_AGG(CAST(r.Gender + ' ' + CONVERT(VARCHAR(30), CAST(r.Lo AS FLOAT)) + '-' + ISNULL(CONVERT(VARCHAR(30), CAST(r.Hi AS FLOAT)), '') AS NVARCHAR(MAX)), N', ') FROM @R r WHERE r.Name = f.Name)
           + N' ' + (SELECT TOP 1 Sym FROM @R r WHERE r.Name = f.Name)
           + CASE WHEN f.SetUnit = 1 THEN N' (test unit set)' ELSE N'' END
    FROM @Fill f;

    UPDATE i SET Unit_ID = f.Unit_ID, ModifiedDate = GETDATE()
    FROM dbo.LabInvestigationMaster i JOIN @Fill f ON f.Test_ID = i.Test_ID WHERE f.SetUnit = 1;

    INSERT dbo.LabReferenceRangeMaster (CompanyId, Test_ID, Unit_ID, Age_From, Age_To, Age_Unit, Gender, Pregnancy_Trimester, Low_Value, High_Value,
           Range_Source, Effective_From, Status, IsDeleted, CreatedDate, Special_Remarks, Is_Common_For_All, Notification_Required, Acknowledgement_Required,
           Tier, Low_Threshold, High_Threshold)
    SELECT @co, f.Test_ID, f.Unit_ID, r.AF, r.AT, r.AU, r.Gender, 'Not Applicable', r.Lo, r.Hi,
           r.Src, '2020-01-01', 1, 0, GETDATE(), r.Rem, r.Common, r.Notif, r.Ack, r.Tier, r.LoT, r.HiT
    FROM @Fill f JOIN @R r ON r.Name = f.Name;

    -- test units changed in step 1 (MCH, Platelet, HbA1c, unit fixes) are saved too
    UPDATE i SET Unit_ID = t.Unit_ID, ModifiedDate = GETDATE()
    FROM dbo.LabInvestigationMaster i JOIN @T t ON t.Test_ID = i.Test_ID
    WHERE t.Unit_ID IS NOT NULL AND ISNULL(i.Unit_ID, -1) <> t.Unit_ID AND NOT EXISTS (SELECT 1 FROM @Fill f WHERE f.Test_ID = t.Test_ID AND f.SetUnit = 1);

    -- ── 3. still without a range ──────────────────────────────────────────────────────────────────────────
    INSERT @Log SELECT @co, '3 No range', t.Test_ID, t.Name,
           CASE WHEN t.Name = N'Dengue NS1 Antigen & IgM/IgG'
                THEN N'qualitative test set up as Numeric: run 2618 to make it a profile of Dengue NS1 Antigen / IgM / IgG'
                WHEN EXISTS (SELECT 1 FROM @R r WHERE r.Name = t.Name)
                THEN N'not filled: test unit ' + ISNULL(t.Sym, N'(none)') + N' differs from the standard ' + (SELECT TOP 1 Sym FROM @R r WHERE r.Name = t.Name) + N' - set the range by hand'
                ELSE N'no standard range for this test name - set the range by hand' END
    FROM @T t
    WHERE NOT EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster r WHERE r.Test_ID = t.Test_ID AND r.IsDeleted = 0);

    FETCH NEXT FROM cc INTO @co;
END
CLOSE cc; DEALLOCATE cc;

IF @PreviewOnly = 1 ROLLBACK TRAN; ELSE COMMIT TRAN;

SELECT CompanyId, Step, Test_ID, Test_Name, Detail FROM @Log ORDER BY CompanyId, Step, Test_Name, Seq;
SELECT ISNULL(CAST(CompanyId AS VARCHAR(10)), '-') AS CompanyId, Step, COUNT(*) AS Tests FROM @Log GROUP BY CompanyId, Step ORDER BY 1, 2;
PRINT CASE WHEN @PreviewOnly = 1 THEN 'Script 2617 preview: nothing was changed.' ELSE 'Script 2617 applied: standard reference ranges.' END;
GO
