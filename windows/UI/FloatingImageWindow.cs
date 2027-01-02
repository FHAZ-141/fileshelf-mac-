using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using FileShelf.Native;

namespace FileShelf.UI;

public sealed class FloatingImageWindow : Window
{
    private readonly string _sourcePath;
    private readonly BitmapImage _image;
    private readonly byte[] _pngBytes;
    private readonly double _baseWidth;
    private readonly double _baseHeight;
    private double _scale = 1.0;

    public FloatingImageWindow(string imagePath, Action<string, byte[]> onOcrRequested)
    {
        _sourcePath = imagePath;
        _pngBytes = File.ReadAllBytes(imagePath);

        _image = new BitmapImage();
        using (var ms = new MemoryStream(_pngBytes))
        {
            _image.BeginInit();
            _image.CacheOption = BitmapCacheOption.OnLoad;
            _image.StreamSource = ms;
            _image.EndInit();
            _image.Freeze();
        }

        double maxDim = 440;
        double fit = Math.Min(1.0, maxDim / Math.Max(1.0, Math.Max(_image.PixelWidth, _image.PixelHeight)));
        _baseWidth = Math.Max(80, Math.Round(_image.PixelWidth * fit));
        _baseHeight = Math.Max(80, Math.Round(_image.PixelHeight * fit));

        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        Topmost = true;
        AllowsTransparency = true;
        Background = System.Windows.Media.Brushes.Transparent;
        Width = _baseWidth;
        Height = _baseHeight;

        var imgControl = new System.Windows.Controls.Image
        {
            Source = _image,
            Stretch = Stretch.Fill
        };

        var border = new Border
        {
            CornerRadius = new CornerRadius(8),
            BorderBrush = new SolidColorBrush(System.Windows.Media.Color.FromArgb(180, 56, 152, 255)),
            BorderThickness = new Thickness(1.5),
            ClipToBounds = true,
            Child = imgControl
        };
        Content = border;

        var menu = new ContextMenu();
        var copyItem = new MenuItem { Header = "复制图片" };
        copyItem.Click += (_, _) => { try { System.Windows.Clipboard.SetImage(_image); } catch { } };
        menu.Items.Add(copyItem);

        var ocrItem = new MenuItem { Header = "OCR 识别文字" };
        ocrItem.Click += (_, _) => onOcrRequested(_sourcePath, _pngBytes);
        menu.Items.Add(ocrItem);

        menu.Items.Add(new Separator());
        var resetItem = new MenuItem { Header = "重置大小与透明度" };
        resetItem.Click += (_, _) => ResetTransform();
        menu.Items.Add(resetItem);

        var closeItem = new MenuItem { Header = "关闭贴图 (双击 / Esc)" };
        closeItem.Click += (_, _) => Close();
        menu.Items.Add(closeItem);
        ContextMenu = menu;

        SourceInitialized += (_, _) =>
        {
            var hwnd = new WindowInteropHelper(this).Handle;
            Win32.ApplyNonActivatingToolStyle(hwnd);
        };

        MouseLeftButtonDown += (_, e) =>
        {
            if (e.ClickCount == 2) { Close(); return; }
            try { DragMove(); } catch { }
        };

        MouseWheel += (_, e) =>
        {
            if ((Keyboard.Modifiers & ModifierKeys.Alt) != 0)
            {
                Opacity = Math.Clamp(Opacity + (e.Delta > 0 ? 0.06 : -0.06), 0.25, 1.0);
            }
            else
            {
                double factor = e.Delta > 0 ? 1.06 : 0.94;
                ApplyZoom(factor);
            }
        };

        KeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape) Close();
        };
    }

    public void ShowNearCursor()
    {
        if (Win32.GetCursorPos(out var pt))
        {
            var wa = SystemParameters.WorkArea;
            Left = Math.Clamp(pt.X - Width / 2, wa.Left + 12, Math.Max(wa.Left + 12, wa.Right - Width - 12));
            Top = Math.Clamp(pt.Y - Height / 2, wa.Top + 12, Math.Max(wa.Top + 12, wa.Bottom - Height - 12));
        }
        Show();
    }

    private void ApplyZoom(double factor)
    {
        double next = Math.Clamp(_scale * factor, 0.25, 3.0);
        if (Math.Abs(next - _scale) < 0.001) return;
        _scale = next;
        double cx = Left + Width / 2;
        double cy = Top + Height / 2;
        Width = Math.Max(60, Math.Round(_baseWidth * _scale));
        Height = Math.Max(60, Math.Round(_baseHeight * _scale));
        Left = cx - Width / 2;
        Top = cy - Height / 2;
    }

    private void ResetTransform()
    {
        _scale = 1.0;
        Opacity = 1.0;
        double cx = Left + Width / 2;
        double cy = Top + Height / 2;
        Width = _baseWidth;
        Height = _baseHeight;
        Left = cx - Width / 2;
        Top = cy - Height / 2;
    }
}
