using System.IO;
using System.Windows.Input;

namespace FileShelf.Core;

public enum ShelfMaterialStyle
{
    CrispGlass,       // Win11 Acrylic / translucent dark glass
    PureTranslucent,  // Zero-blur dark translucent
    MicaGlass         // Win11 Mica backdrop
}

public enum ScreenshotMode
{
    Area,
    Window,
    Fullscreen,
    Delayed3s
}

public enum ShelfItemKind
{
    LocalFile,
    CachedFile,
    WebUrl,
    PlainText
}

public sealed class HotKeyBinding : IEquatable<HotKeyBinding>
{
    public uint Modifiers { get; set; }
    public uint VirtualKey { get; set; }

    public HotKeyBinding() { }
    public HotKeyBinding(uint modifiers, uint virtualKey)
    {
        Modifiers = modifiers;
        VirtualKey = virtualKey;
    }

    public static HotKeyBinding DefaultScreenshot => new(Native.Win32.MOD_CONTROL | Native.Win32.MOD_SHIFT, (uint)KeyInterop.VirtualKeyFromKey(Key.S));
    public static HotKeyBinding DefaultToggleShelf => new(Native.Win32.MOD_ALT | Native.Win32.MOD_SHIFT, (uint)KeyInterop.VirtualKeyFromKey(Key.Space));
    public static HotKeyBinding DefaultClipboard => new(Native.Win32.MOD_ALT | Native.Win32.MOD_SHIFT, (uint)KeyInterop.VirtualKeyFromKey(Key.A));

    public string DisplayString
    {
        get
        {
            var parts = new List<string>();
            if ((Modifiers & Native.Win32.MOD_CONTROL) != 0) parts.Add("Ctrl");
            if ((Modifiers & Native.Win32.MOD_ALT) != 0) parts.Add("Alt");
            if ((Modifiers & Native.Win32.MOD_SHIFT) != 0) parts.Add("Shift");
            if ((Modifiers & Native.Win32.MOD_WIN) != 0) parts.Add("Win");
            var key = KeyInterop.KeyFromVirtualKey((int)VirtualKey);
            parts.Add(key == Key.Space ? "Space" : key.ToString());
            return string.Join("+", parts);
        }
    }

    public bool Equals(HotKeyBinding? other) =>
        other is not null && Modifiers == other.Modifiers && VirtualKey == other.VirtualKey;

    public override bool Equals(object? obj) => Equals(obj as HotKeyBinding);
    public override int GetHashCode() => HashCode.Combine(Modifiers, VirtualKey);
}

public sealed class ShelfItem
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public ShelfItemKind Kind { get; init; }
    public string? FilePath { get; set; }
    public string? SuggestedName { get; set; }
    public string? WebUrl { get; set; }
    public string? PlainText { get; set; }
    public DateTime AddedAt { get; init; } = DateTime.Now;
    public bool IsMissing { get; set; }

    public bool HasValidFile =>
        !IsMissing &&
        !string.IsNullOrEmpty(FilePath) &&
        (File.Exists(FilePath) || Directory.Exists(FilePath));

    public bool IsImage
    {
        get
        {
            if (!HasValidFile || FilePath is null || Directory.Exists(FilePath)) return false;
            var ext = Path.GetExtension(FilePath).ToLowerInvariant();
            return ext is ".png" or ".jpg" or ".jpeg" or ".bmp" or ".gif" or ".webp" or ".tif" or ".tiff";
        }
    }

    public string DisplayName => Kind switch
    {
        ShelfItemKind.LocalFile => Path.GetFileName(FilePath ?? "") is { Length: > 0 } n ? n : (FilePath ?? "文件"),
        ShelfItemKind.CachedFile => !string.IsNullOrWhiteSpace(SuggestedName) ? SuggestedName! : Path.GetFileName(FilePath ?? "临时文件"),
        ShelfItemKind.WebUrl => !string.IsNullOrWhiteSpace(SuggestedName) ? SuggestedName! : (WebUrl ?? "网页链接"),
        ShelfItemKind.PlainText => FirstLine(PlainText ?? ""),
        _ => "未知项目"
    };

    public string Subtitle
    {
        get
        {
            if (IsMissing) return "原文件已移动或删除";
            return Kind switch
            {
                ShelfItemKind.LocalFile => DescribeFile(FilePath, null),
                ShelfItemKind.CachedFile => DescribeFile(FilePath, "临时缓存"),
                ShelfItemKind.WebUrl => WebUrl ?? "",
                ShelfItemKind.PlainText => $"纯文本 · {(PlainText?.Length ?? 0)} 字符",
                _ => ""
            };
        }
    }

    public string DedupKey => Kind switch
    {
        ShelfItemKind.LocalFile => $"file:{Path.GetFullPath(FilePath ?? "").ToLowerInvariant()}",
        ShelfItemKind.CachedFile => $"cache:{Path.GetFullPath(FilePath ?? "").ToLowerInvariant()}",
        ShelfItemKind.WebUrl => $"url:{WebUrl}",
        ShelfItemKind.PlainText => $"text:{PlainText}",
        _ => Id.ToString()
    };

    private static string FirstLine(string text)
    {
        var line = text.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries).FirstOrDefault()?.Trim() ?? "";
        if (string.IsNullOrEmpty(line)) return "纯文本片段";
        return line.Length > 52 ? line[..52] + "…" : line;
    }

    private static string DescribeFile(string? path, string? prefix)
    {
        if (string.IsNullOrEmpty(path)) return "原文件已移动或删除";
        if (Directory.Exists(path))
            return prefix is null ? "文件夹" : $"{prefix} · 文件夹";
        if (!File.Exists(path))
            return "原文件已移动或删除";

        try
        {
            var info = new FileInfo(path);
            var ext = info.Extension.TrimStart('.').ToUpperInvariant();
            var sizeStr = FormatSize(info.Length);
            var desc = string.IsNullOrEmpty(ext) ? sizeStr : $"{ext} · {sizeStr}";
            return prefix is null ? desc : $"{prefix} · {desc}";
        }
        catch
        {
            return prefix ?? "文件";
        }
    }

    private static string FormatSize(long bytes)
    {
        string[] units = ["B", "KB", "MB", "GB"];
        double value = bytes;
        int idx = 0;
        while (value >= 1024 && idx < units.Length - 1)
        {
            value /= 1024;
            idx++;
        }
        return idx == 0 ? $"{bytes} B" : $"{value:0.#} {units[idx]}";
    }
}

public sealed class ShelfGroup
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public List<ShelfItem> Items { get; } = [];
    public bool IsExpanded { get; set; }

    public bool IsStack => Items.Count > 1;
    public bool HasValidItems => Items.Any(i => !i.IsMissing);

    public string Title => Items.Count == 1 ? Items[0].DisplayName : $"{Items.Count} 个项目";
    public string Subtitle => Items.Count == 1
        ? Items[0].Subtitle
        : $"{Items[0].DisplayName} 等 {Items.Count} 项";
}
