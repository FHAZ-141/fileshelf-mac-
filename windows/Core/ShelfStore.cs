using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using FileShelf.Native;

namespace FileShelf.Core;

public sealed class ShelfStore
{
    public static string CacheDirectory => Path.Combine(Path.GetTempPath(), "FileShelfCache");

    public List<ShelfGroup> Groups { get; } = [];
    public List<ShelfItem> RecentHistory { get; } = [];

    public bool RemoveAfterDragOut { get; set; } = true;
    public bool IsPinned { get; set; }
    public bool IsDockedToEdge { get; set; }
    public List<CustomAction> CustomActions { get; set; } = [];

    private readonly Dictionary<Guid, ImageSource> _thumbnails = [];
    private readonly LinkedList<Guid> _thumbOrder = [];
    private readonly HashSet<string> _pendingCleanupPaths = new(StringComparer.OrdinalIgnoreCase);
    private const int MaxThumbnails = 64;
    private const int MaxHistory = 10;

    public event Action? Changed;
    public event Action<int>? ItemCountChanged;

    public bool IsEmpty => Groups.Count == 0;
    public int TotalItemCount => Groups.Sum(g => g.Items.Count);
    public List<ShelfItem> AllItems => Groups.SelectMany(g => g.Items).ToList();

    public static string EnsureCacheDirectory()
    {
        Directory.CreateDirectory(CacheDirectory);
        return CacheDirectory;
    }

    public static void CleanupCacheDirectory()
    {
        try
        {
            if (Directory.Exists(CacheDirectory))
                Directory.Delete(CacheDirectory, recursive: true);
        }
        catch { }
    }

    public int AddLocalFiles(IEnumerable<string> paths)
    {
        var existingKeys = AllDedupKeys();
        var newItems = new List<ShelfItem>();

        foreach (var raw in paths)
        {
            if (string.IsNullOrWhiteSpace(raw)) continue;
            string fullPath;
            try { fullPath = Path.GetFullPath(raw); }
            catch { continue; }

            bool exists = File.Exists(fullPath) || Directory.Exists(fullPath);
            var item = new ShelfItem
            {
                Kind = ShelfItemKind.LocalFile,
                FilePath = fullPath,
                IsMissing = !exists
            };

            if (existingKeys.Add(item.DedupKey))
                newItems.Add(item);
        }

        if (newItems.Count == 0) return 0;
        InsertGroup(newItems);
        return newItems.Count;
    }

    public bool AddCachedFile(string filePath, string? suggestedName = null, Guid? batchGroupId = null)
    {
        string fullPath;
        try { fullPath = Path.GetFullPath(filePath); }
        catch { return false; }

        var item = new ShelfItem
        {
            Kind = ShelfItemKind.CachedFile,
            FilePath = fullPath,
            SuggestedName = string.IsNullOrWhiteSpace(suggestedName) ? Path.GetFileName(fullPath) : suggestedName,
            IsMissing = !File.Exists(fullPath)
        };

        if (AllDedupKeys().Contains(item.DedupKey)) return false;

        if (batchGroupId.HasValue)
        {
            var group = Groups.FirstOrDefault(g => g.Id == batchGroupId.Value);
            if (group is not null)
            {
                group.Items.Add(item);
                NotifyChanged();
                return true;
            }
        }

        InsertGroup([item], batchGroupId);
        return true;
    }

    public bool AddCachedImage(BitmapSource image, string prefix = "Image")
    {
        try
        {
            var dir = EnsureCacheDirectory();
            var stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss");
            var shortId = Guid.NewGuid().ToString("N")[..4];
            var dest = Path.Combine(dir, $"{prefix}-{stamp}-{shortId}.png");
            using (var fs = new FileStream(dest, FileMode.Create, FileAccess.Write))
            {
                var encoder = new PngBitmapEncoder();
                encoder.Frames.Add(BitmapFrame.Create(image));
                encoder.Save(fs);
            }
            return AddCachedFile(dest, $"{prefix}-{stamp}.png");
        }
        catch
        {
            return false;
        }
    }

    public bool AddWebUrl(string url, string? title = null)
    {
        if (string.IsNullOrWhiteSpace(url)) return false;
        var item = new ShelfItem
        {
            Kind = ShelfItemKind.WebUrl,
            WebUrl = url.Trim(),
            SuggestedName = title
        };
        if (AllDedupKeys().Contains(item.DedupKey)) return false;
        InsertGroup([item]);
        return true;
    }

    public bool AddPlainText(string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return false;
        var item = new ShelfItem
        {
            Kind = ShelfItemKind.PlainText,
            PlainText = text
        };
        if (AllDedupKeys().Contains(item.DedupKey)) return false;
        InsertGroup([item]);
        return true;
    }

    public int ImportFromDataObject(System.Windows.IDataObject data)
    {
        try
        {
            if (data.GetDataPresent(System.Windows.DataFormats.FileDrop) &&
                data.GetData(System.Windows.DataFormats.FileDrop) is string[] files &&
                files.Length > 0)
            {
                return AddLocalFiles(files);
            }

            if (data.GetDataPresent(System.Windows.DataFormats.Bitmap) &&
                data.GetData(System.Windows.DataFormats.Bitmap) is BitmapSource bmp)
            {
                return AddCachedImage(bmp, "Image") ? 1 : 0;
            }

            if (data.GetDataPresent(System.Windows.DataFormats.UnicodeText) &&
                data.GetData(System.Windows.DataFormats.UnicodeText) is string text &&
                !string.IsNullOrWhiteSpace(text))
            {
                var trimmed = text.Trim();
                if (Uri.TryCreate(trimmed, UriKind.Absolute, out var uri) &&
                    (uri.Scheme == Uri.UriSchemeHttp || uri.Scheme == Uri.UriSchemeHttps) &&
                    !trimmed.Any(char.IsWhiteSpace))
                {
                    return AddWebUrl(trimmed) ? 1 : 0;
                }
                return AddPlainText(text) ? 1 : 0;
            }
        }
        catch { }
        return 0;
    }

    public int ImportFromClipboard()
    {
        try
        {
            if (System.Windows.Clipboard.ContainsFileDropList())
            {
                var files = System.Windows.Clipboard.GetFileDropList().Cast<string>().ToArray();
                if (files.Length > 0) return AddLocalFiles(files);
            }

            if (System.Windows.Clipboard.ContainsImage())
            {
                var img = System.Windows.Clipboard.GetImage();
                if (img is not null) return AddCachedImage(img, "Clipboard") ? 1 : 0;
            }

            if (System.Windows.Clipboard.ContainsText())
            {
                var text = System.Windows.Clipboard.GetText();
                if (!string.IsNullOrWhiteSpace(text))
                {
                    var trimmed = text.Trim();
                    if (Uri.TryCreate(trimmed, UriKind.Absolute, out var uri) &&
                        (uri.Scheme == Uri.UriSchemeHttp || uri.Scheme == Uri.UriSchemeHttps) &&
                        !trimmed.Any(char.IsWhiteSpace))
                    {
                        return AddWebUrl(trimmed) ? 1 : 0;
                    }
                    return AddPlainText(text) ? 1 : 0;
                }
            }
        }
        catch { }
        return 0;
    }

    public void ToggleExpanded(Guid groupId)
    {
        var g = Groups.FirstOrDefault(x => x.Id == groupId);
        if (g is null || !g.IsStack) return;
        g.IsExpanded = !g.IsExpanded;
        Changed?.Invoke();
    }

    public void RemoveGroup(Guid groupId)
    {
        var g = Groups.FirstOrDefault(x => x.Id == groupId);
        if (g is null) return;
        RemoveItems(g.Items.Select(i => i.Id).ToHashSet(), deferFileDeletion: false);
    }

    public void RemoveItem(Guid itemId)
    {
        RemoveItems([itemId], deferFileDeletion: false);
    }

    public void RemoveItems(HashSet<Guid> ids, bool deferFileDeletion = false, bool recordInHistory = true)
    {
        if (ids.Count == 0) return;

        var removed = new List<ShelfItem>();
        foreach (var group in Groups)
        {
            var hits = group.Items.Where(i => ids.Contains(i.Id)).ToList();
            removed.AddRange(hits);
            group.Items.RemoveAll(i => ids.Contains(i.Id));
            if (group.Items.Count <= 1) group.IsExpanded = false;
        }

        Groups.RemoveAll(g => g.Items.Count == 0);

        foreach (var item in removed)
        {
            _thumbnails.Remove(item.Id);
            _thumbOrder.Remove(item.Id);

            if (recordInHistory && !item.IsMissing)
            {
                AppendToHistory(item);
            }
            else if (item.Kind == ShelfItemKind.CachedFile && !string.IsNullOrEmpty(item.FilePath))
            {
                if (deferFileDeletion)
                    ScheduleDeferredDeletion(item.FilePath);
                else
                    TryDeleteFile(item.FilePath);
            }
        }

        NotifyChanged();
    }

    public void ClearAll(bool recordInHistory = true)
    {
        var allIds = Groups.SelectMany(g => g.Items).Select(i => i.Id).ToHashSet();
        RemoveItems(allIds, deferFileDeletion: false, recordInHistory: recordInHistory);
        if (!recordInHistory)
        {
            ClearHistory(immediate: true);
            foreach (var p in _pendingCleanupPaths.ToList()) TryDeleteFile(p);
            _pendingCleanupPaths.Clear();
            CleanupCacheDirectory();
        }
    }

    public void RestoreFromHistory(Guid id)
    {
        var idx = RecentHistory.FindIndex(i => i.Id == id);
        if (idx < 0) return;
        var item = RecentHistory[idx];
        RecentHistory.RemoveAt(idx);
        if (!string.IsNullOrEmpty(item.FilePath))
        {
            _pendingCleanupPaths.Remove(item.FilePath);
            item.IsMissing = !(File.Exists(item.FilePath) || Directory.Exists(item.FilePath));
        }
        if (AllDedupKeys().Contains(item.DedupKey)) return;
        InsertGroup([item]);
    }

    public void ClearHistory(bool immediate = false)
    {
        foreach (var item in RecentHistory)
        {
            if (item.Kind == ShelfItemKind.CachedFile && !string.IsNullOrEmpty(item.FilePath))
            {
                if (immediate)
                    TryDeleteFile(item.FilePath);
                else
                    ScheduleDeferredDeletion(item.FilePath);
            }
        }
        RecentHistory.Clear();
        Changed?.Invoke();
    }

    public bool RenameItem(Guid id, string newFileName)
    {
        foreach (var group in Groups)
        {
            var item = group.Items.FirstOrDefault(i => i.Id == id);
            if (item is null || string.IsNullOrEmpty(item.FilePath)) continue;

            var oldPath = item.FilePath;
            var dir = Path.GetDirectoryName(oldPath);
            if (string.IsNullOrEmpty(dir)) return false;

            var newPath = Path.Combine(dir, newFileName);
            if (string.Equals(oldPath, newPath, StringComparison.OrdinalIgnoreCase)) return true;

            try
            {
                if (Directory.Exists(oldPath))
                    Directory.Move(oldPath, newPath);
                else
                    File.Move(oldPath, newPath);

                item.FilePath = newPath;
                if (item.Kind == ShelfItemKind.CachedFile)
                    item.SuggestedName = newFileName;
                item.IsMissing = false;
                _thumbnails.Remove(item.Id);
                Changed?.Invoke();
                return true;
            }
            catch
            {
                return false;
            }
        }
        return false;
    }

    public void RefreshAvailability()
    {
        bool dirty = false;
        foreach (var item in AllItems)
        {
            if (string.IsNullOrEmpty(item.FilePath)) continue;
            bool missing = !(File.Exists(item.FilePath) || Directory.Exists(item.FilePath));
            if (item.IsMissing != missing)
            {
                item.IsMissing = missing;
                dirty = true;
            }
        }
        if (dirty) Changed?.Invoke();
    }

    public ImageSource? GetThumbnail(ShelfItem item)
    {
        if (_thumbnails.TryGetValue(item.Id, out var cached))
            return cached;

        ImageSource? created = null;
        if (item.IsImage && item.FilePath is not null)
        {
            try
            {
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.DecodePixelWidth = 96;
                bmp.UriSource = new Uri(item.FilePath, UriKind.Absolute);
                bmp.EndInit();
                bmp.Freeze();
                created = bmp;
            }
            catch { }
        }

        if (created is null && !string.IsNullOrEmpty(item.FilePath))
        {
            created = LoadShellIcon(item.FilePath);
        }

        if (created is not null)
        {
            _thumbnails[item.Id] = created;
            _thumbOrder.AddLast(item.Id);
            while (_thumbOrder.Count > MaxThumbnails)
            {
                var oldest = _thumbOrder.First!.Value;
                _thumbOrder.RemoveFirst();
                _thumbnails.Remove(oldest);
            }
        }
        return created;
    }

    private static ImageSource? LoadShellIcon(string path)
    {
        try
        {
            var shfi = new Win32.SHFILEINFO();
            uint flags = Win32.SHGFI_ICON | Win32.SHGFI_LARGEICON;
            if (!File.Exists(path) && !Directory.Exists(path))
                flags |= Win32.SHGFI_USEFILEATTRIBUTES;

            var res = Win32.SHGetFileInfo(path, Win32.FILE_ATTRIBUTE_NORMAL, ref shfi, (uint)Marshal.SizeOf<Win32.SHFILEINFO>(), flags);
            if (res == IntPtr.Zero || shfi.hIcon == IntPtr.Zero) return null;

            try
            {
                var img = Imaging.CreateBitmapSourceFromHIcon(
                    shfi.hIcon,
                    Int32Rect.Empty,
                    BitmapSizeOptions.FromWidthAndHeight(48, 48));
                img.Freeze();
                return img;
            }
            finally
            {
                Win32.DestroyIcon(shfi.hIcon);
            }
        }
        catch
        {
            return null;
        }
    }

    private void InsertGroup(List<ShelfItem> items, Guid? id = null)
    {
        var group = new ShelfGroup { Id = id ?? Guid.NewGuid() };
        group.Items.AddRange(items);
        Groups.Insert(0, group);
        NotifyChanged();
    }

    private void AppendToHistory(ShelfItem item)
    {
        RecentHistory.RemoveAll(x => x.DedupKey == item.DedupKey);
        RecentHistory.Insert(0, item);
        while (RecentHistory.Count > MaxHistory)
        {
            var evicted = RecentHistory[^1];
            RecentHistory.RemoveAt(RecentHistory.Count - 1);
            if (evicted.Kind == ShelfItemKind.CachedFile && !string.IsNullOrEmpty(evicted.FilePath))
                ScheduleDeferredDeletion(evicted.FilePath);
        }
    }

    private void ScheduleDeferredDeletion(string path)
    {
        _pendingCleanupPaths.Add(path);
        _ = Task.Delay(TimeSpan.FromSeconds(30)).ContinueWith(_ =>
        {
            System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
            {
                if (_pendingCleanupPaths.Remove(path))
                    TryDeleteFile(path);
            });
        });
    }

    private static void TryDeleteFile(string path)
    {
        try
        {
            if (File.Exists(path)) File.Delete(path);
        }
        catch { }
    }

    private HashSet<string> AllDedupKeys() =>
        Groups.SelectMany(g => g.Items).Select(i => i.DedupKey).ToHashSet();

    private void NotifyChanged()
    {
        ItemCountChanged?.Invoke(TotalItemCount);
        Changed?.Invoke();
    }
}
