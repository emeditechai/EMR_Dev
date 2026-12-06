namespace EMR.Api.Services.BillReader;

/// <summary>A word on a bill page with its box (points from the top-left; y grows downwards).</summary>
public sealed record BillWord(string Text, double X0, double Y0, double X1, double Y1, int Page, double Confidence = 1)
{
    public double Xc => (X0 + X1) / 2;
    public double Yc => (Y0 + Y1) / 2;
    public double H => Y1 - Y0;
}

/// <summary>The words of every page, and where they came from (PDF text or OCR). Holds the cleaned page images of a scan /
/// photo for reading single cells again; dispose it when done.</summary>
public sealed class BillText : IDisposable
{
    public List<BillWord> Words { get; } = [];
    public string Source { get; set; } = "";       // PDF_TEXT | OCR
    public int Pages { get; set; }
    public List<string> Notes { get; } = [];
    public List<BillPageImage> Images { get; } = [];
    public void Dispose() { foreach (var i in Images) { i.Grey.Dispose(); i.Clean.Dispose(); } Images.Clear(); }
}

/// <summary>A page as OCR saw it: the grey and the cleaned black-and-white image; Scale and Offset turn image pixels into word units.</summary>
public sealed record BillPageImage(int Page, SkiaSharp.SKBitmap Grey, SkiaSharp.SKBitmap Clean, double Scale, double Offset);

/// <summary>A value read from the bill and how sure the reader is (0-1).</summary>
public sealed class BillField<T>
{
    public T? Value { get; set; }
    public double Confidence { get; set; }
    public static BillField<T> Of(T? value, double confidence) => new() { Value = value, Confidence = value is null ? 0 : confidence };
}

/// <summary>Another Item Master item the printed name might be.</summary>
public sealed record BillAlternative(int ItemId, string ItemName, double Score);

public sealed class BillLine
{
    public int Row { get; set; }
    public string BillText { get; set; } = "";            // the item as printed (for matching and learning)
    public int? ItemId { get; set; }
    public string? ItemName { get; set; }
    public double MatchScore { get; set; }                // 0-1
    public string MatchedBy { get; set; } = "";           // LEARNT | CODE | ML | NONE
    public List<BillAlternative> Alternatives { get; set; } = [];
    public BillField<string> BatchNo { get; set; } = new();
    public BillField<DateTime?> ExpiryDate { get; set; } = new();
    public BillField<decimal?> Mrp { get; set; } = new();
    public BillField<decimal?> Qty { get; set; } = new();
    public BillField<decimal?> FreeQty { get; set; } = new();
    public BillField<decimal?> Rate { get; set; } = new();
    public BillField<decimal?> DiscPercent { get; set; } = new();
    public BillField<decimal?> GstPercent { get; set; } = new();
    public BillField<decimal?> Amount { get; set; } = new();
    public List<string> Notes { get; set; } = [];
    /// <summary>Quantity and rate as printed when the bill counts pieces and the form counts packs (else null).</summary>
    public decimal? BillQty { get; set; }
    public decimal? BillRate { get; set; }
    public string? Hsn { get; set; }
    /// <summary>Where each numeric cell sits on the page (for reading it again); not sent to the browser.</summary>
    [System.Text.Json.Serialization.JsonIgnore] public Dictionary<string, BillBox> Boxes { get; } = [];
    /// <summary>Every word of the row with the column it was placed in (for the line maths); not sent to the browser.</summary>
    [System.Text.Json.Serialization.JsonIgnore] public List<BillToken> Tokens { get; } = [];
}

/// <summary>A word of a product row: its text, the column it sits in, its box and OCR confidence.</summary>
public sealed record BillToken(string Text, string Field, BillBox Box, double Confidence);

/// <summary>A box on a page (same units as <see cref="BillWord"/>).</summary>
public sealed record BillBox(int Page, double X0, double Y0, double X1, double Y1);

/// <summary>One step of reading a bill, as the review panel shows it: OK (green), WARN (check it), FAIL (not found), INFO.</summary>
public sealed class BillStep
{
    public string Key { get; set; } = "";
    public string Title { get; set; } = "";
    public string Status { get; set; } = "OK";
    public string Summary { get; set; } = "";
    public List<string> Details { get; set; } = [];
}

/// <summary>A row of the bill's HSN / GST summary table.</summary>
public sealed record BillHsnRow(string? Hsn, decimal Taxable, decimal GstPercent, decimal TaxAmount);

public sealed class BillReadResult
{
    public string Source { get; set; } = "";
    public int Pages { get; set; }
    public BillField<int?> SupplierId { get; set; } = new();
    public string? SupplierName { get; set; }
    public string? SupplierGstin { get; set; }
    public BillField<string> InvoiceNo { get; set; } = new();
    public BillField<DateTime?> InvoiceDate { get; set; } = new();
    public BillField<decimal?> InvoiceAmount { get; set; } = new();
    public BillField<decimal?> OtherCharges { get; set; } = new();
    public BillField<bool?> IsInterState { get; set; } = new();
    public List<BillLine> Lines { get; set; } = [];
    public List<string> Columns { get; set; } = [];      // the columns found in the item table
    public List<string> Notes { get; set; } = [];
    public decimal? LinesTotal { get; set; }              // sum of the line amounts read (with GST when the bill shows it)
    public List<IDictionary<string, object?>> Items { get; set; } = [];   // the form's item details of the matched items
    public List<BillStep> Steps { get; set; } = [];                        // the review panel: what each step found
    public decimal? GrossAmount { get; set; }                              // printed gross / sub total
    public decimal? TaxAmount { get; set; }                                // printed total tax
    public decimal? RoundOff { get; set; }
    public List<BillHsnRow> HsnSummary { get; set; } = [];
    public bool QtyInPieces { get; set; }                                  // the quantity column counts pieces (QTY (pcs) / Tabs / Nos)
    public double OcrConfidence { get; set; }                              // mean word confidence of the OCR (0-1)
    public bool GstinConfirmed { get; set; }                               // the GSTIN's check character agrees
    public bool GstinRepaired { get; set; }                                // characters of the GSTIN were corrected
    [System.Text.Json.Serialization.JsonIgnore] public int? TableEndRow { get; set; }
    [System.Text.Json.Serialization.JsonIgnore] public string? InvoiceNoRaw { get; set; }
    [System.Text.Json.Serialization.JsonIgnore] public Dictionary<string, string?> RawTotals { get; } = [];
}
