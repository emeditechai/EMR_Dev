using System.Diagnostics;
using System.Globalization;
using SkiaSharp;
using UglyToad.PdfPig;

namespace EMR.Api.Services.BillReader;

/// <summary>
/// The words of a bill with their position. A PDF that carries text is read directly (PdfPig, exact); a scanned PDF is
/// rendered page by page (PDFtoImage, 300 dpi) and read with Tesseract OCR, as is a photo (JPG / PNG). Photos are
/// straightened in grey, sharpened and enlarged first, which Tesseract reads far better.
/// Tesseract runs as the "tesseract" program (BillReader:TesseractPath, BillReader:TessdataPath in appsettings).
/// </summary>
public sealed class BillTextSource(IConfiguration config, ILogger<BillTextSource> logger)
{
    private string Tesseract => config["BillReader:TesseractPath"] is { Length: > 0 } p ? p : "tesseract";
    private string? Tessdata => config["BillReader:TessdataPath"] is { Length: > 0 } p ? p : null;

    public async Task<BillText> ReadAsync(byte[] file, string fileName, CancellationToken ct)
    {
        var ext = Path.GetExtension(fileName).ToLowerInvariant();
        var isPdf = ext == ".pdf" || (file.Length > 4 && file[0] == '%' && file[1] == 'P' && file[2] == 'D' && file[3] == 'F');
        if (isPdf)
        {
            var text = ReadPdfText(file);
            // a PDF with real text: enough words with letters in them
            if (text.Words.Count(w => w.Text.Any(char.IsLetter)) >= 15) return text;
            var ocr = new BillText { Source = "OCR" };
            ocr.Notes.Add("The PDF has no text layer (a scan): it was read with OCR.");
            var page = 0;
            foreach (var bmp in PDFtoImage.Conversion.ToImages(file, options: new PDFtoImage.RenderOptions(Dpi: 300)))
            {
                using (bmp) await OcrAsync(bmp, page++, ocr, ct);
                if (page >= 6) { ocr.Notes.Add("Only the first 6 pages were read."); break; }
            }
            ocr.Pages = page;
            return ocr;
        }
        using var image = SKBitmap.Decode(file) ?? throw new InvalidOperationException("The file is not a PDF or a picture (JPG / PNG) that can be read.");
        var res = new BillText { Source = "OCR", Pages = 1 };
        await OcrAsync(image, 0, res, ct);
        return res;
    }

    private static BillText ReadPdfText(byte[] file)
    {
        var res = new BillText { Source = "PDF_TEXT" };
        using var pdf = PdfDocument.Open(file);
        var offset = 0.0;
        foreach (var page in pdf.GetPages())
        {
            var h = page.Height;
            foreach (var w in page.GetWords())
            {
                if (string.IsNullOrWhiteSpace(w.Text)) continue;
                var b = w.BoundingBox;
                // PDF y grows upwards; pages are stacked one under the other
                res.Words.Add(new BillWord(w.Text.Trim(), b.Left, offset + (h - b.Top), b.Right, offset + (h - b.Bottom), page.Number - 1));
            }
            offset += h + 20;
            res.Pages++;
        }
        return res;
    }

    private async Task OcrAsync(SKBitmap source, int page, BillText into, CancellationToken ct)
    {
        // two cleaned images of the page: grey (contrast stretched) and black-and-white with the table's ruled lines removed;
        // the page is read from both and the better reading (more confident words) is kept. Both stay for re-reading cells.
        var grey = Prepare(source);
        var clean = Binarize(grey, removeRules: true);
        var scale = (double)source.Width / grey.Width;   // back to the size of the page
        var offset = into.Words.Count == 0 ? 0 : into.Words.Max(w => w.Y1) + 40;
        var mode = config["BillReader:Prep"] ?? "auto";
        var a = mode is "bin" ? [] : await WordsAsync(grey, page, scale, offset, ct);
        var b = mode is "grey" ? [] : await WordsAsync(clean, page, scale, offset, ct);
        static double Quality(List<BillWord> ws) => ws.Where(w => w.Text.Any(char.IsLetterOrDigit)).Sum(w => w.Confidence * Math.Min(w.Text.Length, 8));
        var useClean = Quality(b) > Quality(a);
        var firstWord = into.Words.Count;
        into.Words.AddRange(useClean ? b : a);
        into.Notes.Add(useClean ? "The page was cleaned (black-and-white, table lines removed) before reading." : "The page was read in grey (contrast stretched).");
        into.Images.Add(new BillPageImage(page, grey, clean, scale, offset));
        Deskew(into.Words, firstWord, into);
    }

    private async Task<List<BillWord>> WordsAsync(SKBitmap image, int page, double scale, double offset, CancellationToken ct, string psm = "6", string? whitelist = null)
    {
        var tmp = Path.Combine(Path.GetTempPath(), "emr-bill-" + Guid.NewGuid().ToString("N") + ".png");
        var res = new List<BillWord>();
        try
        {
            using (var fs = File.Create(tmp)) image.Encode(fs, SKEncodedImageFormat.Png, 100);
            var tsv = await RunTesseractAsync(tmp, ct, psm, whitelist);
            foreach (var line in tsv.Split('\n').Skip(1))
            {
                var c = line.Split('\t');
                if (c.Length < 12 || c[0] != "5") continue;           // level 5 = word
                var text = c[11].Trim();
                if (text.Length == 0) continue;
                var conf = double.TryParse(c[10], NumberStyles.Float, CultureInfo.InvariantCulture, out var cf) ? cf / 100 : 0;
                if (conf < 0.15 && !text.Any(char.IsLetterOrDigit)) continue;
                double L = int.Parse(c[6]), T = int.Parse(c[7]), W = int.Parse(c[8]), H = int.Parse(c[9]);
                res.Add(new BillWord(text, L * scale, offset + T * scale, (L + W) * scale, offset + (T + H) * scale, page, Math.Max(0, conf)));
            }
        }
        finally { try { File.Delete(tmp); } catch { /* temp file */ } }
        return res;
    }

    /// <summary>
    /// Black-and-white by a local threshold (each pixel against the mean of the square around it, so shadows and uneven
    /// light in a photo do not swallow the print); with removeRules, the long straight runs of ink - a table's ruled lines,
    /// which make OCR read the text beside them wrongly - are wiped.
    /// </summary>
    public static SKBitmap Binarize(SKBitmap grey, bool removeRules)
    {
        int w = grey.Width, h = grey.Height;
        var src = grey.GetPixelSpan();      // Gray8: one byte per pixel
        var integral = new long[(w + 1) * (h + 1)];
        for (var y = 0; y < h; y++)
        {
            long row = 0;
            for (var x = 0; x < w; x++)
            {
                row += src[y * w + x];
                integral[(y + 1) * (w + 1) + x + 1] = integral[y * (w + 1) + x + 1] + row;
            }
        }
        var r = Math.Max(10, w / 120);      // half window ~ 2 letters
        var ink = new bool[w * h];
        for (var y = 0; y < h; y++)
        {
            int y0 = Math.Max(0, y - r), y1 = Math.Min(h, y + r + 1);
            for (var x = 0; x < w; x++)
            {
                int x0 = Math.Max(0, x - r), x1 = Math.Min(w, x + r + 1);
                var sum = integral[y1 * (w + 1) + x1] - integral[y0 * (w + 1) + x1] - integral[y1 * (w + 1) + x0] + integral[y0 * (w + 1) + x0];
                var mean = sum / (double)((x1 - x0) * (y1 - y0));
                ink[y * w + x] = src[y * w + x] < mean - 12 && src[y * w + x] < 200;
            }
        }
        if (removeRules)
        {
            var minH = Math.Max(60, w / 18); var minV = Math.Max(60, h / 25);
            var wipe = new bool[w * h];
            for (var y = 0; y < h; y++)
                for (var x = 0; x < w;)
                {
                    if (!ink[y * w + x]) { x++; continue; }
                    var s = x; while (x < w && ink[y * w + x]) x++;
                    if (x - s >= minH) for (var k = s; k < x; k++) wipe[y * w + k] = true;
                }
            for (var x = 0; x < w; x++)
                for (var y = 0; y < h;)
                {
                    if (!ink[y * w + x]) { y++; continue; }
                    var s = y; while (y < h && ink[y * w + x]) y++;
                    if (y - s >= minV) for (var k = s; k < y; k++) wipe[k * w + x] = true;
                }
            for (var i = 0; i < ink.Length; i++) if (wipe[i]) ink[i] = false;
        }
        var dst = new SKBitmap(w, h, SKColorType.Gray8, SKAlphaType.Opaque);
        var bytes = new byte[ink.Length];
        for (var i = 0; i < ink.Length; i++) bytes[i] = ink[i] ? (byte)0 : (byte)255;
        System.Runtime.InteropServices.Marshal.Copy(bytes, 0, dst.GetPixels(), bytes.Length);
        return dst;
    }

    /// <summary>
    /// A photo is rarely straight: across a wide bill one printed line drifts up or down by more than a line's height, which
    /// splits product rows. The tilt is measured from neighbouring words on the same line (median slope) and every word's
    /// height is corrected for it.
    /// </summary>
    private static void Deskew(List<BillWord> words, int from, BillText into)
    {
        var page = words.Skip(from).ToList();
        if (page.Count < 30) return;
        var slopes = new List<double>();
        foreach (var w in page)
        {
            var right = page.Where(o => o.X0 > w.X1 && o.X0 - w.X1 < w.H * 8 && Math.Abs(o.Yc - w.Yc) < w.H * 0.8 && Math.Abs(o.H - w.H) < w.H * 0.5)
                            .OrderBy(o => o.X0).FirstOrDefault();
            if (right != null && right.Xc - w.Xc > w.H) slopes.Add((right.Yc - w.Yc) / (right.Xc - w.Xc));
        }
        if (slopes.Count < 15) return;
        slopes.Sort();
        var slope = slopes[slopes.Count / 2];
        if (Math.Abs(slope) < 0.002) return;                 // straight enough (under ~0.1 degree)
        var x0 = page.Min(w => w.X0);
        for (var i = from; i < words.Count; i++)
        {
            var w = words[i]; var dy = slope * (w.Xc - x0);
            words[i] = w with { Y0 = w.Y0 - dy, Y1 = w.Y1 - dy };
        }
        into.Notes.Add($"The photo was tilted by {Math.Atan(slope) * 180 / Math.PI:0.0} degrees; straightened.");
    }

    /// <summary>Grey, enlarged so text is ~30 px high (Tesseract's best), contrast stretched.</summary>
    private static SKBitmap Prepare(SKBitmap src)
    {
        var factor = src.Width < 1800 ? Math.Min(3.0, 2400.0 / src.Width) : 1.0;
        var w = (int)(src.Width * factor); var h = (int)(src.Height * factor);
        var dst = new SKBitmap(w, h, SKColorType.Gray8, SKAlphaType.Opaque);
        using var canvas = new SKCanvas(dst);
        canvas.Clear(SKColors.White);
        using var paint = new SKPaint
        {
            ColorFilter = SKColorFilter.CreateColorMatrix(
            [
                0.299f * 1.35f, 0.587f * 1.35f, 0.114f * 1.35f, 0, -0.12f,
                0.299f * 1.35f, 0.587f * 1.35f, 0.114f * 1.35f, 0, -0.12f,
                0.299f * 1.35f, 0.587f * 1.35f, 0.114f * 1.35f, 0, -0.12f,
                0, 0, 0, 1, 0
            ])
        };
        canvas.DrawImage(SKImage.FromBitmap(src), new SKRect(0, 0, w, h), new SKSamplingOptions(SKCubicResampler.Mitchell), paint);
        return dst;
    }

    private async Task<string> RunTesseractAsync(string image, CancellationToken ct, string psm = "6", string? whitelist = null)
    {
        // --psm 6: one uniform block of text, which keeps the columns of a bill on the same line
        var psi = new ProcessStartInfo(Tesseract) { RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true };
        var args = new List<string> { image, "stdout", "--psm", psm, "-l", "eng", "-c", "preserve_interword_spaces=1" };
        if (whitelist != null) { args.Add("-c"); args.Add("tessedit_char_whitelist=" + whitelist); }
        args.Add("tsv");
        foreach (var a in args) psi.ArgumentList.Add(a);
        if (Tessdata != null) psi.Environment["TESSDATA_PREFIX"] = Tessdata;
        Process p;
        try { p = Process.Start(psi) ?? throw new InvalidOperationException("Tesseract did not start."); }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            logger.LogError(ex, "Tesseract OCR is not installed or not found at {Path}", Tesseract);
            throw new InvalidOperationException("OCR (Tesseract) is not installed on the server, so scans and photos cannot be read. Digital PDF bills still work. Install Tesseract or set BillReader:TesseractPath.");
        }
        using (p)
        {
            using var reg = ct.Register(() => { try { p.Kill(true); } catch { /* ended */ } });
            var stdout = p.StandardOutput.ReadToEndAsync(ct);
            var stderr = p.StandardError.ReadToEndAsync(ct);
            await p.WaitForExitAsync(ct);
            if (p.ExitCode != 0) throw new InvalidOperationException("OCR failed: " + (await stderr).Trim());
            return await stdout;
        }
    }
}
