using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Forms;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using FileShelf.Core;
using FileShelf.Native;

namespace FileShelf.UI;

public sealed class ScreenshotOverlayWindow : Window
{
    private readonly Bitmap _frozenBitmap;
    private readonly Rectangle _virtualBounds;
    private readonly List<(IntPtr Handle, Rectangle Bounds)> _windows;
    private readonly Action<ScreenshotMode> _onModeChanged;
    private readonly Action<Bitmap?> _onCompleted;

    private ScreenshotMode _mode;
    private readonly Canvas _canvas;
    private readonly System.Windows.Shapes.Rectangle _selectionRect;
    private readonly Border _sizeBadge;
    private readonly TextBlock _sizeBadgeText;
    private readonly StackPanel _modeBar;
    private readonly Dictionary<ScreenshotMode, System.Windows.Controls.Button> _modeButtons = [];

    private System.Windows.Point? _dragStart;
    private Rect _currentRect;
    private Rectangle? _hoveredWindowRect;

    public ScreenshotOverlayWindow(
        ScreenshotMode initialMode,
        Action<ScreenshotMode> onModeChanged,
        Action<Bitmap?> onCompleted)
    {
        _mode = initialMode;
        _onModeChanged = onModeChanged;
        _onCompleted = onCompleted;

        _virtualBounds = SystemInformation.VirtualScreen;
        _frozenBitmap = CaptureVirtualScreen(_virtualBounds);
        _windows = Win32.GetVisibleTopLevelWindows((uint)Environment.ProcessId);

        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        Topmost = true;
        AllowsTransparency = false;
        Background = System.Windows.Media.Brushes.Black;
        Cursor = System.Windows.Input.Cursors.Cross;

        // Convert physical virtual bounds to WPF DIPs via primary screen DPI approximation;
        // on SourceInitialized we align accurately.
        Left = SystemParameters.VirtualScreenLeft;
        Top = SystemParameters.VirtualScreenTop;
        Width = SystemParameters.VirtualScreenWidth;
        Height = SystemParameters.VirtualScreenHeight;

        _canvas = new Canvas();

        var bgImage = new System.Windows.Controls.Image
        {
            Source = BitmapToSource(_frozenBitmap),
            Stretch = Stretch.Fill,
            Width = Width,
            Height = Height
        };
        _canvas.Children.Add(bgImage);

        var dimLayer = new System.Windows.Shapes.Rectangle
        {
            Width = Width,
            Height = Height,
            Fill = new SolidColorBrush(System.Windows.Media.Color.FromArgb(80, 0, 0, 0))
        };
        _canvas.Children.Add(dimLayer);

        _selectionRect = new System.Windows.Shapes.Rectangle
        {
            Stroke = System.Windows.Media.Brushes.White,
            StrokeThickness = 1.5,
            Fill = new SolidColorBrush(System.Windows.Media.Color.FromArgb(30, 56, 152, 255)),
            Visibility = Visibility.Collapsed
        };
        _canvas.Children.Add(_selectionRect);

        _sizeBadgeText = new TextBlock
        {
            Foreground = System.Windows.Media.Brushes.White,
            FontSize = 11,
            FontWeight = FontWeights.SemiBold
        };
        _sizeBadge = new Border
        {
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(195, 0, 0, 0)),
            CornerRadius = new CornerRadius(5),
            Padding = new Thickness(6, 2, 6, 2),
            Child = _sizeBadgeText,
            Visibility = Visibility.Collapsed
        };
        _canvas.Children.Add(_sizeBadge);

        _modeBar = BuildModeBar();
        Canvas.SetTop(_modeBar, 18);
        Canvas.SetLeft(_modeBar, Math.Max(20, (SystemParameters.PrimaryScreenWidth - 360) / 2 - SystemParameters.VirtualScreenLeft));
        _canvas.Children.Add(_modeBar);

        Content = _canvas;

        MouseLeftButtonDown += OnOverlayMouseDown;
        MouseMove += OnOverlayMouseMove;
        MouseLeftButtonUp += OnOverlayMouseUp;
        MouseRightButtonDown += (_, _) => Cancel();
        KeyDown += OnOverlayKeyDown;

        UpdateModeButtons();
    }

    private StackPanel BuildModeBar()
    {
        var border = new Border
        {
            CornerRadius = new CornerRadius(14),
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(215, 28, 30, 38)),
            BorderBrush = new SolidColorBrush(System.Windows.Media.Color.FromArgb(70, 255, 255, 255)),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(8, 6, 8, 6)
        };

        var panel = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
        foreach (var (mode, label) in new[]
        {
            (ScreenshotMode.Area, "区域 (1)"),
            (ScreenshotMode.Window, "窗口 (2)"),
            (ScreenshotMode.Fullscreen, "全屏 (3)"),
            (ScreenshotMode.Delayed3s, "延时3秒 (4)")
        })
        {
            var m = mode;
            var btn = new System.Windows.Controls.Button
            {
                Content = label,
                Margin = new Thickness(3, 0, 3, 0),
                Padding = new Thickness(10, 5, 10, 5),
                BorderThickness = new Thickness(0),
                FontSize = 11.5,
                Cursor = System.Windows.Input.Cursors.Hand
            };
            btn.Click += (_, e) => { e.Handled = true; SwitchMode(m); };
            _modeButtons[m] = btn;
            panel.Children.Add(btn);
        }

        var closeBtn = new System.Windows.Controls.Button
        {
            Content = "✕",
            Margin = new Thickness(6, 0, 0, 0),
            Width = 26,
            Height = 26,
            Foreground = System.Windows.Media.Brushes.White,
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(40, 255, 255, 255)),
            BorderThickness = new Thickness(0),
            Cursor = System.Windows.Input.Cursors.Hand
        };
        closeBtn.Click += (_, e) => { e.Handled = true; Cancel(); };
        panel.Children.Add(closeBtn);

        border.Child = panel;
        var host = new StackPanel();
        host.Children.Add(border);
        return host;
    }

    private void SwitchMode(ScreenshotMode newMode)
    {
        _mode = newMode;
        _onModeChanged(newMode);
        UpdateModeButtons();

        if (newMode == ScreenshotMode.Fullscreen)
        {
            var cropped = CropCurrentMonitor();
            Finish(cropped);
        }
        else if (newMode == ScreenshotMode.Delayed3s)
        {
            Hide();
            _ = Task.Delay(3000).ContinueWith(_ =>
            {
                Dispatcher.BeginInvoke(() =>
                {
                    var fresh = CaptureCurrentMonitorLive();
                    Finish(fresh);
                });
            });
        }
    }

    private void UpdateModeButtons()
    {
        foreach (var (m, btn) in _modeButtons)
        {
            bool sel = m == _mode;
            btn.Foreground = System.Windows.Media.Brushes.White;
            btn.Background = new SolidColorBrush(sel
                ? System.Windows.Media.Color.FromRgb(42, 132, 246)
                : System.Windows.Media.Color.FromArgb(30, 255, 255, 255));
        }
        Cursor = _mode == ScreenshotMode.Area ? System.Windows.Input.Cursors.Cross : System.Windows.Input.Cursors.Hand;
    }

    private void OnOverlayKeyDown(object sender, System.Windows.Input.KeyEventArgs e)
    {
        switch (e.Key)
        {
            case Key.Escape: Cancel(); break;
            case Key.D1: SwitchMode(ScreenshotMode.Area); break;
            case Key.D2: SwitchMode(ScreenshotMode.Window); break;
            case Key.D3: SwitchMode(ScreenshotMode.Fullscreen); break;
            case Key.D4: SwitchMode(ScreenshotMode.Delayed3s); break;
        }
    }

    private void OnOverlayMouseDown(object sender, MouseButtonEventArgs e)
    {
        if (IsOverModeBar(e.GetPosition(_canvas))) return;

        if (_mode == ScreenshotMode.Area)
        {
            _dragStart = e.GetPosition(_canvas);
            _currentRect = new Rect(_dragStart.Value, new System.Windows.Size(0, 0));
            _selectionRect.Visibility = Visibility.Visible;
            _sizeBadge.Visibility = Visibility.Visible;
            UpdateSelectionVisual();
        }
        else if (_mode == ScreenshotMode.Window)
        {
            UpdateHoveredWindow();
            if (_hoveredWindowRect is { } rect)
                Finish(CropPhysicalRect(rect));
            else
                Finish(CropCurrentMonitor());
        }
        else if (_mode == ScreenshotMode.Fullscreen)
        {
            Finish(CropCurrentMonitor());
        }
        else if (_mode == ScreenshotMode.Delayed3s)
        {
            SwitchMode(ScreenshotMode.Delayed3s);
        }
    }

    private void OnOverlayMouseMove(object sender, System.Windows.Input.MouseEventArgs e)
    {
        if (_mode == ScreenshotMode.Area && _dragStart is { } start && e.LeftButton == MouseButtonState.Pressed)
        {
            var cur = e.GetPosition(_canvas);
            _currentRect = new Rect(
                Math.Min(start.X, cur.X),
                Math.Min(start.Y, cur.Y),
                Math.Abs(cur.X - start.X),
                Math.Abs(cur.Y - start.Y));
            UpdateSelectionVisual();
        }
        else if (_mode == ScreenshotMode.Window)
        {
            UpdateHoveredWindow();
            if (_hoveredWindowRect is { } r)
            {
                double sx = Width / Math.Max(1, _virtualBounds.Width);
                double sy = Height / Math.Max(1, _virtualBounds.Height);
                _currentRect = new Rect(
                    (r.Left - _virtualBounds.Left) * sx,
                    (r.Top - _virtualBounds.Top) * sy,
                    r.Width * sx,
                    r.Height * sy);
                _selectionRect.Visibility = Visibility.Visible;
                _sizeBadge.Visibility = Visibility.Collapsed;
                UpdateSelectionVisual();
            }
        }
    }

    private void OnOverlayMouseUp(object sender, MouseButtonEventArgs e)
    {
        if (_mode != ScreenshotMode.Area || _dragStart is null) return;
        _dragStart = null;
        if (_currentRect.Width < 6 || _currentRect.Height < 6)
        {
            _selectionRect.Visibility = Visibility.Collapsed;
            _sizeBadge.Visibility = Visibility.Collapsed;
            return;
        }

        double sx = _virtualBounds.Width / Math.Max(1, Width);
        double sy = _virtualBounds.Height / Math.Max(1, Height);
        var physRect = new Rectangle(
            _virtualBounds.Left + (int)Math.Round(_currentRect.X * sx),
            _virtualBounds.Top + (int)Math.Round(_currentRect.Y * sy),
            Math.Max(2, (int)Math.Round(_currentRect.Width * sx)),
            Math.Max(2, (int)Math.Round(_currentRect.Height * sy)));

        Finish(CropPhysicalRect(physRect));
    }

    private bool IsOverModeBar(System.Windows.Point pt)
    {
        double left = Canvas.GetLeft(_modeBar);
        double top = Canvas.GetTop(_modeBar);
        var rect = new Rect(left, top, _modeBar.ActualWidth, _modeBar.ActualHeight);
        return rect.Contains(pt);
    }

    private void UpdateHoveredWindow()
    {
        if (!Win32.GetCursorPos(out var pt)) return;
        var p = new System.Drawing.Point(pt.X, pt.Y);
        var match = _windows.FirstOrDefault(w => w.Bounds.Contains(p));
        _hoveredWindowRect = match.Handle != IntPtr.Zero ? match.Bounds : null;
    }

    private void UpdateSelectionVisual()
    {
        Canvas.SetLeft(_selectionRect, _currentRect.X);
        Canvas.SetTop(_selectionRect, _currentRect.Y);
        _selectionRect.Width = _currentRect.Width;
        _selectionRect.Height = _currentRect.Height;

        _sizeBadgeText.Text = $"{(int)_currentRect.Width} × {(int)_currentRect.Height}";
        Canvas.SetLeft(_sizeBadge, _currentRect.X);
        Canvas.SetTop(_sizeBadge, Math.Max(4, _currentRect.Y - 24));
    }

    private Bitmap CropCurrentMonitor()
    {
        var screen = Win32.GetCursorPos(out var pt)
            ? Screen.FromPoint(new System.Drawing.Point(pt.X, pt.Y))
            : Screen.PrimaryScreen!;
        return CropPhysicalRect(screen.Bounds);
    }

    private static Bitmap CaptureCurrentMonitorLive()
    {
        var screen = Win32.GetCursorPos(out var pt)
            ? Screen.FromPoint(new System.Drawing.Point(pt.X, pt.Y))
            : Screen.PrimaryScreen!;
        return CaptureVirtualScreen(screen.Bounds);
    }

    private Bitmap CropPhysicalRect(Rectangle phys)
    {
        var rel = new Rectangle(
            phys.Left - _virtualBounds.Left,
            phys.Top - _virtualBounds.Top,
            phys.Width,
            phys.Height);
        var valid = Rectangle.Intersect(new Rectangle(0, 0, _frozenBitmap.Width, _frozenBitmap.Height), rel);
        if (valid.Width < 2 || valid.Height < 2)
            return (Bitmap)_frozenBitmap.Clone();
        return _frozenBitmap.Clone(valid, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
    }

    private void Finish(Bitmap? result)
    {
        Close();
        _frozenBitmap.Dispose();
        _onCompleted(result);
    }

    private void Cancel()
    {
        Close();
        _frozenBitmap.Dispose();
        _onCompleted(null);
    }

    private static Bitmap CaptureVirtualScreen(Rectangle bounds)
    {
        var bmp = new Bitmap(bounds.Width, bounds.Height, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        g.CopyFromScreen(bounds.Left, bounds.Top, 0, 0, bounds.Size, CopyPixelOperation.SourceCopy);
        return bmp;
    }

    private static BitmapImage BitmapToSource(Bitmap bmp)
    {
        using var ms = new MemoryStream();
        bmp.Save(ms, ImageFormat.Bmp);
        ms.Position = 0;
        var bi = new BitmapImage();
        bi.BeginInit();
        bi.CacheOption = BitmapCacheOption.OnLoad;
        bi.StreamSource = ms;
        bi.EndInit();
        bi.Freeze();
        return bi;
    }
}
