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
    private readonly Border _modeBar;
    private readonly Dictionary<ScreenshotMode, (Border Container, SolidColorBrush Bg)> _modeButtons = [];

    private System.Windows.Point? _dragStart;
    private Rect _currentRect;
    private IntPtr _hoveredWindowHandle;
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

    private Border BuildModeBar()
    {
        var panel = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
        foreach (var (mode, glyph, label) in new[]
        {
            (ScreenshotMode.Area, "\uE7A8", "区域"),
            (ScreenshotMode.Window, "\uE737", "窗口"),
            (ScreenshotMode.Fullscreen, "\uE7F4", "全屏"),
            (ScreenshotMode.Delayed3s, "\uE916", "延时3秒")
        })
        {
            var m = mode;
            var bg = new SolidColorBrush(System.Windows.Media.Color.FromArgb(24, 255, 255, 255));
            var content = new StackPanel
            {
                HorizontalAlignment = System.Windows.HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };
            content.Children.Add(FluentUI.Glyph(glyph, 14, System.Windows.Media.Brushes.White));
            content.Children.Add(new TextBlock
            {
                Text = label,
                FontFamily = FluentUI.UiFont,
                FontSize = 10.5,
                Foreground = System.Windows.Media.Brushes.White,
                HorizontalAlignment = System.Windows.HorizontalAlignment.Center,
                Margin = new Thickness(0, 3, 0, 0)
            });

            var item = new Border
            {
                Width = 74,
                Height = 46,
                CornerRadius = new CornerRadius(12),
                Margin = new Thickness(3, 0, 3, 0),
                Background = bg,
                Cursor = System.Windows.Input.Cursors.Hand,
                Child = content,
                RenderTransformOrigin = new System.Windows.Point(0.5, 0.5),
                RenderTransform = new ScaleTransform(1, 1)
            };
            item.MouseLeftButtonDown += (_, e) => { e.Handled = true; SwitchMode(m); };
            _modeButtons[m] = (item, bg);
            panel.Children.Add(item);
        }

        var closeBtn = FluentUI.MakeCircleIconButton("\uE711", "取消 (Esc)", Cancel, size: 28, glyphSize: 10);
        closeBtn.Margin = new Thickness(8, 0, 2, 0);
        panel.Children.Add(closeBtn);

        return new Border
        {
            CornerRadius = new CornerRadius(22),
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(215, 22, 24, 30)),
            BorderBrush = FluentUI.SpecularBorderBrush,
            BorderThickness = new Thickness(1),
            Padding = new Thickness(8, 7, 8, 7),
            Child = panel
        };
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
        foreach (var (m, pair) in _modeButtons)
        {
            bool sel = m == _mode;
            pair.Bg.Color = sel
                ? FluentUI.AccentColor
                : System.Windows.Media.Color.FromArgb(24, 255, 255, 255);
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
            if (_hoveredWindowHandle != IntPtr.Zero)
            {
                // Prefer off-screen PrintWindow capture so overlapping windows above the target
                // are not captured, with automatic fallback to frozen desktop crop.
                var captured = Win32.CaptureWindowPenetrating(_hoveredWindowHandle);
                if (captured is not null)
                    Finish(captured);
                else if (_hoveredWindowRect is { } rect)
                    Finish(CropPhysicalRect(rect));
                else
                    Finish(CropCurrentMonitor());
            }
            else if (_hoveredWindowRect is { } rect)
            {
                Finish(CropPhysicalRect(rect));
            }
            else
            {
                Finish(CropCurrentMonitor());
            }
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
        _hoveredWindowHandle = match.Handle;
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
