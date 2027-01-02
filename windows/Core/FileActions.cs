using System.Collections.Specialized;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.IO.Compression;
using System.Windows;
using Windows.Globalization;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;

namespace FileShelf.Core;

public enum ImageActionKind
{
    ConvertToJpeg,
    ConvertToPng,
    ResizeHalf
}

public static class FileActions
{
    public static void OpenDefaultPreview(IEnumerable<ShelfItem> items)
    {
        var first = items.FirstOrDefault(i => i.HasValidFile);
        if (first?.FilePath is null) return;
        try
        {
            Process.Start(new ProcessStartInfo(first.FilePath) { UseShellExecute = true });
        }
        catch { }
    }

    public static void RevealInExplorer(IEnumerable<ShelfItem> items)
    {
        var first = items.FirstOrDefault(i => i.HasValidFile);
        if (first?.FilePath is null) return;
        try
        {
            Process.Start("explorer.exe", $"/select,\"{first.FilePath}\"");
        }
        catch { }
    }

    public static void CopyToClipboard(IEnumerable<ShelfItem> items)
    {
        var list = items.ToList();
        var filePaths = list.Where(i => i.HasValidFile && i.FilePath is not null).Select(i => i.FilePath!).ToList();
        try
        {
            if (filePaths.Count > 0)
            {
                var sc = new StringCollection();
                foreach (var p in filePaths) sc.Add(p);
                System.Windows.Clipboard.SetFileDropList(sc);
                return;
            }

            var texts = list.Select(i => i.Kind switch
            {
                ShelfItemKind.WebUrl => i.WebUrl,
                ShelfItemKind.PlainText => i.PlainText,
                _ => null
            }).Where(s => !string.IsNullOrEmpty(s)).ToList();

            if (texts.Count > 0)
                System.Windows.Clipboard.SetText(string.Join(Environment.NewLine, texts));
        }
        catch { }
    }

    public static void CopyPaths(IEnumerable<ShelfItem> items)
    {
        var paths = items.Where(i => i.HasValidFile && i.FilePath is not null).Select(i => i.FilePath!).ToList();
        if (paths.Count == 0) return;
        try { System.Windows.Clipboard.SetText(string.Join(Environment.NewLine, paths)); }
        catch { }
    }

    public static void CreateZipArchive(IEnumerable<ShelfItem> items, ShelfStore store)
    {
        var paths = items.Where(i => i.HasValidFile && i.FilePath is not null).Select(i => i.FilePath!).ToList();
        if (paths.Count == 0) return;

        var cacheDir = ShelfStore.EnsureCacheDirectory();
        var stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss");
        var shortId = Guid.NewGuid().ToString("N")[..4];
        var baseName = paths.Count == 1
            ? Path.GetFileNameWithoutExtension(paths[0])
            : $"Archive-{stamp}";
        if (string.IsNullOrWhiteSpace(baseName)) baseName = $"Archive-{stamp}";
        var destPath = Path.Combine(cacheDir, $"{baseName}-{shortId}.zip");

        _ = Task.Run(() =>
        {
            try
            {
                using (var archive = ZipFile.Open(destPath, ZipArchiveMode.Create))
                {
                    var usedTopNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                    foreach (var path in paths)
                    {
                        var topName = DeduplicateName(Path.GetFileName(path.TrimEnd(Path.DirectorySeparatorChar)), usedTopNames);
                        if (Directory.Exists(path))
                        {
                            AddDirectoryToZip(archive, path, topName);
                        }
                        else if (File.Exists(path))
                        {
                            archive.CreateEntryFromFile(path, topName, CompressionLevel.Optimal);
                        }
                    }
                }

                if (File.Exists(destPath))
                {
                    System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
                        store.AddCachedFile(destPath, $"{baseName}.zip"));
                }
            }
            catch { }
        });
    }

    public static void ProcessImages(IEnumerable<ShelfItem> items, ImageActionKind action, ShelfStore store)
    {
        var paths = items.Where(i => i.IsImage && i.FilePath is not null).Select(i => i.FilePath!).ToList();
        if (paths.Count == 0) return;

        var cacheDir = ShelfStore.EnsureCacheDirectory();
        _ = Task.Run(() =>
        {
            var outputs = new List<(string Path, string DisplayName)>();
            foreach (var path in paths)
            {
                try
                {
                    using var src = new Bitmap(path);
                    var stem = Path.GetFileNameWithoutExtension(path);
                    var shortId = Guid.NewGuid().ToString("N")[..4];

                    if (action == ImageActionKind.ConvertToJpeg)
                    {
                        var dest = Path.Combine(cacheDir, $"{stem}-{shortId}.jpg");
                        SaveJpeg(src, dest, 84L);
                        outputs.Add((dest, $"{stem}.jpg"));
                    }
                    else if (action == ImageActionKind.ConvertToPng)
                    {
                        var dest = Path.Combine(cacheDir, $"{stem}-{shortId}.png");
                        src.Save(dest, ImageFormat.Png);
                        outputs.Add((dest, $"{stem}.png"));
                    }
                    else if (action == ImageActionKind.ResizeHalf)
                    {
                        int nw = Math.Max(1, src.Width / 2);
                        int nh = Math.Max(1, src.Height / 2);
                        using var resized = new Bitmap(nw, nh);
                        using (var g = Graphics.FromImage(resized))
                        {
                            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                            g.DrawImage(src, 0, 0, nw, nh);
                        }
                        var dest = Path.Combine(cacheDir, $"{stem}-50-{shortId}.jpg");
                        SaveJpeg(resized, dest, 86L);
                        outputs.Add((dest, $"{stem}-50%.jpg"));
                    }
                }
                catch { }
            }

            if (outputs.Count == 0) return;
            System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
            {
                Guid? batchId = outputs.Count > 1 ? Guid.NewGuid() : null;
                foreach (var (p, name) in outputs)
                    store.AddCachedFile(p, name, batchId);
            });
        });
    }

    public static void StripExif(IEnumerable<ShelfItem> items, ShelfStore store)
    {
        var paths = items.Where(i => i.IsImage && i.FilePath is not null).Select(i => i.FilePath!).ToList();
        if (paths.Count == 0) return;

        var cacheDir = ShelfStore.EnsureCacheDirectory();
        _ = Task.Run(() =>
        {
            var outputs = new List<(string Path, string DisplayName)>();
            foreach (var path in paths)
            {
                try
                {
                    using var src = new Bitmap(path);
                    using var clean = new Bitmap(src.Width, src.Height, PixelFormat.Format32bppArgb);
                    using (var g = Graphics.FromImage(clean))
                    {
                        g.DrawImage(src, 0, 0, src.Width, src.Height);
                    }

                    bool isPng = Path.GetExtension(path).Equals(".png", StringComparison.OrdinalIgnoreCase);
                    var stem = Path.GetFileNameWithoutExtension(path);
                    var shortId = Guid.NewGuid().ToString("N")[..4];
                    var ext = isPng ? "png" : "jpg";
                    var dest = Path.Combine(cacheDir, $"{stem}-clean-{shortId}.{ext}");
                    if (isPng) clean.Save(dest, ImageFormat.Png);
                    else SaveJpeg(clean, dest, 92L);
                    outputs.Add((dest, $"{stem}-无EXIF.{ext}"));
                }
                catch { }
            }

            if (outputs.Count == 0) return;
            System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
            {
                Guid? batchId = outputs.Count > 1 ? Guid.NewGuid() : null;
                foreach (var (p, name) in outputs)
                    store.AddCachedFile(p, name, batchId);
            });
        });
    }

    public static void StitchImagesVertically(IEnumerable<ShelfItem> items, ShelfStore store)
    {
        var paths = items.Where(i => i.IsImage && i.FilePath is not null).Select(i => i.FilePath!).ToList();
        if (paths.Count < 2) return;

        var cacheDir = ShelfStore.EnsureCacheDirectory();
        var stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss");
        var shortId = Guid.NewGuid().ToString("N")[..4];
        var dest = Path.Combine(cacheDir, $"Stitched-{stamp}-{shortId}.png");

        _ = Task.Run(() =>
        {
            var loaded = new List<Bitmap>();
            try
            {
                foreach (var p in paths)
                    loaded.Add(new Bitmap(p));
                if (loaded.Count < 2) return;

                int targetW = Math.Min(loaded.Max(b => b.Width), 2400);
                var heights = loaded.Select(b => Math.Max(1, (int)Math.Round(b.Height * (targetW / (double)Math.Max(1, b.Width))))).ToList();
                int totalH = heights.Sum();
                if (totalH <= 0) return;

                using var canvas = new Bitmap(targetW, totalH, PixelFormat.Format32bppArgb);
                using (var g = Graphics.FromImage(canvas))
                {
                    g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    int y = 0;
                    for (int i = 0; i < loaded.Count; i++)
                    {
                        g.DrawImage(loaded[i], 0, y, targetW, heights[i]);
                        y += heights[i];
                    }
                }
                canvas.Save(dest, ImageFormat.Png);

                System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
                    store.AddCachedFile(dest, $"Stitched-{stamp}.png"));
            }
            catch { }
            finally
            {
                foreach (var b in loaded) b.Dispose();
            }
        });
    }

    public static void RecognizeText(IEnumerable<ShelfItem> items, ShelfStore store)
    {
        var paths = items.Where(i => i.IsImage && i.FilePath is not null).Select(i => i.FilePath!).ToList();
        if (paths.Count == 0) return;
        RecognizeTextFromFiles(paths, store);
    }

    public static void RecognizeTextFromFiles(List<string> paths, ShelfStore store)
    {
        if (paths.Count == 0) return;
        _ = Task.Run(async () =>
        {
            var engine = CreateOcrEngine();
            if (engine is null) return;

            var chunks = new List<string>();
            foreach (var path in paths)
            {
                try
                {
                    if (!File.Exists(path)) continue;
                    using var fs = File.OpenRead(path);
                    var text = await RunOcrOnStreamAsync(engine, fs);
                    if (!string.IsNullOrWhiteSpace(text)) chunks.Add(text);
                }
                catch { }
            }

            var combined = string.Join(Environment.NewLine + Environment.NewLine, chunks).Trim();
            if (string.IsNullOrEmpty(combined)) return;

            System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
            {
                try { System.Windows.Clipboard.SetText(combined); } catch { }
                store.AddPlainText(combined);
            });
        });
    }

    public static void RecognizeTextFromPngBytes(byte[] pngBytes, ShelfStore store)
    {
        if (pngBytes.Length == 0) return;
        _ = Task.Run(async () =>
        {
            var engine = CreateOcrEngine();
            if (engine is null) return;
            try
            {
                using var ms = new MemoryStream(pngBytes);
                var text = await RunOcrOnStreamAsync(engine, ms);
                if (string.IsNullOrWhiteSpace(text)) return;

                System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
                {
                    try { System.Windows.Clipboard.SetText(text); } catch { }
                    store.AddPlainText(text);
                });
            }
            catch { }
        });
    }

    public static void RunCustomAction(CustomAction action, IEnumerable<ShelfItem> items, ShelfStore store)
    {
        var paths = items.Where(i => i.HasValidFile && i.FilePath is not null).Select(i => i.FilePath!).ToList();
        if (paths.Count == 0 || string.IsNullOrWhiteSpace(action.Command)) return;

        string firstEsc = paths[0].Replace("'", "''");
        string dirEsc = (Path.GetDirectoryName(paths[0]) ?? "").Replace("'", "''");
        string allEsc = string.Join(" ", paths.Select(p => $"'{p.Replace("'", "''")}'"));
        string script = action.Command
            .Replace("{files}", allEsc)
            .Replace("{file}", firstEsc)
            .Replace("{dir}", dirEsc);

        _ = Task.Run(() =>
        {
            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = "powershell.exe",
                    Arguments = $"-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command \"{script.Replace("\"", "\\\"")}\"",
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    UseShellExecute = false,
                    CreateNoWindow = true
                };
                using var proc = Process.Start(psi);
                if (proc is null) return;
                string stdout = proc.StandardOutput.ReadToEnd().Trim();
                proc.WaitForExit();
                if (proc.ExitCode != 0 || string.IsNullOrWhiteSpace(stdout)) return;

                if (action.OutputMode == CustomActionOutputMode.CopyAndAddText)
                {
                    System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
                    {
                        try { System.Windows.Clipboard.SetText(stdout); } catch { }
                        store.AddPlainText(stdout);
                    });
                }
                else if (action.OutputMode == CustomActionOutputMode.AddOutputFiles)
                {
                    var outFiles = stdout
                        .Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                        .Where(p => File.Exists(p) || Directory.Exists(p))
                        .ToList();
                    if (outFiles.Count > 0)
                    {
                        System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
                            store.AddLocalFiles(outFiles));
                    }
                }
            }
            catch { }
        });
    }

    private static OcrEngine? CreateOcrEngine()
    {
        try
        {
            var zh = new Language("zh-Hans");
            if (OcrEngine.IsLanguageSupported(zh))
                return OcrEngine.TryCreateFromLanguage(zh);
            return OcrEngine.TryCreateFromUserProfileLanguages();
        }
        catch
        {
            return null;
        }
    }

    private static async Task<string> RunOcrOnStreamAsync(OcrEngine engine, Stream stream)
    {
        using var ras = stream.AsRandomAccessStream();
        var decoder = await BitmapDecoder.CreateAsync(ras);
        using var softBmp = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied);
        var result = await engine.RecognizeAsync(softBmp);
        return string.Join(Environment.NewLine, result.Lines.Select(l => l.Text)).Trim();
    }

    private static void AddDirectoryToZip(ZipArchive archive, string dirPath, string entryPrefix)
    {
        foreach (var file in Directory.GetFiles(dirPath, "*", SearchOption.AllDirectories))
        {
            var rel = Path.GetRelativePath(dirPath, file).Replace('\\', '/');
            archive.CreateEntryFromFile(file, $"{entryPrefix}/{rel}", CompressionLevel.Optimal);
        }
    }

    private static string DeduplicateName(string name, HashSet<string> used)
    {
        if (used.Add(name)) return name;
        var stem = Path.GetFileNameWithoutExtension(name);
        var ext = Path.GetExtension(name);
        int n = 2;
        while (true)
        {
            var candidate = $"{stem}-{n}{ext}";
            if (used.Add(candidate)) return candidate;
            n++;
        }
    }

    private static void SaveJpeg(Bitmap bmp, string destPath, long quality)
    {
        var codec = ImageCodecInfo.GetImageEncoders().FirstOrDefault(c => c.FormatID == ImageFormat.Jpeg.Guid);
        if (codec is null)
        {
            bmp.Save(destPath, ImageFormat.Jpeg);
            return;
        }
        using var ep = new EncoderParameters(1);
        ep.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, quality);
        bmp.Save(destPath, codec, ep);
    }
}
