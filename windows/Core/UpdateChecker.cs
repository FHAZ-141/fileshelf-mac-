using System.Diagnostics;
using System.Net.Http;
using System.Reflection;
using System.Text.Json;
using System.Windows;

namespace FileShelf.Core;

public sealed class UpdateChecker
{
    public const string RepoSlug = "FHAZ-141/fileshelf-mac-";
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(12) };

    public static string CurrentVersion
    {
        get
        {
            var v = Assembly.GetExecutingAssembly().GetName().Version;
            return v is null ? "0.4.2" : $"{v.Major}.{v.Minor}.{v.Build}";
        }
    }

    public async Task CheckForUpdatesAsync(SettingsStore settings, bool interactive)
    {
        long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        if (!interactive)
        {
            if (now - settings.Data.LastUpdateCheckUnix < 86_400) return;
            settings.Data.LastUpdateCheckUnix = now;
            settings.Save();
        }

        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, $"https://api.github.com/repos/{RepoSlug}/releases/latest");
            req.Headers.Add("Accept", "application/vnd.github+json");
            req.Headers.Add("User-Agent", $"FileShelf-Windows/{CurrentVersion}");

            using var resp = await Http.SendAsync(req);
            resp.EnsureSuccessStatusCode();
            var json = await resp.Content.ReadAsStringAsync();

            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            var tag = root.GetProperty("tag_name").GetString() ?? "";
            var htmlUrl = root.GetProperty("html_url").GetString() ?? $"https://github.com/{RepoSlug}/releases";
            var latestVersion = tag.TrimStart('v', 'V');

            string? winDownloadUrl = null;
            if (root.TryGetProperty("assets", out var assets) && assets.ValueKind == JsonValueKind.Array)
            {
                foreach (var a in assets.EnumerateArray())
                {
                    var name = a.GetProperty("name").GetString() ?? "";
                    if (name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) ||
                        name.Contains("windows", StringComparison.OrdinalIgnoreCase))
                    {
                        winDownloadUrl = a.GetProperty("browser_download_url").GetString();
                        break;
                    }
                }
            }

            if (IsNewer(latestVersion, CurrentVersion))
            {
                var res = System.Windows.MessageBox.Show(
                    $"发现新版本 FileShelf v{latestVersion}（当前 v{CurrentVersion}）。\n是否前往下载更新？",
                    "FileShelf 更新",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Information);
                if (res == MessageBoxResult.Yes)
                {
                    Process.Start(new ProcessStartInfo(winDownloadUrl ?? htmlUrl) { UseShellExecute = true });
                }
            }
            else if (interactive)
            {
                System.Windows.MessageBox.Show(
                    $"当前 FileShelf v{CurrentVersion} 已是最新版本。",
                    "检查更新",
                    MessageBoxButton.OK,
                    MessageBoxImage.Information);
            }
        }
        catch (Exception ex)
        {
            if (interactive)
            {
                System.Windows.MessageBox.Show(
                    $"暂时无法连接到 GitHub Releases：\n{ex.Message}",
                    "检查更新失败",
                    MessageBoxButton.OK,
                    MessageBoxImage.Warning);
            }
        }
    }

    private static bool IsNewer(string latest, string current)
    {
        var l = latest.Split('.').Select(p => int.TryParse(p, out var n) ? n : 0).ToArray();
        var c = current.Split('.').Select(p => int.TryParse(p, out var n) ? n : 0).ToArray();
        int max = Math.Max(l.Length, c.Length);
        for (int i = 0; i < max; i++)
        {
            int lv = i < l.Length ? l[i] : 0;
            int cv = i < c.Length ? c[i] : 0;
            if (lv != cv) return lv > cv;
        }
        return false;
    }
}
