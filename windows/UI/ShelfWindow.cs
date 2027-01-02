using System.Collections.Specialized;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using FileShelf.Core;
using FileShelf.Native;

namespace FileShelf.UI;

public enum ShelfDockEdge { Left, Right }

public sealed class ShelfWindow : Window
{
    private const double EmptyWidth = 256;
    private const double EmptyHeight = 212;
    private const double ActiveWidth = 420;
    private const double MinActiveHeight = 142;
    private const double MaxActiveHeight = 392;
    private const double DockedWidth = 14;
    private const double DockedHeight = 108;

    private readonly ShelfStore _store;
    private readonly Action<string> _onPinImage;
    private readonly Action<string> _onAnnotateImage;
    private readonly Action _onCaptureScreenshot;
    private readonly Action _onOpenSettings;
    private readonly Action _onCheckUpdates;
    private readonly Action _onQuit;

    private readonly Border _outerBorder;
    private readonly Grid _rootGrid;
    private readonly DispatcherTimer _hideTimer;

    private ShelfMaterialStyle _materialStyle = ShelfMaterialStyle.CrispGlass;
    private double _glassOpacity = 0.66;
    private ShelfDockEdge? _dockedEdge;
    private bool _openedByDragGesture;
    private bool _hadItemsSinceShown;
    private bool _isHidingAfterEmptied;
    private bool _isPointerInside;
    private bool _isDragTargeted;
    private bool _isInternalDrag;

    public bool AutoHideWhenEmpty { get; set; } = true;
    public event Action<bool>? GlobalEscapeNeededChanged;

    public ShelfWindow(
        ShelfStore store,
        Action<string> onPinImage,
        Action<string> onAnnotateImage,
        Action onCaptureScreenshot,
        Action onOpenSettings,
        Action onCheckUpdates,
        Action onQuit)
    {
        _store = store;
        _onPinImage = onPinImage;
        _onAnnotateImage = onAnnotateImage;
        _onCaptureScreenshot = onCaptureScreenshot;
        _onOpenSettings = onOpenSettings;
        _onCheckUpdates = onCheckUpdates;
        _onQuit = onQuit;

        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        Topmost = true;
        ShowActivated = false;
        AllowsTransparency = false;
        Background = System.Windows.Media.Brushes.Transparent;
        FontFamily = FluentUI.UiFont;
        Width = EmptyWidth;
        Height = EmptyHeight;
        AllowDrop = true;

        _rootGrid = new Grid();
        _outerBorder = new Border
        {
            CornerRadius = new CornerRadius(16),
            BorderThickness = new Thickness(1),
            BorderBrush = FluentUI.SpecularBorderBrush,
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(182, 20, 22, 28)),
            Child = _rootGrid
        };
        Content = _outerBorder;

        _hideTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(250) };
        _hideTimer.Tick += (_, _) =>
        {
            _hideTimer.Stop();
            if (IsVisible && _store.IsEmpty && !_store.IsPinned && _dockedEdge is null)
                HideShelf();
            _isHidingAfterEmptied = false;
        };

        SourceInitialized += OnSourceInitialized;
        DragEnter += OnShelfDragEnter;
        DragOver += OnShelfDragOver;
        DragLeave += OnShelfDragLeave;
        Drop += OnShelfDrop;
        MouseEnter += (_, _) => HandleHoverChanged(true);
        MouseLeave += (_, _) => HandleHoverChanged(false);
        KeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape) HideShelf();
            else if (e.Key == Key.Space && !_store.IsEmpty) FileActions.OpenDefaultPreview(_store.AllItems);
        };

        _store.Changed += OnStoreChanged;
        _store.ItemCountChanged += HandleItemCountChanged;

        RebuildContent();
    }

    public void SetMaterialStyle(ShelfMaterialStyle style, double glassOpacity = 0.66)
    {
        _materialStyle = style;
        _glassOpacity = Math.Clamp(glassOpacity, 0.25, 0.92);
        ApplyBackdrop();
    }

    private void OnSourceInitialized(object? sender, EventArgs e)
    {
        var hwnd = new WindowInteropHelper(this).Handle;
        Win32.ApplyNonActivatingToolStyle(hwnd);
        ApplyBackdrop();
    }

    private void ApplyBackdrop()
    {
        var hwnd = new WindowInteropHelper(this).Handle;
        int corner = _dockedEdge is null ? Win32.DWMWCP_ROUND : Win32.DWMWCP_ROUNDSMALL;
        _outerBorder.CornerRadius = new CornerRadius(_dockedEdge is null ? 16 : 7);

        byte alpha = (byte)Math.Round(Math.Clamp(_glassOpacity, 0.25, 0.92) * 255);
        switch (_materialStyle)
        {
            case ShelfMaterialStyle.PureTranslucent:
                Win32.ApplyWindowBackdrop(hwnd, Win32.DWMSBT_DISABLE, darkMode: true, cornerPreference: corner);
                _outerBorder.Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb((byte)Math.Max((int)alpha, 180), 18, 20, 26));
                break;
            case ShelfMaterialStyle.MicaGlass:
                Win32.ApplyWindowBackdrop(hwnd, Win32.DWMSBT_MAINWINDOW, darkMode: true, cornerPreference: corner);
                _outerBorder.Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb((byte)Math.Min((int)alpha, 185), 20, 22, 28));
                break;
            default:
                Win32.ApplyWindowBackdrop(hwnd, Win32.DWMSBT_TRANSIENTWINDOW, darkMode: true, cornerPreference: corner);
                _outerBorder.Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(alpha, 20, 22, 28));
                break;
        }
    }

    // MARK: - Show / Hide / Dock

    public void ToggleNearCursor()
    {
        if (IsVisible && _dockedEdge is null) HideShelf();
        else ShowNearCursor(triggeredByDrag: false);
    }

    public void ToggleNearTray()
    {
        if (IsVisible && _dockedEdge is null) HideShelf();
        else ShowNearTray();
    }

    public void ShowNearTray()
    {
        bool wasVisible = IsVisible;
        PrepareForShow(triggeredByDrag: false);
        var wa = SystemParameters.WorkArea;
        Left = wa.Right - Width - 16;
        Top = wa.Bottom - Height - 16;
        Show();
        if (!wasVisible) FluentUI.PlayEntranceAnimation(_rootGrid, fromOffsetY: 10, durationMs: 180);
        SyncGlobalEscape();
    }

    public void ShowNearCursor(bool triggeredByDrag)
    {
        bool wasVisible = IsVisible;
        PrepareForShow(triggeredByDrag);
        if (Win32.GetCursorPos(out var pt))
        {
            var dpi = VisualTreeHelper.GetDpi(this);
            double cx = pt.X / dpi.DpiScaleX;
            double cy = pt.Y / dpi.DpiScaleY;
            var wa = SystemParameters.WorkArea;
            Left = Math.Clamp(cx - Width / 2, wa.Left + 12, Math.Max(wa.Left + 12, wa.Right - Width - 12));
            Top = Math.Clamp(cy - Height / 2, wa.Top + 12, Math.Max(wa.Top + 12, wa.Bottom - Height - 12));
        }
        Show();
        if (!wasVisible) FluentUI.PlayEntranceAnimation(_rootGrid, fromOffsetY: -6, durationMs: 170);
        SyncGlobalEscape();
    }

    public void HideShelf()
    {
        CancelPendingHide();
        _dockedEdge = null;
        _store.IsDockedToEdge = false;
        _openedByDragGesture = false;
        _hadItemsSinceShown = false;
        Hide();
        SyncGlobalEscape();
    }

    public void HandleTriggeredDragEnded()
    {
        if (IsVisible && _openedByDragGesture && _store.IsEmpty && !_store.IsPinned && _dockedEdge is null)
            ScheduleHide(800, becauseEmptied: false);
    }

    public void DockToNearestEdge()
    {
        CancelPendingHide();
        var wa = SystemParameters.WorkArea;
        _dockedEdge = (Left + Width / 2 < wa.Left + wa.Width / 2) ? ShelfDockEdge.Left : ShelfDockEdge.Right;
        _store.IsDockedToEdge = true;
        Width = DockedWidth;
        Height = DockedHeight;
        Left = _dockedEdge == ShelfDockEdge.Left ? wa.Left : wa.Right - DockedWidth;
        Top = Math.Clamp(Top, wa.Top + 40, wa.Bottom - DockedHeight - 40);
        ApplyBackdrop();
        RebuildContent();
        SyncGlobalEscape();
    }

    public void Undock()
    {
        if (_dockedEdge is null) return;
        var edge = _dockedEdge.Value;
        _dockedEdge = null;
        _store.IsDockedToEdge = false;
        _store.RefreshAvailability();
        UpdateWindowSize();
        var wa = SystemParameters.WorkArea;
        Left = edge == ShelfDockEdge.Left ? wa.Left + 12 : wa.Right - Width - 12;
        Top = Math.Clamp(Top, wa.Top + 12, wa.Bottom - Height - 12);
        ApplyBackdrop();
        RebuildContent();
        FluentUI.PlayEntranceAnimation(_rootGrid, fromOffsetY: 0, durationMs: 160);
        SyncGlobalEscape();
    }

    private void PrepareForShow(bool triggeredByDrag)
    {
        CancelPendingHide();
        _dockedEdge = null;
        _store.IsDockedToEdge = false;
        _openedByDragGesture = triggeredByDrag;
        _hadItemsSinceShown = !_store.IsEmpty;
        _store.RefreshAvailability();
        UpdateWindowSize();
        ApplyBackdrop();
        RebuildContent();
    }

    private void HandleItemCountChanged(int count)
    {
        if (count > 0)
        {
            if (IsVisible) _hadItemsSinceShown = true;
            CancelPendingHide();
        }
        else if (IsVisible && _hadItemsSinceShown && AutoHideWhenEmpty && !_store.IsPinned && _dockedEdge is null)
        {
            ScheduleHide(250, becauseEmptied: true);
        }
        SyncGlobalEscape();
    }

    private void OnStoreChanged()
    {
        if (_dockedEdge is null && !_isHidingAfterEmptied)
            UpdateWindowSize();
        RebuildContent();
    }

    private void UpdateWindowSize()
    {
        if (_dockedEdge is not null) return;
        if (_store.IsEmpty)
        {
            Width = EmptyWidth;
            Height = EmptyHeight;
            return;
        }

        var all = _store.AllItems;
        bool hasFiles = all.Any(i => i.HasValidFile);
        bool hasImages = all.Any(i => i.IsImage);

        int rightButtons = 2;
        if (hasFiles) rightButtons += 2;
        if (hasImages) rightButtons += 3;
        double rightH = rightButtons * 33 + 22;

        double leftH = 16;
        foreach (var g in _store.Groups)
        {
            leftH += 58;
            if (g.IsExpanded && g.IsStack) leftH += g.Items.Count * 34;
        }

        Width = ActiveWidth;
        Height = Math.Clamp(48 + Math.Max(leftH, rightH), MinActiveHeight, MaxActiveHeight);
    }

    private void HandleHoverChanged(bool inside)
    {
        _isPointerInside = inside;
        if (inside)
        {
            if (_dockedEdge is not null)
            {
                Undock();
                return;
            }
            _store.RefreshAvailability();
            if (!_isHidingAfterEmptied) CancelPendingHide();
        }
        SyncGlobalEscape();
    }

    private void ScheduleHide(int delayMs, bool becauseEmptied)
    {
        CancelPendingHide();
        _isHidingAfterEmptied = becauseEmptied;
        _hideTimer.Interval = TimeSpan.FromMilliseconds(delayMs);
        _hideTimer.Start();
    }

    private void CancelPendingHide()
    {
        _isHidingAfterEmptied = false;
        _hideTimer.Stop();
    }

    private void SyncGlobalEscape()
    {
        bool needEsc = IsVisible && _dockedEdge is null && (_store.IsEmpty || _isPointerInside);
        GlobalEscapeNeededChanged?.Invoke(needEsc);
    }

    // MARK: - OLE Drag & Drop

    private void OnShelfDragEnter(object sender, System.Windows.DragEventArgs e)
    {
        if (_isInternalDrag) { e.Effects = System.Windows.DragDropEffects.None; e.Handled = true; return; }
        _isDragTargeted = true;
        UpdateDragBorder();
        e.Effects = System.Windows.DragDropEffects.Copy;
        e.Handled = true;
    }

    private void OnShelfDragOver(object sender, System.Windows.DragEventArgs e)
    {
        e.Effects = _isInternalDrag ? System.Windows.DragDropEffects.None : System.Windows.DragDropEffects.Copy;
        e.Handled = true;
    }

    private void OnShelfDragLeave(object sender, System.Windows.DragEventArgs e)
    {
        _isDragTargeted = false;
        UpdateDragBorder();
    }

    private void OnShelfDrop(object sender, System.Windows.DragEventArgs e)
    {
        _isDragTargeted = false;
        UpdateDragBorder();
        if (_isInternalDrag) return;
        _store.ImportFromDataObject(e.Data);
        e.Handled = true;
    }

    private void UpdateDragBorder()
    {
        _outerBorder.BorderBrush = _isDragTargeted ? FluentUI.DragHighlightBorderBrush : FluentUI.SpecularBorderBrush;
        _outerBorder.BorderThickness = new Thickness(_isDragTargeted ? 2 : 1);
    }

    private void BeginDragOut(List<ShelfItem> items)
    {
        var valid = items.Where(i => !i.IsMissing).ToList();
        if (valid.Count == 0) return;

        var data = new System.Windows.DataObject();
        var filePaths = valid.Where(i => i.HasValidFile && i.FilePath is not null).Select(i => i.FilePath!).ToArray();
        if (filePaths.Length > 0)
        {
            var sc = new StringCollection();
            foreach (var p in filePaths) sc.Add(p);
            data.SetFileDropList(sc);
        }
        else
        {
            var text = string.Join(Environment.NewLine, valid.Select(i => i.WebUrl ?? i.PlainText ?? ""));
            if (string.IsNullOrEmpty(text)) return;
            data.SetData(System.Windows.DataFormats.UnicodeText, text);
        }

        _isInternalDrag = true;
        try
        {
            var result = DragDrop.DoDragDrop(this, data, System.Windows.DragDropEffects.Copy);
            if (result != System.Windows.DragDropEffects.None && _store.RemoveAfterDragOut)
            {
                _store.RemoveItems(valid.Select(i => i.Id).ToHashSet(), deferFileDeletion: true);
            }
        }
        finally
        {
            _isInternalDrag = false;
        }
    }

    // MARK: - Fluent Glass UI Construction

    private void RebuildContent()
    {
        _rootGrid.Children.Clear();
        _rootGrid.RowDefinitions.Clear();

        if (_dockedEdge is not null)
        {
            var stack = new StackPanel
            {
                HorizontalAlignment = System.Windows.HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                Cursor = System.Windows.Input.Cursors.Hand
            };
            stack.Children.Add(new Border
            {
                Width = 4,
                Height = 38,
                CornerRadius = new CornerRadius(2),
                Background = _store.IsEmpty
                    ? new SolidColorBrush(System.Windows.Media.Color.FromArgb(145, 255, 255, 255))
                    : FluentUI.AccentBrush
            });
            if (_store.TotalItemCount > 0)
            {
                stack.Children.Add(new Border
                {
                    Width = 5,
                    Height = 5,
                    CornerRadius = new CornerRadius(2.5),
                    Margin = new Thickness(0, 6, 0, 0),
                    Background = FluentUI.AccentBrush
                });
            }
            stack.MouseLeftButtonDown += (_, _) => Undock();
            _rootGrid.Children.Add(stack);
            return;
        }

        _rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _rootGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var header = BuildHeader();
        Grid.SetRow(header, 0);
        _rootGrid.Children.Add(header);

        UIElement body = _store.IsEmpty ? BuildEmptyState() : BuildActiveBody();
        Grid.SetRow(body, 1);
        _rootGrid.Children.Add(body);
    }

    private UIElement BuildHeader()
    {
        var bar = new DockPanel { Margin = new Thickness(14, 11, 11, 5), LastChildFill = false };
        bar.MouseLeftButtonDown += (_, e) =>
        {
            if (e.LeftButton == MouseButtonState.Pressed)
            {
                try { DragMove(); } catch { }
                CheckAutoDockAfterMove();
            }
        };

        var titleStack = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var trayGlyph = FluentUI.Glyph("\uE896", 12, FluentUI.SubtleTextBrush);
        trayGlyph.Margin = new Thickness(0, 0, 6, 0);
        titleStack.Children.Add(trayGlyph);
        titleStack.Children.Add(new TextBlock
        {
            Text = "FileShelf",
            Foreground = System.Windows.Media.Brushes.White,
            FontWeight = FontWeights.SemiBold,
            FontSize = 13,
            VerticalAlignment = VerticalAlignment.Center
        });
        if (_store.TotalItemCount > 0)
        {
            titleStack.Children.Add(new Border
            {
                Background = FluentUI.AccentBrush,
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(6.5, 1.5, 6.5, 1.5),
                Margin = new Thickness(7, 0, 0, 0),
                Child = new TextBlock
                {
                    Text = _store.TotalItemCount.ToString(),
                    Foreground = System.Windows.Media.Brushes.White,
                    FontSize = 10.5,
                    FontWeight = FontWeights.Bold
                }
            });
        }
        DockPanel.SetDock(titleStack, Dock.Left);
        bar.Children.Add(titleStack);

        var btns = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
        btns.Children.Add(FluentUI.MakeCircleIconButton(
            _store.IsPinned ? "\uE840" : "\uE718",
            _store.IsPinned ? "已锁定常驻" : "锁定常驻（拖空不自动隐藏）",
            () => { _store.IsPinned = !_store.IsPinned; RebuildContent(); },
            active: _store.IsPinned));
        btns.Children.Add(FluentUI.MakeCircleIconButton("\uE8A9", "停靠折叠到屏边", DockToNearestEdge));
        btns.Children.Add(FluentUI.MakeCircleIconButton("\uE712", "更多操作", OpenMoreMenu));
        btns.Children.Add(FluentUI.MakeCircleIconButton("\uE711", "隐藏 (Esc)", HideShelf));
        DockPanel.SetDock(btns, Dock.Right);
        bar.Children.Add(btns);

        return bar;
    }

    private UIElement BuildEmptyState()
    {
        var grid = new Grid { Margin = new Thickness(12, 4, 12, 12) };
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var center = new StackPanel
        {
            HorizontalAlignment = System.Windows.HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center
        };
        var icon = FluentUI.Glyph(_isDragTargeted ? "\uE896" : "\uE710", 24,
            _isDragTargeted ? FluentUI.AccentBrush : new SolidColorBrush(System.Windows.Media.Color.FromArgb(195, 255, 255, 255)));
        icon.Margin = new Thickness(0, 0, 0, 7);
        center.Children.Add(icon);
        center.Children.Add(new TextBlock
        {
            Text = _isDragTargeted ? "松开暂存" : "拖入文件、图片或文本",
            Foreground = new SolidColorBrush(System.Windows.Media.Color.FromArgb(205, 255, 255, 255)),
            FontSize = 12,
            FontWeight = FontWeights.Medium
        });

        var dropBox = new Border
        {
            CornerRadius = new CornerRadius(13),
            BorderThickness = new Thickness(1),
            BorderBrush = new SolidColorBrush(System.Windows.Media.Color.FromArgb(52, 255, 255, 255)),
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(18, 255, 255, 255)),
            Child = center
        };
        Grid.SetRow(dropBox, 0);
        grid.Children.Add(dropBox);

        var bottom = new UniformGrid { Columns = 2, Margin = new Thickness(0, 9, 0, 0) };
        var b1 = FluentUI.MakePillButton("\uE722", "截屏", "快捷截屏入架", _onCaptureScreenshot, centered: true, height: 29);
        b1.Margin = new Thickness(0, 0, 4, 0);
        var b2 = FluentUI.MakePillButton("\uE77F", "剪贴板", "从剪贴板添加", () => _store.ImportFromClipboard(), centered: true, height: 29);
        b2.Margin = new Thickness(4, 0, 0, 0);
        bottom.Children.Add(b1);
        bottom.Children.Add(b2);
        Grid.SetRow(bottom, 1);
        grid.Children.Add(bottom);

        return grid;
    }

    private UIElement BuildActiveBody()
    {
        var grid = new Grid { Margin = new Thickness(12, 2, 12, 12) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(94) });

        var scroll = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Margin = new Thickness(0, 0, 9, 0)
        };
        var listPanel = new StackPanel();
        foreach (var group in _store.Groups)
            listPanel.Children.Add(BuildGroupRow(group));
        scroll.Content = listPanel;
        Grid.SetColumn(scroll, 0);
        grid.Children.Add(scroll);

        var rail = BuildRightRail();
        Grid.SetColumn(rail, 1);
        grid.Children.Add(rail);

        return grid;
    }

    private UIElement BuildGroupRow(ShelfGroup group)
    {
        var wrapper = new StackPanel { Margin = new Thickness(0, 0, 0, 6) };

        var normalBg = System.Windows.Media.Color.FromArgb(24, 255, 255, 255);
        var hoverBg = System.Windows.Media.Color.FromArgb(46, 255, 255, 255);
        var cardBg = new SolidColorBrush(normalBg);

        var card = new Border
        {
            CornerRadius = new CornerRadius(12),
            Background = cardBg,
            BorderThickness = new Thickness(0.75),
            BorderBrush = new SolidColorBrush(System.Windows.Media.Color.FromArgb(28, 255, 255, 255)),
            Padding = new Thickness(9, 7, 7, 7),
            Cursor = System.Windows.Input.Cursors.Hand
        };

        card.MouseEnter += (_, _) => cardBg.BeginAnimation(SolidColorBrush.ColorProperty, new ColorAnimation(hoverBg, TimeSpan.FromMilliseconds(110)));
        card.MouseLeave += (_, _) => cardBg.BeginAnimation(SolidColorBrush.ColorProperty, new ColorAnimation(normalBg, TimeSpan.FromMilliseconds(140)));

        var row = new DockPanel();
        var rightBtns = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        if (group.IsStack)
        {
            rightBtns.Children.Add(FluentUI.MakeCircleIconButton(
                group.IsExpanded ? "\uE70E" : "\uE70D",
                group.IsExpanded ? "收起明细" : "展开明细",
                () => _store.ToggleExpanded(group.Id),
                size: 21, glyphSize: 8.5));
        }
        rightBtns.Children.Add(FluentUI.MakeCircleIconButton(
            "\uE712", "对此项执行操作", () => OpenGroupItemMenu(group), size: 21, glyphSize: 9.5));
        rightBtns.Children.Add(FluentUI.MakeCircleIconButton(
            "\uE711", "移除", () => _store.RemoveGroup(group.Id), size: 21, glyphSize: 8.5));
        DockPanel.SetDock(rightBtns, Dock.Right);
        row.Children.Add(rightBtns);

        var left = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var thumbHost = BuildThumbnailVisual(group);
        left.Children.Add(thumbHost);

        var textStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(9, 0, 0, 0) };
        textStack.Children.Add(new TextBlock
        {
            Text = group.Title,
            Foreground = System.Windows.Media.Brushes.White,
            FontSize = 12,
            FontWeight = FontWeights.Medium,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxWidth = group.IsStack ? 142 : 164
        });
        textStack.Children.Add(new TextBlock
        {
            Text = group.Subtitle,
            Foreground = FluentUI.SubtleTextBrush,
            FontSize = 10.2,
            Margin = new Thickness(0, 1.5, 0, 0),
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxWidth = group.IsStack ? 142 : 164
        });
        left.Children.Add(textStack);
        row.Children.Add(left);
        card.Child = row;

        // Drag out on mouse move
        System.Windows.Point? dragStart = null;
        card.MouseLeftButtonDown += (_, e) => dragStart = e.GetPosition(card);
        card.MouseMove += (_, e) =>
        {
            if (dragStart is null || e.LeftButton != MouseButtonState.Pressed) return;
            var cur = e.GetPosition(card);
            double dx = cur.X - dragStart.Value.X;
            double dy = cur.Y - dragStart.Value.Y;
            if (Math.Sqrt(dx * dx + dy * dy) >= 5)
            {
                dragStart = null;
                BeginDragOut(group.Items);
            }
        };
        card.MouseLeftButtonUp += (_, _) => dragStart = null;

        wrapper.Children.Add(card);

        if (group.IsExpanded && group.IsStack)
        {
            foreach (var item in group.Items)
            {
                var sub = new Border
                {
                    Margin = new Thickness(12, 4, 0, 0),
                    Padding = new Thickness(8, 5, 6, 5),
                    CornerRadius = new CornerRadius(9),
                    Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(18, 255, 255, 255)),
                    Cursor = System.Windows.Input.Cursors.Hand
                };
                var subDock = new DockPanel();
                var rm = FluentUI.MakeCircleIconButton("\uE711", "移除", () => _store.RemoveItem(item.Id), size: 19, glyphSize: 8);
                DockPanel.SetDock(rm, Dock.Right);
                subDock.Children.Add(rm);
                subDock.Children.Add(new TextBlock
                {
                    Text = item.DisplayName,
                    Foreground = System.Windows.Media.Brushes.White,
                    FontSize = 11.2,
                    VerticalAlignment = VerticalAlignment.Center,
                    TextTrimming = TextTrimming.CharacterEllipsis
                });
                sub.Child = subDock;

                System.Windows.Point? subStart = null;
                sub.MouseLeftButtonDown += (_, e) => subStart = e.GetPosition(sub);
                sub.MouseMove += (_, e) =>
                {
                    if (subStart is null || e.LeftButton != MouseButtonState.Pressed) return;
                    var cur = e.GetPosition(sub);
                    double dx = cur.X - subStart.Value.X;
                    double dy = cur.Y - subStart.Value.Y;
                    if (Math.Sqrt(dx * dx + dy * dy) >= 5)
                    {
                        subStart = null;
                        BeginDragOut([item]);
                    }
                };
                wrapper.Children.Add(sub);
            }
        }

        return wrapper;
    }

    private UIElement BuildThumbnailVisual(ShelfGroup group)
    {
        var grid = new Grid { Width = 38, Height = 36 };
        var thumb = group.Items.Count > 0 ? _store.GetThumbnail(group.Items[0]) : null;

        if (group.IsStack)
        {
            // Back stacked card
            grid.Children.Add(new Border
            {
                Width = 30,
                Height = 30,
                CornerRadius = new CornerRadius(7),
                Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(40, 255, 255, 255)),
                RenderTransformOrigin = new System.Windows.Point(0.5, 0.5),
                RenderTransform = new RotateTransform(-7),
                Margin = new Thickness(-3, 0, 0, 0)
            });
        }

        var front = new Border
        {
            Width = 34,
            Height = 34,
            CornerRadius = new CornerRadius(8),
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(30, 255, 255, 255)),
            ClipToBounds = true
        };
        if (thumb is not null)
        {
            front.Child = new System.Windows.Controls.Image { Source = thumb, Stretch = Stretch.Uniform };
        }
        else
        {
            var fallbackGlyph = group.Items.FirstOrDefault()?.Kind switch
            {
                ShelfItemKind.WebUrl => "\uE774",
                ShelfItemKind.PlainText => "\uE8A5",
                _ => "\uE7C3"
            };
            front.Child = FluentUI.Glyph(fallbackGlyph, 16, FluentUI.SubtleTextBrush);
        }
        grid.Children.Add(front);

        if (group.IsStack)
        {
            var badge = new Border
            {
                Background = FluentUI.AccentBrush,
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(5, 0.5, 5, 0.5),
                HorizontalAlignment = System.Windows.HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, -3, -3, 0),
                Child = new TextBlock
                {
                    Text = group.Items.Count.ToString(),
                    Foreground = System.Windows.Media.Brushes.White,
                    FontSize = 9.5,
                    FontWeight = FontWeights.Bold
                }
            };
            grid.Children.Add(badge);
        }

        return grid;
    }

    private UIElement BuildRightRail()
    {
        var all = _store.AllItems;
        var filePaths = all.Where(i => i.HasValidFile && i.FilePath is not null).Select(i => i.FilePath!).ToList();
        bool hasFiles = filePaths.Count > 0;
        var images = all.Where(i => i.IsImage).ToList();
        bool hasImages = images.Count > 0;
        var matchingActions = hasFiles ? _store.CustomActions.Where(a => a.Matches(filePaths)).ToList() : [];

        var stack = new StackPanel();
        void AddRail(string glyph, string label, string help, Action onClick, bool destructive = false)
        {
            var btn = FluentUI.MakePillButton(glyph, label, help, onClick, destructive: destructive, height: 28);
            btn.Margin = new Thickness(0, 0, 0, 5);
            stack.Children.Add(btn);
        }

        if (hasFiles)
            AddRail("\uE890", "预览", "使用默认程序预览 (空格)", () => FileActions.OpenDefaultPreview(all));

        if (hasImages)
        {
            AddRail("\uE8C1", "OCR", "离线识别图片文字（自动复制并入架）", () => FileActions.RecognizeText(images, _store));
            AddRail("\uE718", "贴图", "钉在桌面悬浮对照（滚轮缩放）", () =>
            {
                if (images[0].FilePath is { } p) _onPinImage(p);
            });
            AddRail("\uEB9F", "图片 ▾", "图片标注 / 转格式 / 去 EXIF / 拼长图", () => OpenImageMenu(images));
        }

        if (hasFiles)
        {
            AddRail("\uE7B8", "打包", "一键打包为 ZIP", () => FileActions.CreateZipArchive(all, _store));
            if (matchingActions.Count > 0)
            {
                AddRail("\uE945", "动作 ▾", "运行自定义 PowerShell 动作", () =>
                {
                    var menu = new ContextMenu();
                    foreach (var act in matchingActions)
                    {
                        var captured = act;
                        AddMenuItem(menu, captured.Name, () => FileActions.RunCustomAction(captured, all, _store));
                    }
                    menu.IsOpen = true;
                });
            }
        }

        AddRail("\uE8C8", "复制", "复制全部到剪贴板", () => FileActions.CopyToClipboard(all));
        AddRail("\uE74D", "清空", "清空全部", () => _store.ClearAll(), destructive: true);
        return stack;
    }

    private void OpenGroupItemMenu(ShelfGroup group)
    {
        var items = group.Items;
        var menu = new ContextMenu();
        bool hasFiles = items.Any(i => i.HasValidFile);
        var images = items.Where(i => i.IsImage).ToList();

        if (hasFiles)
        {
            AddMenuItem(menu, "打开预览", () => FileActions.OpenDefaultPreview(items));
            if (images.Count > 0)
            {
                AddMenuItem(menu, "OCR 识别文字", () => FileActions.RecognizeText(images, _store));
                if (images[0].FilePath is { } firstImg)
                {
                    AddMenuItem(menu, "标注图片…", () => _onAnnotateImage(firstImg));
                    AddMenuItem(menu, "钉在桌面悬浮贴图", () => _onPinImage(firstImg));
                }
            }
            AddMenuItem(menu, "压缩为 ZIP", () => FileActions.CreateZipArchive(items, _store));
            menu.Items.Add(new Separator());
            AddMenuItem(menu, "在资源管理器中显示", () => FileActions.RevealInExplorer(items));
            AddMenuItem(menu, "复制文件路径", () => FileActions.CopyPaths(items));
        }

        AddMenuItem(menu, "复制到剪贴板", () => FileActions.CopyToClipboard(items));
        menu.Items.Add(new Separator());
        AddMenuItem(menu, "从架子移除", () => _store.RemoveGroup(group.Id));
        menu.IsOpen = true;
    }

    private void OpenImageMenu(List<ShelfItem> images)
    {
        var menu = new ContextMenu();
        if (images[0].FilePath is { } firstPath)
        {
            AddMenuItem(menu, "标注图片（红框 / 箭头 / 马赛克）", () => _onAnnotateImage(firstPath));
            menu.Items.Add(new Separator());
        }

        AddMenuItem(menu, "转为 JPEG（压缩体积）", () => FileActions.ProcessImages(images, ImageActionKind.ConvertToJpeg, _store));
        AddMenuItem(menu, "转为 PNG", () => FileActions.ProcessImages(images, ImageActionKind.ConvertToPng, _store));
        AddMenuItem(menu, "尺寸缩小 50%", () => FileActions.ProcessImages(images, ImageActionKind.ResizeHalf, _store));
        AddMenuItem(menu, "清除 EXIF 隐私信息", () => FileActions.StripExif(images, _store));

        if (images.Count >= 2)
        {
            menu.Items.Add(new Separator());
            AddMenuItem(menu, $"多图纵向拼成长图 ({images.Count} 张)", () => FileActions.StitchImagesVertically(images, _store));
        }

        menu.IsOpen = true;
    }

    private void OpenMoreMenu()
    {
        var menu = new ContextMenu();
        AddMenuItem(menu, "快捷截屏入架", _onCaptureScreenshot);
        AddMenuItem(menu, "从剪贴板添加", () => _store.ImportFromClipboard());

        if (_store.RecentHistory.Count > 0)
        {
            var sub = new MenuItem { Header = $"最近移除 / 恢复 ({_store.RecentHistory.Count})" };
            foreach (var h in _store.RecentHistory)
            {
                var id = h.Id;
                var mi = new MenuItem { Header = h.DisplayName };
                mi.Click += (_, _) => _store.RestoreFromHistory(id);
                sub.Items.Add(mi);
            }
            sub.Items.Add(new Separator());
            var clearH = new MenuItem { Header = "清空历史记录" };
            clearH.Click += (_, _) => _store.ClearHistory();
            sub.Items.Add(clearH);
            menu.Items.Add(sub);
        }

        if (!_store.IsEmpty)
        {
            menu.Items.Add(new Separator());
            AddMenuItem(menu, "在资源管理器中显示", () => FileActions.RevealInExplorer(_store.AllItems));
            AddMenuItem(menu, "复制文件路径", () => FileActions.CopyPaths(_store.AllItems));
            AddMenuItem(menu, "清空全部", () => _store.ClearAll());
        }

        menu.Items.Add(new Separator());
        AddMenuItem(menu, "偏好设置…", _onOpenSettings);
        AddMenuItem(menu, "检查更新…", _onCheckUpdates);
        AddMenuItem(menu, "退出 FileShelf", _onQuit);
        menu.IsOpen = true;
    }

    private void CheckAutoDockAfterMove()
    {
        var wa = SystemParameters.WorkArea;
        if (Left <= wa.Left + 8 || Left + Width >= wa.Right - 8)
            DockToNearestEdge();
    }

    private static void AddMenuItem(ContextMenu menu, string header, Action onClick)
    {
        var item = new MenuItem { Header = header };
        item.Click += (_, _) => onClick();
        menu.Items.Add(item);
    }
}
