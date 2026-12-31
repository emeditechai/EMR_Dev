namespace EMR.Web.ApiClients.Models;

public class AnalyzerConnectionDto
{
    public int Connection_Id { get; set; }
    public string Connection_Code { get; set; } = string.Empty;
    public int CompanyId { get; set; }
    public int BranchId { get; set; }
    public string? BranchName { get; set; }
    public string Connection_Name { get; set; } = string.Empty;
    public int Analyzer_ID { get; set; }
    public string Analyzer_Name { get; set; } = string.Empty;
    public string Protocol { get; set; } = string.Empty;
    public string Transport { get; set; } = string.Empty;
    public string? Host { get; set; }
    public int? Port { get; set; }
    public string? Serial_Port { get; set; }
    public int? Baud_Rate { get; set; }
    public byte? Data_Bits { get; set; }
    public string? Parity { get; set; }
    public byte? Stop_Bits { get; set; }
    public string Direction { get; set; } = "UNI";
    public string? Driver_Profile { get; set; }
    public string? Profile_Overrides_Json { get; set; }
    public string Log_Mode { get; set; } = "ERRORS";
    public bool Status { get; set; }
    public DateTime CreatedDate { get; set; }
    public int? CreatedBy { get; set; }
    public DateTime? ModifiedDate { get; set; }
    public int? ModifiedBy { get; set; }
    public int MappingCount { get; set; }
    public DateTime? LastMessageAt { get; set; }
}

public class AnalyzerConnectionSaveRequest
{
    public int Connection_Id { get; set; }
    public int CompanyId { get; set; } = 1;
    public int BranchId { get; set; }
    public string Connection_Name { get; set; } = string.Empty;
    public int Analyzer_ID { get; set; }
    public string Transport { get; set; } = "TCP_SERVER";
    public string? Host { get; set; }
    public int? Port { get; set; }
    public string? Serial_Port { get; set; }
    public int? Baud_Rate { get; set; }
    public byte? Data_Bits { get; set; }
    public string? Parity { get; set; }
    public byte? Stop_Bits { get; set; }
    public string Direction { get; set; } = "UNI";
    public string? Driver_Profile { get; set; }
    public string? Profile_Overrides_Json { get; set; }
    public string Log_Mode { get; set; } = "ERRORS";
    public bool Status { get; set; } = true;
    public int? UserId { get; set; }
}

public class AnalyzerOptionDto
{
    public int Analyzer_ID { get; set; }
    public string Analyzer_Name { get; set; } = string.Empty;
    public string Interface_Protocol { get; set; } = string.Empty;
}

public class AnalyzerConnectionCopyRequest
{
    public int TargetBranchId { get; set; }
    public string? NewName { get; set; }
    public bool CopyMappings { get; set; } = true;
    public int? UserId { get; set; }
}

public class AnalyzerConnectionCopyResult
{
    public int Id { get; set; }
    public int MappingsCopied { get; set; }
}

public class AnalyzerMappingDto
{
    public int Mapping_Id { get; set; }
    public string Mapping_Code { get; set; } = string.Empty;
    public int Connection_Id { get; set; }
    public string Analyzer_Test_Code { get; set; } = string.Empty;
    public int Investigation_Id { get; set; }
    public string Test_Code { get; set; } = string.Empty;
    public string Test_Name { get; set; } = string.Empty;
    public int? Unit_Id { get; set; }
    public string? Unit_Name { get; set; }
    public decimal Multiplication_Factor { get; set; } = 1;
    public byte? Decimal_Places { get; set; }
    public bool Send_In_Order { get; set; }
    /// <summary>"Print Analyser Name" (SQLScripts/2730): the numeric report names the analyser under the test.</summary>
    public bool Print_Analyzer_Name { get; set; }
    public bool Status { get; set; }
    public DateTime CreatedDate { get; set; }
    public DateTime? ModifiedDate { get; set; }
}

public class AnalyzerMappingSaveRequest
{
    public int Mapping_Id { get; set; }
    public int Connection_Id { get; set; }
    public string Analyzer_Test_Code { get; set; } = string.Empty;
    public int Investigation_Id { get; set; }
    public int? Unit_Id { get; set; }
    public decimal Multiplication_Factor { get; set; } = 1;
    public byte? Decimal_Places { get; set; }
    public bool Send_In_Order { get; set; } = true;
    /// <summary>Null keeps what is saved (a new mapping: yes).</summary>
    public bool? Print_Analyzer_Name { get; set; }
    public bool Status { get; set; } = true;
    public int? UserId { get; set; }
}

public class AnalyzerInvestigationOptionDto
{
    public int Investigation_Id { get; set; }
    public string Test_Code { get; set; } = string.Empty;
    public string Test_Name { get; set; } = string.Empty;
    public bool AlreadyMapped { get; set; }
}

public class AnalyzerMappingBulkRow
{
    public string? AnalyzerTestCode { get; set; }
    public string? TestCode { get; set; }
    public string? UnitName { get; set; }
    public decimal? Factor { get; set; }
    public int? Decimals { get; set; }
    public bool SendInOrder { get; set; } = true;
    /// <summary>Null (blank in the sheet) keeps what is saved (a new mapping: yes).</summary>
    public bool? PrintAnalyzerName { get; set; }
}

public class AnalyzerMappingBulkRequest
{
    public int ConnectionId { get; set; }
    public List<AnalyzerMappingBulkRow> Rows { get; set; } = new();
    public bool Overwrite { get; set; }
    public bool ValidateOnly { get; set; } = true;
    public int? UserId { get; set; }
}

public class AnalyzerMappingBulkResultRow
{
    public int RowNo { get; set; }
    public string? AnalyzerTestCode { get; set; }
    public string? TestCode { get; set; }
    public string? UnitName { get; set; }
    public decimal? Factor { get; set; }
    public byte? Decimals { get; set; }
    public bool SendInOrder { get; set; }
    public bool PrintAnalyzerName { get; set; }
    public string Outcome { get; set; } = string.Empty;   // INSERTED / UPDATED / SKIPPED / ERROR
    public string? Message { get; set; }
}

public class AnalyzerMappingCopyRequest
{
    public int SourceConnectionId { get; set; }
    public int TargetConnectionId { get; set; }
    public bool Overwrite { get; set; }
    public int? UserId { get; set; }
}

public class AnalyzerMappingCopyResult
{
    public int Inserted { get; set; }
    public int Updated { get; set; }
    public int Skipped { get; set; }
}

public class AnalyzerOrderLineDto
{
    public string Barcode { get; set; } = string.Empty;
    public long SampleCollectionId { get; set; }
    public int LabOrderId { get; set; }
    public int PatientId { get; set; }
    public int InvestigationId { get; set; }
    public string TestCode { get; set; } = string.Empty;
    public string TestName { get; set; } = string.Empty;
    public string AnalyzerTestCode { get; set; } = string.Empty;
}

public class AnalyzerParsedResult
{
    public string SampleBarcode { get; set; } = string.Empty;
    public string AnalyzerTestCode { get; set; } = string.Empty;
    public string? ResultValue { get; set; }
    public string? Unit { get; set; }
    public string? AbnormalFlag { get; set; }
    public string? InstrumentResultTime { get; set; }
}

public class AnalyzerSaveMessageRequest
{
    public int ConnectionId { get; set; }
    public Guid AgentMessageGuid { get; set; }
    public string Direction { get; set; } = "IN";
    public string MessageText { get; set; } = string.Empty;
    public string ParseStatus { get; set; } = "OK";
    public string? ParseError { get; set; }
    public DateTime? ReceivedAt { get; set; }
    public List<AnalyzerParsedResult> Results { get; set; } = new();
}

public class AnalyzerSaveMessageResult
{
    public long MessageId { get; set; }
    public bool Duplicate { get; set; }
    public int ResultsStored { get; set; }
}

public class AnalyzerResultDto
{
    public long Result_Id { get; set; }
    public long Message_Id { get; set; }
    public int Connection_Id { get; set; }
    public int CompanyId { get; set; }
    public string? Connection_Name { get; set; }
    public int BranchId { get; set; }
    public string? BranchName { get; set; }
    public string Sample_Barcode { get; set; } = string.Empty;
    public string Analyzer_Test_Code { get; set; } = string.Empty;
    public int? Investigation_Id { get; set; }
    public string? Test_Code { get; set; }
    public string? Test_Name { get; set; }
    public long? SampleCollection_Id { get; set; }
    public int? LabOrderId { get; set; }
    public int? PatientId { get; set; }
    public string? Result_Value { get; set; }
    public decimal? Numeric_Value { get; set; }
    public string? Final_Value { get; set; }
    public string? Unit { get; set; }
    public string? Abnormal_Flag { get; set; }
    public bool Is_Critical { get; set; }
    public DateTime? Instrument_Result_Time { get; set; }
    public string Status { get; set; } = string.Empty;
    public int? Reviewed_By { get; set; }
    public DateTime? Reviewed_Date { get; set; }
    public string? Reject_Reason { get; set; }
    public DateTime CreatedDate { get; set; }
    public string? Message_Text { get; set; }
    public DateTime? Received_At { get; set; }
    public string? Parse_Status { get; set; }
    public string? Parse_Error { get; set; }
}

public class AnalyzerResultPage
{
    public int TotalCount { get; set; }
    public List<AnalyzerResultDto> Items { get; set; } = new();
    public Dictionary<string, int> StatusCounts { get; set; } = new();
}

public class AnalyzerResultRejectRequest
{
    public string Reason { get; set; } = string.Empty;
    public int UserId { get; set; }
}

public class AnalyzerReprocessResult
{
    public int Resolved { get; set; }
    public int StillOpen { get; set; }
}

public class AnalyzerMessageDto
{
    public long Message_Id { get; set; }
    public int Connection_Id { get; set; }
    public int CompanyId { get; set; }
    public string? Connection_Name { get; set; }
    public int BranchId { get; set; }
    public string? BranchName { get; set; }
    public string Direction { get; set; } = string.Empty;
    public string Protocol { get; set; } = string.Empty;
    public string? Message_Preview { get; set; }
    public string? Message_Text { get; set; }
    public DateTime Received_At { get; set; }
    public string Parse_Status { get; set; } = string.Empty;
    public string? Parse_Error { get; set; }
    public Guid Agent_Message_Guid { get; set; }
    public int ResultCount { get; set; }
}

public class AnalyzerMessagePage
{
    public int TotalCount { get; set; }
    public List<AnalyzerMessageDto> Items { get; set; } = new();
}

public class AnalyzerMessageResultLine
{
    public long Result_Id { get; set; }
    public string Sample_Barcode { get; set; } = string.Empty;
    public string Analyzer_Test_Code { get; set; } = string.Empty;
    public string? Test_Name { get; set; }
    public string? Result_Value { get; set; }
    public string? Final_Value { get; set; }
    public string? Unit { get; set; }
    public string? Abnormal_Flag { get; set; }
    public bool Is_Critical { get; set; }
    public string Status { get; set; } = string.Empty;
}

public class AnalyzerMessageDetail
{
    public AnalyzerMessageDto Message { get; set; } = new();
    public List<AnalyzerMessageResultLine> Results { get; set; } = new();
}
