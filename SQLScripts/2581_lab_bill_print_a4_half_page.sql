-- ============================================================================================================
-- Migration: 2581_lab_bill_print_a4_half_page.sql   (after 2292)
-- Hospital Settings > LAB > LAB Bill Print Page Size: new option "A4 Half Page" (value 'A4H').
--   A4H: the B2C and B2B LAB bill prints on A4 portrait paper but only on the top half of each sheet; a long bill
--   continues on the next sheet, with the header, bill title and patient information repeated at the top of every page.
--   Existing values 'A4' (full A4) and 'A5L' (A5 landscape) are unchanged. Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_HospitalSettings_LabBillPrintPageSize')
    ALTER TABLE dbo.HospitalSettings DROP CONSTRAINT CK_HospitalSettings_LabBillPrintPageSize;
GO
ALTER TABLE dbo.HospitalSettings ADD CONSTRAINT CK_HospitalSettings_LabBillPrintPageSize
    CHECK (LabBillPrintPageSize IN ('A4', 'A5L', 'A4H'));
GO
PRINT 'Script 2581 applied: LAB Bill Print Page Size accepts A4H (A4 Half Page).';
GO
