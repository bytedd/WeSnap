using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage.Streams;

namespace WeSnap.Services;

/// <summary>
/// Offline Windows 10/11 OCR powered by native WinRT Windows.Media.Ocr.OcrEngine (zero cloud dependency).
/// </summary>
public static class OcrService
{
    public static async Task<string> RecognizeTextAsync(Bitmap bitmap)
    {
        if (bitmap.Width < 3 || bitmap.Height < 3)
            return string.Empty;

        var engine = OcrEngine.TryCreateFromUserProfileLanguages();
        if (engine == null)
        {
            var available = OcrEngine.AvailableRecognizerLanguages;
            if (available.Count > 0)
            {
                engine = OcrEngine.TryCreateFromLanguage(available[0]);
            }
        }
        if (engine == null)
        {
            throw new InvalidOperationException("系统未安装可用的 Windows OCR 语言包，请在 Windows「设置 → 时间和语言 → 语言」中安装中文或英文语言包后重试。");
        }

        // Guard against WinRT OcrEngine.MaxImageDimension (typically 2600px) on 4K/ultrawide captures,
        // and encode PNG off the UI thread so large captures never freeze the WPF dispatcher.
        int maxDim = (int)OcrEngine.MaxImageDimension;
        byte[] pngBytes = await Task.Run(() => EncodeForOcr(bitmap, maxDim)).ConfigureAwait(false);

        using var ras = new InMemoryRandomAccessStream();
        await ras.WriteAsync(pngBytes.AsBuffer());
        await ras.FlushAsync();
        ras.Seek(0);

        var decoder = await BitmapDecoder.CreateAsync(ras);
        using var softwareBitmap = await decoder.GetSoftwareBitmapAsync(
            BitmapPixelFormat.Bgra8,
            BitmapAlphaMode.Premultiplied);
        var result = await engine.RecognizeAsync(softwareBitmap);
        return string.Join(Environment.NewLine, result.Lines.Select(l => l.Text));
    }

    private static byte[] EncodeForOcr(Bitmap bitmap, int maxDim)
    {
        Bitmap? resized = null;
        try
        {
            Bitmap source = bitmap;
            if (maxDim > 0 && (bitmap.Width > maxDim || bitmap.Height > maxDim))
            {
                double ratio = Math.Min((double)maxDim / bitmap.Width, (double)maxDim / bitmap.Height);
                int targetW = Math.Max(3, (int)Math.Floor(bitmap.Width * ratio));
                int targetH = Math.Max(3, (int)Math.Floor(bitmap.Height * ratio));
                resized = new Bitmap(targetW, targetH, PixelFormat.Format32bppArgb);
                using var g = Graphics.FromImage(resized);
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.DrawImage(bitmap, 0, 0, targetW, targetH);
                source = resized;
            }

            using var ms = new MemoryStream();
            source.Save(ms, ImageFormat.Png);
            return ms.ToArray();
        }
        finally
        {
            resized?.Dispose();
        }
    }
}
