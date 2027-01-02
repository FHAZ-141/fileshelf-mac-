using System.Drawing;
using System.IO;
using System.Windows;
using System.Windows.Forms;
using System.Windows.Media.Imaging;
using FileShelf.Core;
using FileShelf.UI;

namespace FileShelf;

public partial class App : System.Windows.Application
{
    private Mutex? _singleInstanceMutex;
    private NotifyIcon? _trayIcon;
    private readonly SettingsStore _settings = new();
    private readonly ShelfStore _store = new();
    private readonly HotKeyManager _hotKeys = new();
    private readonly UpdateChecker _updateChecker = new();
    private ShakeDetector? _shakeDetector;
    private FolderWatcher? _folderWatcher;
    private ShelfWindow? _shelfWindow;
    private ScreenshotOverlayWindow? _activeScreenshotOverlay;
    private SettingsWindow? _settingsWindow;
    private readonly List<FloatingImageWindow> _pinnedImages = [];

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        _singleInstanceMutex = new Mutex(true, "Local\\FileShelf_Windows_SingleInstance", out bool createdNew);
        if (!createdNew)
        {
            Shutdown();
            return;
        }

        ShelfStore.CleanupCacheDirectory();

        _shelfWindow = new ShelfWindow(
            _store,
            onPinImage: PinImage,
            onAnnotateImage: OpenAnnotator,
            onCaptureScreenshot: StartScreenshotSession,
            onOpenSettings: OpenSettings,
            onCheckUpdates: () => _ = _updateChecker.CheckForUpdatesAsync(_settings, interactive: true),
            onQuit: QuitApp);

        _shelfWindow.GlobalEscapeNeededChanged += needed =>
            _hotKeys.SetTemporaryEscapeEnabled(needed, () => _shelfWindow?.HideShelf());

        _shakeDetector = new ShakeDetector(Dispatcher);
        _shakeDetector.Triggered += _ =>
        {
            if (_shelfWindow is null) return;
            if (!_shelfWindow.IsVisible || _store.IsEmpty)
                _shelfWindow.ShowNearCursor(triggeredByDrag: true);
            else
                _shelfWindow.Activate();
        };
        _shakeDetector.TriggeredDragEnded += () => _shelfWindow?.HandleTriggeredDragEnded();

        _folderWatcher = new FolderWatcher(Dispatcher);
        _folderWatcher.NewFilesDetected += files =>
        {
            if (_store.AddLocalFiles(files) > 0)
                _shelfWindow?.ShowNearTray();
        };

        _settings.Changed += SyncSettings;
        _settings.HotKeysChanged += RegisterAllHotKeys;
        _settings.WatchedFoldersChanged += () => _folderWatcher.UpdateWatchedPaths(_settings.ActiveWatchedFolders);

        _store.ItemCountChanged += UpdateTrayTooltip;

        SetupTrayIcon();
        SyncSettings();
        RegisterAllHotKeys();
        _folderWatcher.UpdateWatchedPaths(_settings.ActiveWatchedFolders);
        _shakeDetector.Start();

        // Silent background update check (once per 24h)
        _ = Task.Delay(8000).ContinueWith(_ =>
            Dispatcher.BeginInvoke(() => _ = _updateChecker.CheckForUpdatesAsync(_settings, interactive: false)));
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _shakeDetector?.Dispose();
        _folderWatcher?.Dispose();
        _hotKeys.Dispose();
        foreach (var p in _pinnedImages.ToList()) p.Close();
        _trayIcon?.Dispose();
        _store.ClearAll(recordInHistory: false);
        ShelfStore.CleanupCacheDirectory();
        _singleInstanceMutex?.ReleaseMutex();
        _singleInstanceMutex?.Dispose();
        base.OnExit(e);
    }

    private void SetupTrayIcon()
    {
        var menu = new ContextMenuStrip();
        menu.Items.Add("显示 / 隐藏暂存架", null, (_, _) => _shelfWindow?.ToggleNearTray());
        menu.Items.Add("快捷截屏入架", null, (_, _) => StartScreenshotSession());
        menu.Items.Add("从剪贴板一键入架", null, (_, _) => ImportFromClipboard());
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("偏好设置…", null, (_, _) => OpenSettings());
        menu.Items.Add("检查更新…", null, (_, _) => _ = _updateChecker.CheckForUpdatesAsync(_settings, interactive: true));
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("退出 FileShelf", null, (_, _) => QuitApp());

        _trayIcon = new NotifyIcon
        {
            Icon = CreateTrayIcon(),
            Visible = true,
            Text = "FileShelf · 左键切换 / 右键菜单",
            ContextMenuStrip = menu
        };
        _trayIcon.MouseClick += (_, e) =>
        {
            if (e.Button == MouseButtons.Left)
                _shelfWindow?.ToggleNearTray();
        };
    }

    private void UpdateTrayTooltip(int count)
    {
        if (_trayIcon is null) return;
        _trayIcon.Text = count > 0
            ? $"FileShelf ({count} 项暂存) · 左键切换"
            : "FileShelf · 左键切换 / 右键菜单";
    }

    private void SyncSettings()
    {
        var d = _settings.Data;
        _shakeDetector?.ApplySettings(d);
        _store.RemoveAfterDragOut = d.RemoveAfterDragOut;
        _store.CustomActions = d.CustomActions;
        if (_shelfWindow is not null)
        {
            _shelfWindow.AutoHideWhenEmpty = d.AutoHideWhenEmpty;
            _shelfWindow.SetMaterialStyle(d.MaterialStyle, d.GlassOpacity);
        }
    }

    private void RegisterAllHotKeys()
    {
        var d = _settings.Data;
        _hotKeys.Register(new Dictionary<HotKeyAction, HotKeyBinding>
        {
            [HotKeyAction.ToggleShelf] = d.ToggleShelfHotKey,
            [HotKeyAction.Screenshot] = d.ScreenshotHotKey,
            [HotKeyAction.ImportClipboard] = d.ClipboardHotKey
        }, action =>
        {
            switch (action)
            {
                case HotKeyAction.ToggleShelf:
                    _shelfWindow?.ToggleNearCursor();
                    break;
                case HotKeyAction.Screenshot:
                    StartScreenshotSession();
                    break;
                case HotKeyAction.ImportClipboard:
                    ImportFromClipboard();
                    break;
            }
        });
    }

    private void StartScreenshotSession()
    {
        if (_activeScreenshotOverlay is not null)
        {
            _activeScreenshotOverlay.Close();
            _activeScreenshotOverlay = null;
            return;
        }

        _shelfWindow?.HideShelf();

        var overlay = new ScreenshotOverlayWindow(
            _settings.Data.LastScreenshotMode,
            onModeChanged: mode => { _settings.Data.LastScreenshotMode = mode; _settings.Save(); },
            onCompleted: bmp =>
            {
                _activeScreenshotOverlay = null;
                if (bmp is null) return;
                using (bmp)
                {
                    var dir = ShelfStore.EnsureCacheDirectory();
                    var stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss");
                    var shortId = Guid.NewGuid().ToString("N")[..4];
                    var dest = Path.Combine(dir, $"Screenshot-{stamp}-{shortId}.png");
                    bmp.Save(dest, System.Drawing.Imaging.ImageFormat.Png);

                    if (_settings.Data.CopyScreenshotToClipboard)
                    {
                        try
                        {
                            var bi = new BitmapImage();
                            bi.BeginInit();
                            bi.CacheOption = BitmapCacheOption.OnLoad;
                            bi.UriSource = new Uri(dest);
                            bi.EndInit();
                            bi.Freeze();
                            System.Windows.Clipboard.SetImage(bi);
                        }
                        catch { }
                    }

                    _store.AddCachedFile(dest, $"Screenshot-{stamp}.png");
                    _shelfWindow?.ShowNearTray();
                }
            });

        _activeScreenshotOverlay = overlay;
        overlay.Show();
        overlay.Activate();
    }

    private void PinImage(string path)
    {
        if (!File.Exists(path)) return;
        var win = new FloatingImageWindow(path, (url, pngBytes) =>
        {
            if (File.Exists(url))
                FileActions.RecognizeTextFromFiles([url], _store);
            else
                FileActions.RecognizeTextFromPngBytes(pngBytes, _store);
            _shelfWindow?.ShowNearTray();
        });
        win.Closed += (_, _) => _pinnedImages.Remove(win);
        _pinnedImages.Add(win);
        win.ShowNearCursor();
    }

    private void OpenAnnotator(string path)
    {
        if (!File.Exists(path)) return;
        var win = new ImageAnnotatorWindow(path, (savedPath, displayName) =>
        {
            _store.AddCachedFile(savedPath, displayName);
            _shelfWindow?.ShowNearTray();
        });
        win.Show();
        win.Activate();
    }

    private void ImportFromClipboard()
    {
        int added = _store.ImportFromClipboard();
        if (added > 0 || _shelfWindow?.IsVisible == false)
            _shelfWindow?.ShowNearTray();
    }

    private void OpenSettings()
    {
        if (_settingsWindow is { IsVisible: true })
        {
            _settingsWindow.Activate();
            return;
        }
        _settingsWindow = new SettingsWindow(_settings, () => _ = _updateChecker.CheckForUpdatesAsync(_settings, interactive: true));
        _settingsWindow.Show();
        _settingsWindow.Activate();
    }

    private void QuitApp() => Shutdown();

    private static Icon CreateTrayIcon()
    {
        using var bmp = new Bitmap(32, 32);
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
            using var bg = new SolidBrush(Color.FromArgb(42, 132, 246));
            g.FillEllipse(bg, 2, 2, 28, 28);
            using var pen = new Pen(Color.White, 2.5f);
            g.DrawRectangle(pen, 9, 15, 14, 9);
            g.DrawLine(pen, 16, 7, 16, 17);
            g.DrawLine(pen, 12, 13, 16, 17);
            g.DrawLine(pen, 20, 13, 16, 17);
        }
        return Icon.FromHandle(bmp.GetHicon());
    }
}
