using System.Data;
using System.Text.Json;
using ClosedXML.Excel;
using Dapper;
using EMR.Web.Data;

namespace EMR.Web.Services;

/// <summary>
/// Rate card of a tariff category as an Excel sheet (SQLScripts 2672): download with the rates in force,
/// upload the filled sheet, preview, save from a date. Sheets: Rooms, Services, Procedures.
/// Column A of each sheet is a hidden key; a row with all rate cells blank is skipped (its fallback rate stays).
/// </summary>
public class RateCardService(IDbConnectionFactory db)
{
    private static readonly string[] RoomCols = ["RoomCharge", "BedCharge", "NursingCharge", "RmoCharge", "AttendantCharge", "IsolationCharge", "GstPercentage"];
    private static readonly string[] RoomHeads = ["Room charge", "Bed charge", "Nursing", "RMO", "Attendant", "Isolation", "GST %"];
    private static readonly string[] ProcCols = ["SurgeonFee", "AssistantFee", "AnaesthetistFee", "OtCharges", "EquipmentCharges", "ConsumableCharges", "NursingCharges"];
    private static readonly string[] ProcHeads = ["Surgeon", "Assistant", "Anaesthetist", "OT", "Equipment", "Consumables", "Nursing"];

    public async Task<byte[]> BuildSheetAsync(int tariffCategoryId, string categoryName, int companyId, int branchId)
    {
        using var con = db.CreateConnection();
        using var m = await con.QueryMultipleAsync("dbo.usp_TariffCategory_RateSheet",
            new { TariffCategoryId = tariffCategoryId, CompanyId = companyId, BranchId = branchId }, commandType: CommandType.StoredProcedure);
        var rooms = (await m.ReadAsync()).Cast<IDictionary<string, object?>>().ToList();
        var services = (await m.ReadAsync()).Cast<IDictionary<string, object?>>().ToList();
        var procs = (await m.ReadAsync()).Cast<IDictionary<string, object?>>().ToList();

        using var wb = new XLWorkbook();
        var help = wb.Worksheets.Add("Read me");
        string[] lines =
        [
            "Rate card: " + categoryName,
            "",
            "1. Type this payer's rates in the white cells of the Rooms, Services and Procedures sheets.",
            "2. Leave a row blank if the payer has no rate for it: the fallback rate card is used for that item.",
            "3. Do not change, move or delete column A (hidden key) or the rows' order of columns.",
            "4. Upload the sheet on the same page, check the preview, choose the date the rates start, and save.",
            "",
            "Procedure total = the sum of its fees. ICU and OT rates are entered on their own masters."
        ];
        for (var i = 0; i < lines.Length; i++) help.Cell(i + 1, 1).Value = lines[i];
        help.Cell(1, 1).Style.Font.Bold = true; help.Column(1).Width = 110;

        Sheet(wb, "Rooms", ["Key", "Ward", "Room", "Bed category", .. RoomHeads], rooms,
            r => $"{r["WardId"]}|{r["RoomId"]}|{r["BedCategoryId"]}", r => [r["WardName"], r["RoomNumber"], r["CategoryName"]], RoomCols);
        Sheet(wb, "Services", ["Key", "Code", "Service", "Group", "Rate"], services,
            r => $"{r["Id"]}", r => [r["Code"], r["Name"], r["Group"]], ["Rate"]);
        Sheet(wb, "Procedures", ["Key", "Code", "Procedure", "Group", .. ProcHeads], procs,
            r => $"{r["Id"]}", r => [r["Code"], r["Name"], r["Group"]], ProcCols);

        using var ms = new MemoryStream();
        wb.SaveAs(ms);
        return ms.ToArray();
    }

    private static void Sheet(XLWorkbook wb, string name, string[] heads, List<IDictionary<string, object?>> rows,
        Func<IDictionary<string, object?>, string> key, Func<IDictionary<string, object?>, object?[]> info, string[] rateCols)
    {
        var ws = wb.Worksheets.Add(name);
        for (var c = 0; c < heads.Length; c++) ws.Cell(1, c + 1).Value = heads[c];
        ws.Row(1).Style.Font.Bold = true; ws.Row(1).Style.Fill.BackgroundColor = XLColor.FromHtml("#E9E3F3");
        var infoCount = heads.Length - 1 - rateCols.Length;
        for (var i = 0; i < rows.Count; i++)
        {
            var r = rows[i]; var row = i + 2;
            ws.Cell(row, 1).Value = key(r);
            var inf = info(r);
            for (var c = 0; c < infoCount; c++)
            {
                ws.Cell(row, c + 2).Value = inf[c]?.ToString() ?? "";
                ws.Cell(row, c + 2).Style.Fill.BackgroundColor = XLColor.FromHtml("#F4F4F4");
            }
            for (var c = 0; c < rateCols.Length; c++)
            {
                var v = r[rateCols[c]];
                if (v is not null) ws.Cell(row, 2 + infoCount + c).Value = Convert.ToDecimal(v);
                ws.Cell(row, 2 + infoCount + c).Style.NumberFormat.Format = "0.00";
            }
        }
        ws.Column(1).Hide();
        ws.Columns(2, heads.Length).AdjustToContents(1, Math.Min(rows.Count + 1, 300));
        ws.SheetView.FreezeRows(1);
    }

    /// <summary>Reads the uploaded sheet into the rows the import procedure takes. Returns (rows, problems found while reading).</summary>
    public static (List<Dictionary<string, object?>> Rows, List<string> Problems) ReadSheet(Stream file)
    {
        var rows = new List<Dictionary<string, object?>>(); var problems = new List<string>();
        using var wb = new XLWorkbook(file);
        void Read(string sheet, string s, string[] cols, int firstRateCol)
        {
            if (!wb.TryGetWorksheet(sheet, out var ws)) return;
            foreach (var xr in ws.RowsUsed().Skip(1))
            {
                var keyText = xr.Cell(1).GetString().Trim();
                if (keyText.Length == 0) continue;
                var vals = new Dictionary<string, object?>();
                bool any = false, bad = false;
                for (var c = 0; c < cols.Length; c++)
                {
                    var cell = xr.Cell(firstRateCol + c);
                    if (cell.IsEmpty() || cell.GetString().Trim().Length == 0) { vals[cols[c]] = null; continue; }
                    if (cell.TryGetValue(out decimal d)) { vals[cols[c]] = d; any = true; }
                    else { bad = true; problems.Add($"{sheet} row {xr.RowNumber()}: '{cell.GetString()}' is not a number."); }
                }
                if (!any || bad) continue;   // blank row: keep the fallback rate
                var row = new Dictionary<string, object?> { ["S"] = s, ["Row"] = xr.RowNumber() };
                var k = keyText.Split('|');
                if (s == "R")
                {
                    if (k.Length != 3 || !int.TryParse(k[0], out var w) || !int.TryParse(k[1], out var rm) || !int.TryParse(k[2], out var b))
                    { problems.Add($"{sheet} row {xr.RowNumber()}: the hidden key was changed."); continue; }
                    row["WardId"] = w; row["RoomId"] = rm; row["BedCategoryId"] = b;
                    if (vals["RoomCharge"] is null) vals["RoomCharge"] = 0m;
                }
                else
                {
                    if (!int.TryParse(keyText, out var id)) { problems.Add($"{sheet} row {xr.RowNumber()}: the hidden key was changed."); continue; }
                    row["Id"] = id;
                }
                foreach (var kv in vals) row[kv.Key] = kv.Value;
                rows.Add(row);
            }
        }
        Read("Rooms", "R", RoomCols, 5);
        Read("Services", "S", ["Rate"], 5);
        Read("Procedures", "P", ProcCols, 5);
        return (rows, problems);
    }

    public async Task<IEnumerable<dynamic>> ImportAsync(int tariffCategoryId, int companyId, int branchId, DateTime effectiveFrom,
        List<Dictionary<string, object?>> rows, bool save, int? userId)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync("dbo.usp_TariffCategory_ImportRates", new
        {
            TariffCategoryId = tariffCategoryId, CompanyId = companyId, BranchId = branchId, EffectiveFrom = effectiveFrom.Date,
            Json = JsonSerializer.Serialize(rows), Save = save, UserId = userId
        }, commandType: CommandType.StoredProcedure);
    }
}
