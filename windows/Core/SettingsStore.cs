using System.IO;
using System.Text.Json;
using Microsoft.Win32;

namespace FileShelf.Core;

public sealed class SettingsData
{
    public bool ShiftTriggerEnabled { get; set; } = true;
    public bool ShakeEnabled { get; set; } = true;
    public double ShakeMinSegmentPx { get; set; } = 18.0;
    public double ShakeWindowMs { get; set; } = 360.0;
    public int ShakeRequiredReversals { get; set; } = 3;

    public bool EdgeTriggerEnabled { get; set; } = true;
    public double EdgeDwellMs { get; set; } = 150.0;
    public double EdgeThresholdPx { get; set; } = 8.0;

    public bool RemoveAfterDragOut { get; set; } = true;
    public bool AutoHideWhenEmpty { get; set; } = true;
    public ShelfMaterialStyle MaterialStyle { get; set; } = ShelfMaterialStyle.CrispGlass;

    public ScreenshotMode LastScreenshotMode { get; set; } = ScreenshotMode.Area;
    public bool CopyScreenshotToClipboard { get; set; } = true;

    public HotKeyBinding ScreenshotHotKey { get; set; } = HotKeyBinding.DefaultScreenshot;
    public HotKeyBinding ToggleShelfHotKey { get; set; } = HotKeyBinding.DefaultToggleShelf;
    public HotKeyBinding ClipboardHotKey { get; set; } = HotKeyBinding.DefaultClipboard;

    public bool WatchDownloads { get; set; } = false;
    public bool WatchDesktop { get; set; } = false;
    public List<string> CustomWatchedFolders { get; set; } = [];
    public long LastUpdateCheckUnix { get; set; } = 0;
}

public sealed class SettingsStore
{
    private const string RunRegistryPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunValueName = "FileShelf";

    private static readonly string SettingsPath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "FileShelf",
        "settings.json");

    public SettingsData Data { get; private set; } = new();

    public event Action? Changed;
    public event Action? HotKeysChanged;
    public event Action? WatchedFoldersChanged;

    public SettingsStore()
    {
        Load();
    }

    public bool LaunchAtLogin
    {
        get
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(RunRegistryPath, false);
                return key?.GetValue(RunValueName) is string s && !string.IsNullOrWhiteSpace(s);
            }
            catch
            {
                return false;
            }
        }
        set
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(RunRegistryPath, true);
                if (key is null) return;
                if (value)
                {
                    var exePath = Environment.ProcessPath;
                    if (!string.IsNullOrEmpty(exePath))
                        key.SetValue(RunValueName, $"\"{exePath}\"");
                }
                else
                {
                    key.DeleteValue(RunValueName, false);
                }
            }
            catch { }
        }
    }

    public List<string> ActiveWatchedFolders
    {
        get
        {
            var list = new List<string>();
            if (Data.WatchDownloads)
            {
                var dl = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
                if (Directory.Exists(dl)) list.Add(dl);
            }
            if (Data.WatchDesktop)
            {
                var desk = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
                if (Directory.Exists(desk)) list.Add(desk);
            }
            list.AddRange(Data.CustomWatchedFolders.Where(Directory.Exists));
            return list.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        }
    }

    public void Save(bool hotKeysChanged = false, bool foldersChanged = false)
    {
        try
        {
            var dir = Path.GetDirectoryName(SettingsPath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var json = JsonSerializer.Serialize(Data, new JsonSerializerOptions { WriteIndented = true });
            File.WriteAllText(SettingsPath, json);
        }
        catch { }

        Changed?.Invoke();
        if (hotKeysChanged) HotKeysChanged?.Invoke();
        if (foldersChanged) WatchedFoldersChanged?.Invoke();
    }

    public void ResetToDefaults()
    {
        Data = new SettingsData();
        Save(hotKeysChanged: true, foldersChanged: true);
    }

    private void Load()
    {
        try
        {
            if (!File.Exists(SettingsPath)) return;
            var json = File.ReadAllText(SettingsPath);
            var loaded = JsonSerializer.Deserialize<SettingsData>(json);
            if (loaded is not null) Data = loaded;
        }
        catch
        {
            Data = new SettingsData();
        }
    }
}
