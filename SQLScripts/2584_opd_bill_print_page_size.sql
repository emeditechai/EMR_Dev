-- ============================================================================================================
-- Migration: 2584_opd_bill_print_page_size.sql
-- Hospital Settings > OPD Configuration > "OPD Bill Print Page Size" (per branch), as the LAB bill's (2292 / 2581):
--   'A4'  (default) the OPD bill on a full A4 page, as before
--   'A5L' A5 landscape (half an A4 sheet), the bill at true size, compact
--   'A4H' A4 portrait, the bill on the top half of each sheet; a long bill goes on to the next sheet with the header,
--         bill title and patient details repeated
--   Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
IF COL_LENGTH('dbo.HospitalSettings', 'OpdBillPrintPageSize') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD OpdBillPrintPageSize VARCHAR(5) NOT NULL
        CONSTRAINT DF_HospitalSettings_OpdBillPrintPageSize DEFAULT ('A4');
GO
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_HospitalSettings_OpdBillPrintPageSize')
    ALTER TABLE dbo.HospitalSettings ADD CONSTRAINT CK_HospitalSettings_OpdBillPrintPageSize
        CHECK (OpdBillPrintPageSize IN ('A4', 'A5L', 'A4H'));
GO
PRINT 'Script 2584 applied: HospitalSettings.OpdBillPrintPageSize (OPD bill print page size, default A4).';
GO
