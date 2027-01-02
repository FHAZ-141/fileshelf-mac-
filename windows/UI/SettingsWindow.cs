using System.Windows;
using System.Windows.Controls;
using System.Windows.Forms;
using FileShelf.Core;

namespace FileShelf.UI;

public sealed class SettingsWindow : Window
{
    private readonly SettingsStore _settings;
    private readonly Action _onCheckUpdates;

    public SettingsWindow(SettingsStore settings, Action onCheckUpdates)
    {
        _settings = settings;
        _onCheckUpdates = onCheckUpdates;

        Title = "FileShelf 偏好设置";
        Width = 480;
        Height = 440;
        ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;

        var root = new DockPanel { Margin = new Thickness(12) };

        var footer = new DockPanel { Margin = new Thickness(0, 10, 0, 0) };
        var ver = new TextBlock
        {
            Text = $"FileShelf Windows v{UpdateChecker.CurrentVersion}",
            VerticalAlignment = VerticalAlignment.Center,
            Opacity = 0.65
        };
        DockPanel.SetDock(ver, Dock.Left);
        footer.Children.Add(ver);

        var rightBtns = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
        var upd = new System.Windows.Controls.Button { Content = "检查更新", Padding = new Thickness(10, 4, 10, 4), Margin = new Thickness(0, 0, 6, 0) };
        upd.Click += (_, _) => _onCheckUpdates();
        var reset = new System.Windows.Controls.Button { Content = "恢复默认", Padding = new Thickness(10, 4, 10, 4) };
        reset.Click += (_, _) => { _settings.ResetToDefaults(); Close(); };
        rightBtns.Children.Add(upd);
        rightBtns.Children.Add(reset);
        DockPanel.SetDock(rightBtns, Dock.Right);
        footer.Children.Add(rightBtns);

        DockPanel.SetDock(footer, Dock.Bottom);
        root.Children.Add(footer);

        var tabs = new System.Windows.Controls.TabControl();
        tabs.Items.Add(new TabItem { Header = "通用与外观", Content = BuildGeneralTab() });
        tabs.Items.Add(new TabItem { Header = "快捷键与截屏", Content = BuildHotKeysTab() });
        tabs.Items.Add(new TabItem { Header = "监控文件夹", Content = BuildFoldersTab() });
        root.Children.Add(tabs);

        Content = root;
    }

    private UIElement BuildGeneralTab()
    {
        var panel = new StackPanel { Margin = new Thickness(10) };

        var matRow = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 10) };
        matRow.Children.Add(new TextBlock { Text = "窗口材质：", VerticalAlignment = VerticalAlignment.Center, Width = 90 });
        var matCombo = new System.Windows.Controls.ComboBox { Width = 180 };
        matCombo.Items.Add("轻量亚克力 (Acrylic)");
        matCombo.Items.Add("极速透明 (零模糊)");
        matCombo.Items.Add("系统云母 (Mica)");
        matCombo.SelectedIndex = (int)_settings.Data.MaterialStyle;
        matCombo.SelectionChanged += (_, _) =>
        {
            if (matCombo.SelectedIndex >= 0)
            {
                _settings.Data.MaterialStyle = (ShelfMaterialStyle)matCombo.SelectedIndex;
                _settings.Save();
            }
        };
        matRow.Children.Add(matCombo);
        panel.Children.Add(matRow);

        panel.Children.Add(MakeCheck("开机自动启动 FileShelf", _settings.LaunchAtLogin, v => _settings.LaunchAtLogin = v));
        panel.Children.Add(MakeCheck("拖出成功后自动移除卡片", _settings.Data.RemoveAfterDragOut, v => { _settings.Data.RemoveAfterDragOut = v; _settings.Save(); }));
        panel.Children.Add(MakeCheck("文件处理完变空后自动隐藏架子", _settings.Data.AutoHideWhenEmpty, v => { _settings.Data.AutoHideWhenEmpty = v; _settings.Save(); }));

        panel.Children.Add(new Separator { Margin = new Thickness(0, 8, 0, 8) });
        panel.Children.Add(MakeCheck("拖拽时按下 Shift 唤出", _settings.Data.ShiftTriggerEnabled, v => { _settings.Data.ShiftTriggerEnabled = v; _settings.Save(); }));
        panel.Children.Add(MakeCheck("拖拽时晃动光标唤出", _settings.Data.ShakeEnabled, v => { _settings.Data.ShakeEnabled = v; _settings.Save(); }));
        panel.Children.Add(MakeCheck("拖拽贴近左右屏边唤出", _settings.Data.EdgeTriggerEnabled, v => { _settings.Data.EdgeTriggerEnabled = v; _settings.Save(); }));

        return new ScrollViewer { Content = panel };
    }

    private UIElement BuildHotKeysTab()
    {
        var panel = new StackPanel { Margin = new Thickness(10) };
        panel.Children.Add(new TextBlock { Text = $"快捷截屏入架：{_settings.Data.ScreenshotHotKey.DisplayString}", Margin = new Thickness(0, 4, 0, 8) });
        panel.Children.Add(new TextBlock { Text = $"显示 / 隐藏暂存架：{_settings.Data.ToggleShelfHotKey.DisplayString}", Margin = new Thickness(0, 4, 0, 8) });
        panel.Children.Add(new TextBlock { Text = $"从剪贴板一键入架：{_settings.Data.ClipboardHotKey.DisplayString}", Margin = new Thickness(0, 4, 0, 12) });
        panel.Children.Add(MakeCheck("截屏后同时复制到剪贴板（可直接 Ctrl+V 粘贴）", _settings.Data.CopyScreenshotToClipboard, v =>
        {
            _settings.Data.CopyScreenshotToClipboard = v;
            _settings.Save();
        }));
        return panel;
    }

    private UIElement BuildFoldersTab()
    {
        var panel = new StackPanel { Margin = new Thickness(10) };
        panel.Children.Add(MakeCheck("监控「下载」文件夹 (Downloads)", _settings.Data.WatchDownloads, v => { _settings.Data.WatchDownloads = v; _settings.Save(foldersChanged: true); }));
        panel.Children.Add(MakeCheck("监控「桌面」文件夹 (Desktop)", _settings.Data.WatchDesktop, v => { _settings.Data.WatchDesktop = v; _settings.Save(foldersChanged: true); }));

        var list = new System.Windows.Controls.ListBox { Height = 120, Margin = new Thickness(0, 8, 0, 8) };
        void RefreshList()
        {
            list.Items.Clear();
            foreach (var f in _settings.Data.CustomWatchedFolders) list.Items.Add(f);
        }
        RefreshList();
        panel.Children.Add(list);

        var row = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
        var addBtn = new System.Windows.Controls.Button { Content = "添加目录…", Padding = new Thickness(10, 4, 10, 4), Margin = new Thickness(0, 0, 6, 0) };
        addBtn.Click += (_, _) =>
        {
            using var dlg = new FolderBrowserDialog();
            if (dlg.ShowDialog() == System.Windows.Forms.DialogResult.OK && !string.IsNullOrWhiteSpace(dlg.SelectedPath))
            {
                if (!_settings.Data.CustomWatchedFolders.Contains(dlg.SelectedPath, StringComparer.OrdinalIgnoreCase))
                {
                    _settings.Data.CustomWatchedFolders.Add(dlg.SelectedPath);
                    _settings.Save(foldersChanged: true);
                    RefreshList();
                }
            }
        };
        var rmBtn = new System.Windows.Controls.Button { Content = "移除选中", Padding = new Thickness(10, 4, 10, 4) };
        rmBtn.Click += (_, _) =>
        {
            if (list.SelectedItem is string s)
            {
                _settings.Data.CustomWatchedFolders.Remove(s);
                _settings.Save(foldersChanged: true);
                RefreshList();
            }
        };
        row.Children.Add(addBtn);
        row.Children.Add(rmBtn);
        panel.Children.Add(row);

        return panel;
    }

    private static System.Windows.Controls.CheckBox MakeCheck(string text, bool initial, Action<bool> onChanged)
    {
        var cb = new System.Windows.Controls.CheckBox
        {
            Content = text,
            IsChecked = initial,
            Margin = new Thickness(0, 4, 0, 4)
        };
        cb.Checked += (_, _) => onChanged(true);
        cb.Unchecked += (_, _) => onChanged(false);
        return cb;
    }
}
