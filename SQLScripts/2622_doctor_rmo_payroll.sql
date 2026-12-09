-- ====================================================================================================
-- Script: 2622_doctor_rmo_payroll.sql
-- Master > Doctor Master: two new switches on Create / Edit / View.
--   IsRMO          - the doctor is a Resident Medical Officer. Offered only while the doctor has at least one IPD-type
--                    department (DepartmentMaster.DeptType = 'IPD'); without one it is saved as No.
--   IsUnderPayroll - the doctor is on the hospital's payroll (salaried), as against a visiting / fee-based doctor.
-- Both default to No (0), so every existing doctor and every other insert path keeps working unchanged.
-- Safe to re-run.
-- ====================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.DoctorMaster', 'IsRMO') IS NULL
    ALTER TABLE dbo.DoctorMaster ADD IsRMO BIT NOT NULL
        CONSTRAINT DF_DoctorMaster_IsRMO DEFAULT (0);
GO

IF COL_LENGTH('dbo.DoctorMaster', 'IsUnderPayroll') IS NULL
    ALTER TABLE dbo.DoctorMaster ADD IsUnderPayroll BIT NOT NULL
        CONSTRAINT DF_DoctorMaster_IsUnderPayroll DEFAULT (0);
GO

PRINT '2622: DoctorMaster.IsRMO / IsUnderPayroll added (default No).';
GO
