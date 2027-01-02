using System.Windows;
using System.Windows.Controls;
using System.Windows.Forms;
using System.Windows.Interop;
using System.Windows.Media;
using FileShelf.Core;
using FileShelf.Native;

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
        Width = 500;
        Height = 460;
        ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FontFamily = FluentUI.UiFont;
        Background = new SolidColorBrush(System.Windows.Media.Color.FromRgb(24, 26, 32));
        Foreground = System.Windows.Media.Brushes.White;

        SourceInitialized += (_, _) =>
        {
            var hwnd = new WindowInteropHelper(this).Handle;
            Win32.ApplyWindowBackdrop(hwnd, Win32.DWMSBT_MAINWINDOW, darkMode: true);
        };

        var root = new DockPanel { Margin = new Thickness(14) };

        var footer = new DockPanel { Margin = new Thickness(0, 12, 0, 0) };
        var ver = new TextBlock
        {
            Text = $"FileShelf Windows v{UpdateChecker.CurrentVersion}",
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = FluentUI.SubtleTextBrush,
            FontSize = 11.5
        };
        DockPanel.SetDock(ver, Dock.Left);
        footer.Children.Add(ver);

        var rightBtns = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
        var upd = FluentUI.MakePillButton("\uE72C", "检查更新", "检查 GitHub Releases", _onCheckUpdates, height: 28);
        upd.Margin = new Thickness(0, 0, 8, 0);
        var reset = FluentUI.MakePillButton("\uE777", "恢复默认", "重置所有设置", () => { _settings.ResetToDefaults(); Close(); }, height: 28);
        rightBtns.Children.Add(upd);
        rightBtns.Children.Add(reset);
        DockPanel.SetDock(rightBtns, Dock.Right);
        footer.Children.Add(rightBtns);

        DockPanel.SetDock(footer, Dock.Bottom);
        root.Children.Add(footer);

        // Clean segmented tab switcher (native dark Fluent look)
        var tabBar = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 12) };
        var contentHost = new Border();

        void SelectTab(int index)
        {
            contentHost.Child = index switch
            {
                0 => BuildGeneralTab(),
                1 => BuildHotKeysTab(),
                2 => BuildFoldersTab(),
                _ => BuildCustomActionsTab()
            };
        }

        var t0 = FluentUI.MakePillButton("\uE790", "通用与外观", "外观与唤出方式", () => SelectTab(0), height: 30);
        t0.Margin = new Thickness(0, 0, 6, 0);
        var t1 = FluentUI.MakePillButton("\uE765", "快捷键", "全局热键与截屏", () => SelectTab(1), height: 30);
        t1.Margin = new Thickness(0, 0, 6, 0);
        var t2 = FluentUI.MakePillButton("\uE8B7", "监控目录", "自动落盘入架目录", () => SelectTab(2), height: 30);
        t2.Margin = new Thickness(0, 0, 6, 0);
        var t3 = FluentUI.MakePillButton("\uE945", "自定义动作", "PowerShell 脚本动作", () => SelectTab(3), height: 30);
        tabBar.Children.Add(t0);
        tabBar.Children.Add(t1);
        tabBar.Children.Add(t2);
        tabBar.Children.Add(t3);

        DockPanel.SetDock(tabBar, Dock.Top);
        root.Children.Add(tabBar);
        root.Children.Add(contentHost);
        Content = root;

        SelectTab(0);
    }

    private UIElement BuildGeneralTab()
    {
        var panel = new StackPanel();

        var appearanceCard = MakeSectionCard("外观与行为", new UIElement[]
        {
            MakeMaterialRow(),
            MakeOpacityRow(),
            MakeCheck("开机自动启动 FileShelf", _settings.LaunchAtLogin, v => _settings.LaunchAtLogin = v),
            MakeCheck("拖出成功后自动移除卡片", _settings.Data.RemoveAfterDragOut, v => { _settings.Data.RemoveAfterDragOut = v; _settings.Save(); }),
            MakeCheck("文件处理完变空后自动隐藏架子", _settings.Data.AutoHideWhenEmpty, v => { _settings.Data.AutoHideWhenEmpty = v; _settings.Save(); })
        });
        panel.Children.Add(appearanceCard);

        var triggerCard = MakeSectionCard("拖拽唤出方式", new UIElement[]
        {
            MakeCheck("拖拽时按下 Shift 唤出", _settings.Data.ShiftTriggerEnabled, v => { _settings.Data.ShiftTriggerEnabled = v; _settings.Save(); }),
            MakeCheck("拖拽时晃动光标唤出", _settings.Data.ShakeEnabled, v => { _settings.Data.ShakeEnabled = v; _settings.Save(); }),
            MakeCheck("拖拽贴近左右屏边唤出", _settings.Data.EdgeTriggerEnabled, v => { _settings.Data.EdgeTriggerEnabled = v; _settings.Save(); })
        });
        panel.Children.Add(triggerCard);

        return new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    private UIElement MakeMaterialRow()
    {
        var row = new DockPanel { Margin = new Thickness(0, 2, 0, 8) };
        row.Children.Add(new TextBlock
        {
            Text = "窗口玻璃材质",
            Foreground = System.Windows.Media.Brushes.White,
            FontSize = 12.5,
            VerticalAlignment = VerticalAlignment.Center
        });
        var matCombo = new System.Windows.Controls.ComboBox { Width = 176 };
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
        DockPanel.SetDock(matCombo, Dock.Right);
        row.Children.Insert(0, matCombo);
        return row;
    }

    private UIElement MakeOpacityRow()
    {
        var panel = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
        var header = new DockPanel();
        var valueLabel = new TextBlock
        {
            Text = $"{(int)Math.Round(_settings.Data.GlassOpacity * 100)}%",
            Foreground = FluentUI.SubtleTextBrush,
            FontSize = 11.5
        };
        DockPanel.SetDock(valueLabel, Dock.Right);
        header.Children.Add(valueLabel);
        header.Children.Add(new TextBlock
        {
            Text = "玻璃磨砂浓度",
            Foreground = System.Windows.Media.Brushes.White,
            FontSize = 12
        });
        panel.Children.Add(header);

        var slider = new Slider
        {
            Minimum = 0.25,
            Maximum = 0.92,
            Value = _settings.Data.GlassOpacity,
            TickFrequency = 0.02,
            IsSnapToTickEnabled = true,
            Margin = new Thickness(0, 4, 0, 0)
        };
        slider.ValueChanged += (_, e) =>
        {
            valueLabel.Text = $"{(int)Math.Round(e.NewValue * 100)}%";
            _settings.Data.GlassOpacity = e.NewValue;
            _settings.Save();
        };
        panel.Children.Add(slider);
        return panel;
    }

    private UIElement BuildHotKeysTab()
    {
        var panel = new StackPanel();
        panel.Children.Add(MakeSectionCard("全局快捷键", new UIElement[]
        {
            MakeKeyRow("快捷截屏入架", _settings.Data.ScreenshotHotKey.DisplayString),
            MakeKeyRow("显示 / 隐藏暂存架", _settings.Data.ToggleShelfHotKey.DisplayString),
            MakeKeyRow("从剪贴板一键入架", _settings.Data.ClipboardHotKey.DisplayString)
        }));
        panel.Children.Add(MakeSectionCard("截屏行为", new UIElement[]
        {
            MakeCheck("截屏后同时复制到剪贴板（可直接 Ctrl+V 粘贴）", _settings.Data.CopyScreenshotToClipboard, v =>
            {
                _settings.Data.CopyScreenshotToClipboard = v;
                _settings.Save();
            })
        }));
        return panel;
    }

    private UIElement BuildFoldersTab()
    {
        var panel = new StackPanel();
        panel.Children.Add(MakeSectionCard("常用目录（新文件落盘自动入架）", new UIElement[]
        {
            MakeCheck("监控「下载」文件夹 (Downloads)", _settings.Data.WatchDownloads, v => { _settings.Data.WatchDownloads = v; _settings.Save(foldersChanged: true); }),
            MakeCheck("监控「桌面」文件夹 (Desktop)", _settings.Data.WatchDesktop, v => { _settings.Data.WatchDesktop = v; _settings.Save(foldersChanged: true); })
        }));

        var list = new System.Windows.Controls.ListBox
        {
            Height = 105,
            Margin = new Thickness(0, 4, 0, 8),
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(24, 255, 255, 255)),
            Foreground = System.Windows.Media.Brushes.White,
            BorderThickness = new Thickness(0)
        };
        void RefreshList()
        {
            list.Items.Clear();
            foreach (var f in _settings.Data.CustomWatchedFolders) list.Items.Add(f);
        }
        RefreshList();

        var btnRow = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
        var addBtn = FluentUI.MakePillButton("\uE710", "添加目录…", "选择自定义目录", () =>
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
        }, height: 27);
        addBtn.Margin = new Thickness(0, 0, 8, 0);
        var rmBtn = FluentUI.MakePillButton("\uE74D", "移除选中", "移除选中的目录", () =>
        {
            if (list.SelectedItem is string s)
            {
                _settings.Data.CustomWatchedFolders.Remove(s);
                _settings.Save(foldersChanged: true);
                RefreshList();
            }
        }, destructive: true, height: 27);
        btnRow.Children.Add(addBtn);
        btnRow.Children.Add(rmBtn);

        panel.Children.Add(MakeSectionCard("自定义监控目录", new UIElement[] { list, btnRow }));
        return panel;
    }

    private UIElement BuildCustomActionsTab()
    {
        var panel = new StackPanel();
        var list = new System.Windows.Controls.ListBox
        {
            Height = 90,
            Margin = new Thickness(0, 2, 0, 8),
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(24, 255, 255, 255)),
            Foreground = System.Windows.Media.Brushes.White,
            BorderThickness = new Thickness(0)
        };
        void Refresh()
        {
            list.Items.Clear();
            foreach (var a in _settings.Data.CustomActions)
                list.Items.Add($"{a.Name}  —  {a.Command}");
        }
        Refresh();

        var rmBtn = FluentUI.MakePillButton("\uE74D", "删除选中", "删除选中的自定义动作", () =>
        {
            int idx = list.SelectedIndex;
            if (idx >= 0 && idx < _settings.Data.CustomActions.Count)
            {
                _settings.Data.CustomActions.RemoveAt(idx);
                _settings.Save();
                Refresh();
            }
        }, destructive: true, height: 26);

        panel.Children.Add(MakeSectionCard("已配置 PowerShell 动作", new UIElement[] { list, rmBtn }));

        var nameBox = new System.Windows.Controls.TextBox { Margin = new Thickness(0, 2, 0, 6), ToolTip = "动作名称" };
        var cmdBox = new System.Windows.Controls.TextBox { Margin = new Thickness(0, 2, 0, 6), ToolTip = "PowerShell 命令，支持 {file} / {files} / {dir}" };
        var extBox = new System.Windows.Controls.TextBox { Margin = new Thickness(0, 2, 0, 8), ToolTip = "限定扩展名（如 mp4,mov，留空=全部）" };

        var addBtn = FluentUI.MakePillButton("\uE710", "添加动作（输出文本自动复制入架）", "新增 PowerShell 自定义动作", () =>
        {
            var n = nameBox.Text.Trim();
            var c = cmdBox.Text.Trim();
            if (string.IsNullOrEmpty(n) || string.IsNullOrEmpty(c)) return;
            _settings.Data.CustomActions.Add(new CustomAction
            {
                Name = n,
                Command = c,
                FileExtensions = extBox.Text.Trim(),
                OutputMode = CustomActionOutputMode.CopyAndAddText
            });
            _settings.Save();
            nameBox.Text = "";
            cmdBox.Text = "";
            extBox.Text = "";
            Refresh();
        }, height: 27);

        panel.Children.Add(MakeSectionCard("新增动作（名称 / 命令 / 后缀）", new UIElement[]
        {
            new TextBlock { Text = "名称：", Foreground = FluentUI.SubtleTextBrush, FontSize = 11 },
            nameBox,
            new TextBlock { Text = "PowerShell 命令（支持 {file} / {dir}）：", Foreground = FluentUI.SubtleTextBrush, FontSize = 11 },
            cmdBox,
            new TextBlock { Text = "限定后缀（留空=全部）：", Foreground = FluentUI.SubtleTextBrush, FontSize = 11 },
            extBox,
            addBtn
        }));

        return new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    private static UIElement MakeSectionCard(string title, IEnumerable<UIElement> children)
    {
        var inner = new StackPanel();
        inner.Children.Add(new TextBlock
        {
            Text = title,
            Foreground = FluentUI.SubtleTextBrush,
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Margin = new Thickness(0, 0, 0, 8)
        });
        foreach (var c in children) inner.Children.Add(c);

        return new Border
        {
            CornerRadius = new CornerRadius(12),
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(20, 255, 255, 255)),
            BorderThickness = new Thickness(0.75),
            BorderBrush = new SolidColorBrush(System.Windows.Media.Color.FromArgb(28, 255, 255, 255)),
            Padding = new Thickness(12, 10, 12, 10),
            Margin = new Thickness(0, 0, 0, 10),
            Child = inner
        };
    }

    private static UIElement MakeKeyRow(string label, string keyText)
    {
        var dock = new DockPanel { Margin = new Thickness(0, 4, 0, 4) };
        var badge = new Border
        {
            CornerRadius = new CornerRadius(8),
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(32, 255, 255, 255)),
            Padding = new Thickness(10, 3, 10, 3),
            Child = new TextBlock { Text = keyText, Foreground = System.Windows.Media.Brushes.White, FontSize = 11.5 }
        };
        DockPanel.SetDock(badge, Dock.Right);
        dock.Children.Add(badge);
        dock.Children.Add(new TextBlock
        {
            Text = label,
            Foreground = System.Windows.Media.Brushes.White,
            FontSize = 12.5,
            VerticalAlignment = VerticalAlignment.Center
        });
        return dock;
    }

    private static System.Windows.Controls.CheckBox MakeCheck(string text, bool initial, Action<bool> onChanged)
    {
        var cb = new System.Windows.Controls.CheckBox
        {
            Content = text,
            Foreground = System.Windows.Media.Brushes.White,
            FontSize = 12.5,
            IsChecked = initial,
            Margin = new Thickness(0, 4, 0, 4)
        };
        cb.Checked += (_, _) => onChanged(true);
        cb.Unchecked += (_, _) => onChanged(false);
        return cb;
    }
}
