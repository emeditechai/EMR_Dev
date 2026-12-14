-- ============================================================================
-- DataCleanup / 14_production_release_clear.sql      clean-up for a production release, users and branches KEPT
-- ----------------------------------------------------------------------------
--   (2026-12-14, as run on Nova_EMR.) Clears, in ONE transaction (all or nothing), for one company:
--     TRANSACTIONS  OPD, IPD, LAB B2C and B2B (bills, invoices, payments, cancellations, refunds), pharmacy (sales,
--                   purchases, stock), membership, marketing, accounts (day closing, petty cash, vouchers), quality,
--                   every ledger voucher, activity / message logs; number series restart at 1
--     PATIENTS      Patient Master
--     DOCTORS       Doctor Master with schedules (roster) and exceptions, fees, rooms, departments, branches,
--                   commission, Doctor IP, visit process, IPD visit fees
--     FRANCHISES    Franchise Master with rate lists, wallet / top-ups, credit limit, barcode series / pool,
--                   approval requests
--     CORPORATES    Corporate (Company) Master with corporate rate lists, hospital rates, approval requests
--     RATE LISTS    every LAB rate list (B2C, Franchise, Corporate, IPD) and, with @ClearIpdTariffs = 1, the IPD /
--                   hospital tariffs (bed / room, ICU, OT, procedure, anaesthesia, insurance, hospital services)
--   Kept: company, branches, users, roles, permissions, menus, settings, test / profile / service / department /
--   pharmacy item / IPD (wards, rooms, beds, packages, tariff categories) masters, ledger masters, licence data.
--   To also remove users and branches use 11_production_reset.sql instead.
--
--   HOW TO RUN (SSMS or sqlcmd -I, on the database to clear)
--     1. Run 00_install_cleanup_procedures.sql, then 10_install_production_reset.sql (it adds the corporates step).
--     2. Set @CompanyId. Run this script as it is: DRY RUN. Everything is done and rolled back; the grids show
--        per area / per table how many rows WOULD go.
--     3. Stop the web and API sites. Take a FULL (copy-only) database backup.
--     4. Set @Execute = 1 and @Confirm = 'CLEAR <database name>' (e.g. 'CLEAR EMR_Live'). Run again.
--     5. Remove the files listed in the last grid (uploads), if any.
--     6. Run 99_remove_cleanup_procedures.sql. Start the sites.
-- ============================================================================
SET NOCOUNT ON;

DECLARE @CompanyId       INT = NULL;   -- Company Master > CompanyId (all its branches)
DECLARE @ClearIpdTariffs BIT = 1;      -- 1 = also the IPD / hospital tariffs

DECLARE @Execute BIT           = 0;    -- 0 = DRY RUN (nothing changed)   1 = delete for real
DECLARE @Confirm NVARCHAR(200) = N'';  -- with @Execute = 1: 'CLEAR ' + database name

IF @CompanyId IS NULL THROW 51400, 'Set @CompanyId (Company Master > CompanyId). Nothing was changed.', 1;
IF OBJECT_ID('cleanup.usp_ClearIpdTariffs', 'P') IS NULL OR OBJECT_ID('cleanup.usp_ClearCorporates', 'P') IS NULL
    THROW 51401, 'Run the current 00_install_cleanup_procedures.sql and 10_install_production_reset.sql first.', 1;

DECLARE @Areas NVARCHAR(400) = CONCAT(N'IPD,LAB,OPD,PHARMACY,MARKETING,MEMBERSHIP,ACCOUNTS,QUALITY,LEDGER,',
                                      N'RATELISTS,', CASE WHEN @ClearIpdTariffs = 1 THEN N'IPD_TARIFFS,' END,
                                      N'CORPORATES,FRANCHISES,PATIENTS,DOCTORS,LOGS,SEQUENCES');
EXEC cleanup.usp_Run @Areas = @Areas, @CompanyId = @CompanyId, @RateTypes = N'B2C,Franchise,Corporate,IPD',
                     @Execute = @Execute, @Confirm = @Confirm;
GO
