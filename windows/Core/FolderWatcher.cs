using System.IO;
using System.Windows.Threading;

namespace FileShelf.Core;

public sealed class FolderWatcher : IDisposable
{
    private static readonly HashSet<string> IgnoredExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".crdownload", ".download", ".part", ".tmp", ".partial", ".opdownload"
    };

    private readonly Dispatcher _dispatcher;
    private readonly Dictionary<string, FileSystemWatcher> _watchers = new(StringComparer.OrdinalIgnoreCase);

    public event Action<List<string>>? NewFilesDetected;

    public FolderWatcher(Dispatcher dispatcher)
    {
        _dispatcher = dispatcher;
    }

    public void UpdateWatchedPaths(IEnumerable<string> paths)
    {
        var target = new HashSet<string>(paths.Where(Directory.Exists), StringComparer.OrdinalIgnoreCase);
        foreach (var existing in _watchers.Keys.ToList())
        {
            if (!target.Contains(existing))
                StopWatching(existing);
        }
        foreach (var path in target)
        {
            if (!_watchers.ContainsKey(path))
                StartWatching(path);
        }
    }

    public void StopAll()
    {
        foreach (var w in _watchers.Values)
        {
            w.EnableRaisingEvents = false;
            w.Dispose();
        }
        _watchers.Clear();
    }

    public void Dispose() => StopAll();

    private void StartWatching(string path)
    {
        try
        {
            var watcher = new FileSystemWatcher(path)
            {
                IncludeSubdirectories = false,
                NotifyFilter = NotifyFilters.FileName | NotifyFilters.CreationTime
            };
            watcher.Created += (_, e) => HandleCandidate(e.FullPath);
            watcher.Renamed += (_, e) => HandleCandidate(e.FullPath);
            watcher.EnableRaisingEvents = true;
            _watchers[path] = watcher;
        }
        catch { }
    }

    private void StopWatching(string path)
    {
        if (_watchers.Remove(path, out var w))
        {
            w.EnableRaisingEvents = false;
            w.Dispose();
        }
    }

    private void HandleCandidate(string fullPath)
    {
        var name = Path.GetFileName(fullPath);
        if (string.IsNullOrEmpty(name) || name.StartsWith('.')) return;
        var ext = Path.GetExtension(fullPath);
        if (IgnoredExtensions.Contains(ext)) return;

        // Brief settle delay so downloads finish writing.
        _ = Task.Delay(650).ContinueWith(_ =>
        {
            if (!File.Exists(fullPath)) return;
            _dispatcher.BeginInvoke(() => NewFilesDetected?.Invoke([fullPath]));
        });
    }
}
