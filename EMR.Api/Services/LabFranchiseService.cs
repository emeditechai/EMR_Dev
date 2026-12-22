using System.Data;
using Dapper;
using EMR.Api.Data;
using EMR.Api.Models;

namespace EMR.Api.Services;

public class LabFranchiseService(IDbConnectionFactory connectionFactory) : ILabFranchiseService
{
    public async Task<IEnumerable<LabFranchiseModel>> GetListAsync(bool? status = null, bool? isActive = null, string? search = null, int? companyId = null, int? franchiseType = null, int? parentBranchId = null)
    {
        using var connection = connectionFactory.CreateConnection();
        var parameters = new DynamicParameters();
        parameters.Add("@Status", status);
        parameters.Add("@IsActive", isActive);
        parameters.Add("@Search", search);
        parameters.Add("@CompanyId", companyId);
        parameters.Add("@FranchiseType", franchiseType);
        parameters.Add("@ParentBranchId", parentBranchId);

        return await connection.QueryAsync<LabFranchiseModel>(
            "dbo.usp_Api_LabFranchiseMaster_GetList",
            parameters,
            commandType: CommandType.StoredProcedure
        );
    }

    public async Task<LabFranchiseModel?> GetByIdAsync(int id)
    {
        using var connection = connectionFactory.CreateConnection();
        var parameters = new DynamicParameters();
        parameters.Add("@Franchise_ID", id);

        return await connection.QueryFirstOrDefaultAsync<LabFranchiseModel>(
            "dbo.usp_Api_LabFranchiseMaster_GetById",
            parameters,
            commandType: CommandType.StoredProcedure
        );
    }

    public async Task<int> CreateAsync(LabFranchiseCreateRequestModel request)
    {
        if (request.Save_Bank_Details) ValidateBank(request.Bank_IFSC, request.Bank_Account_No);   // before anything is saved
        using var connection = connectionFactory.CreateConnection();
        var parameters = new DynamicParameters();
        parameters.Add("@CompanyId", request.CompanyId);
        parameters.Add("@Franchise_Name", request.Franchise_Name);
        parameters.Add("@Mobile_No", request.Mobile_No);
        parameters.Add("@Email", request.Email);
        parameters.Add("@Franchise_Type", request.Franchise_Type);
        parameters.Add("@Parent_Branch_ID", request.Parent_Branch_ID);
        parameters.Add("@Onboarding_Date", request.Onboarding_Date);
        parameters.Add("@Go_Live_Date", request.Go_Live_Date);
        parameters.Add("@Agreement_Doc_Path", request.Agreement_Doc_Path);
        parameters.Add("@Agreement_Valid_From", request.Agreement_Valid_From);
        parameters.Add("@Agreement_Valid_To", request.Agreement_Valid_To);
        parameters.Add("@Status", request.Status);
        parameters.Add("@IsActive", request.IsActive);
        parameters.Add("@IsNotificationRequired", request.IsNotificationRequired);
        parameters.Add("@PreprintedBarcode", request.PreprintedBarcode);
        parameters.Add("@IsReportHeaderRequired", request.IsReportHeaderRequired);
        parameters.Add("@Credit_Facility_Type", request.Credit_Facility_Type);
        parameters.Add("@Credit_Limit", request.Credit_Limit);
        parameters.Add("@Credit_Days", request.Credit_Days);
        parameters.Add("@Grace_Days", request.Grace_Days);
        parameters.Add("@Security_Deposit_Amount", request.Security_Deposit_Amount);
        parameters.Add("@Security_Deposit_Received_On", request.Security_Deposit_Received_On);
        parameters.Add("@Interest_On_Overdue_Percent", request.Interest_On_Overdue_Percent);
        parameters.Add("@Temporary_Limit_Increase", request.Temporary_Limit_Increase);
        parameters.Add("@Temp_Limit_Valid_Till", request.Temp_Limit_Valid_Till);
        parameters.Add("@UserId", request.UserId);
        parameters.Add("@NewId", dbType: DbType.Int32, direction: ParameterDirection.Output);

        await connection.ExecuteAsync(
            "dbo.usp_Api_LabFranchiseMaster_Create",
            parameters,
            commandType: CommandType.StoredProcedure
        );

        var newId = parameters.Get<int>("@NewId");
        if (request.Save_Bank_Details)
            await SaveBankAsync(connection, newId, request.Bank_Name, request.Bank_Branch_Name, request.Bank_IFSC, request.Bank_Account_No, request.UserId);
        return newId;
    }

    // 2705: Indian formats - IFSC = 4 letters, 0, 6 letters/digits; account number = 9 to 18 digits. Both or neither.
    private static readonly System.Text.RegularExpressions.Regex IfscRx = new(@"^[A-Z]{4}0[A-Z0-9]{6}$");
    private static readonly System.Text.RegularExpressions.Regex AccountRx = new(@"^[0-9]{9,18}$");
    private static void ValidateBank(string? ifsc, string? accountNo)
    {
        ifsc = ifsc?.Replace(" ", "").Trim().ToUpperInvariant();
        accountNo = accountNo?.Replace(" ", "").Trim();
        if (!string.IsNullOrEmpty(ifsc) && !IfscRx.IsMatch(ifsc))
            throw new InvalidOperationException("Invalid IFSC code. It has 11 characters: 4 letters, then 0, then 6 letters or digits (e.g. SBIN0001234).");
        if (!string.IsNullOrEmpty(accountNo) && !AccountRx.IsMatch(accountNo))
            throw new InvalidOperationException("Invalid bank account number. It must be 9 to 18 digits, numbers only.");
        if (string.IsNullOrEmpty(ifsc) != string.IsNullOrEmpty(accountNo))
            throw new InvalidOperationException("Enter both the IFSC code and the account number for the bank details.");
    }

    // 2705: bank details are saved by their own procedure (it checks the IFSC and account number formats)
    private static Task SaveBankAsync(IDbConnection connection, int franchiseId, string? bankName, string? branchName, string? ifsc, string? accountNo, int? userId) =>
        connection.ExecuteAsync("dbo.usp_Api_LabFranchiseMaster_SaveBank",
            new { Franchise_ID = franchiseId, Bank_Name = bankName, Bank_Branch_Name = branchName, Bank_IFSC = ifsc, Bank_Account_No = accountNo, UserId = userId },
            commandType: CommandType.StoredProcedure);

    public async Task UpdateAsync(LabFranchiseUpdateRequestModel request)
    {
        if (request.Save_Bank_Details) ValidateBank(request.Bank_IFSC, request.Bank_Account_No);   // before anything is saved
        using var connection = connectionFactory.CreateConnection();
        var parameters = new DynamicParameters();
        parameters.Add("@Franchise_ID", request.Franchise_ID);
        parameters.Add("@Franchise_Name", request.Franchise_Name);
        parameters.Add("@Mobile_No", request.Mobile_No);
        parameters.Add("@Email", request.Email);
        parameters.Add("@Franchise_Type", request.Franchise_Type);
        parameters.Add("@Parent_Branch_ID", request.Parent_Branch_ID);
        parameters.Add("@Onboarding_Date", request.Onboarding_Date);
        parameters.Add("@Go_Live_Date", request.Go_Live_Date);
        parameters.Add("@Agreement_Doc_Path", request.Agreement_Doc_Path);
        parameters.Add("@Agreement_Valid_From", request.Agreement_Valid_From);
        parameters.Add("@Agreement_Valid_To", request.Agreement_Valid_To);
        parameters.Add("@Status", request.Status);
        parameters.Add("@IsActive", request.IsActive);
        parameters.Add("@IsNotificationRequired", request.IsNotificationRequired);
        parameters.Add("@PreprintedBarcode", request.PreprintedBarcode);
        parameters.Add("@IsReportHeaderRequired", request.IsReportHeaderRequired);
        parameters.Add("@Credit_Facility_Type", request.Credit_Facility_Type);
        parameters.Add("@Credit_Limit", request.Credit_Limit);
        parameters.Add("@Credit_Days", request.Credit_Days);
        parameters.Add("@Grace_Days", request.Grace_Days);
        parameters.Add("@Security_Deposit_Amount", request.Security_Deposit_Amount);
        parameters.Add("@Security_Deposit_Received_On", request.Security_Deposit_Received_On);
        parameters.Add("@Interest_On_Overdue_Percent", request.Interest_On_Overdue_Percent);
        parameters.Add("@Temporary_Limit_Increase", request.Temporary_Limit_Increase);
        parameters.Add("@Temp_Limit_Valid_Till", request.Temp_Limit_Valid_Till);
        parameters.Add("@UserId", request.UserId);

        await connection.ExecuteAsync(
            "dbo.usp_Api_LabFranchiseMaster_Update",
            parameters,
            commandType: CommandType.StoredProcedure
        );
        if (request.Save_Bank_Details)
            await SaveBankAsync(connection, request.Franchise_ID, request.Bank_Name, request.Bank_Branch_Name, request.Bank_IFSC, request.Bank_Account_No, request.UserId);
    }

    public async Task ToggleStatusAsync(LabFranchiseToggleStatusRequestModel request)
    {
        using var connection = connectionFactory.CreateConnection();
        var parameters = new DynamicParameters();
        parameters.Add("@Franchise_ID", request.Franchise_ID);
        parameters.Add("@IsActive", request.IsActive);
        parameters.Add("@UserId", request.UserId);

        await connection.ExecuteAsync(
            "dbo.usp_Api_LabFranchiseMaster_ToggleStatus",
            parameters,
            commandType: CommandType.StoredProcedure
        );
    }

    public async Task ToggleSuspensionAsync(LabFranchiseToggleSuspensionRequestModel request)
    {
        using var connection = connectionFactory.CreateConnection();
        var parameters = new DynamicParameters();
        parameters.Add("@Franchise_ID", request.Franchise_ID);
        parameters.Add("@Status", request.Status);
        parameters.Add("@Suspension_Reason", request.Suspension_Reason);
        parameters.Add("@UserId", request.UserId);

        await connection.ExecuteAsync(
            "dbo.usp_Api_LabFranchiseMaster_ToggleSuspension",
            parameters,
            commandType: CommandType.StoredProcedure
        );
    }

    public async Task UpdateCreditBypassAsync(LabFranchiseCreditBypassRequestModel request)
    {
        using var connection = connectionFactory.CreateConnection();
        var parameters = new DynamicParameters();
        parameters.Add("@Franchise_ID", request.Franchise_ID);
        parameters.Add("@Bypass_Credit_Limit", request.Bypass_Credit_Limit);
        parameters.Add("@Bypass_Effective_From", request.Bypass_Effective_From?.Date);
        parameters.Add("@Bypass_Effective_To", request.Bypass_Effective_To?.Date);
        parameters.Add("@UserId", request.UserId);

        await connection.ExecuteAsync(
            "dbo.usp_Api_LabFranchiseMaster_UpdateCreditBypass",
            parameters,
            commandType: CommandType.StoredProcedure
        );
    }

    public async Task DeleteAsync(int id, int? userId = null)
    {
        using var connection = connectionFactory.CreateConnection();
        var parameters = new DynamicParameters();
        parameters.Add("@Franchise_ID", id);
        parameters.Add("@UserId", userId);

        await connection.ExecuteAsync(
            "dbo.usp_Api_LabFranchiseMaster_Delete",
            parameters,
            commandType: CommandType.StoredProcedure
        );
    }
}
