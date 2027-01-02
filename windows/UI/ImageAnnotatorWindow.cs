using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using FileShelf.Core;

namespace FileShelf.UI;

public enum AnnotateTool { Rectangle, Arrow, Brush, Mosaic }

public sealed class ImageAnnotatorWindow : Window
{
    private sealed class Stroke
    {
        public AnnotateTool Tool { get; init; }
        public System.Drawing.Color Color { get; init; }
        public float LineWidth { get; init; }
        public List<System.Windows.Point> NormPoints { get; } = [];
    }

    private readonly string _sourcePath;
    private readonly Bitmap _baseBitmap;
    private readonly Action<string, string> _onSaved;

    private readonly System.Windows.Controls.Image _previewImage;
    private readonly List<Stroke> _strokes = [];
    private Stroke? _activeStroke;
    private AnnotateTool _selectedTool = AnnotateTool.Rectangle;
    private System.Drawing.Color _selectedColor = System.Drawing.Color.FromArgb(245, 60, 60);

    public ImageAnnotatorWindow(string imagePath, Action<string, string> onSaved)
    {
        _sourcePath = imagePath;
        _baseBitmap = new Bitmap(imagePath);
        _onSaved = onSaved;

        Title = $"图片标注 — {Path.GetFileName(imagePath)}";
        Width = Math.Clamp(_baseBitmap.Width + 60, 560, 960);
        Height = Math.Clamp(_baseBitmap.Height + 120, 420, 720);
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Background = new SolidColorBrush(System.Windows.Media.Color.FromRgb(28, 30, 36));

        var root = new DockPanel();
        var toolbar = BuildToolbar();
        DockPanel.SetDock(toolbar, Dock.Top);
        root.Children.Add(toolbar);

        _previewImage = new System.Windows.Controls.Image
        {
            Stretch = Stretch.Uniform,
            Margin = new Thickness(14),
            Cursor = System.Windows.Input.Cursors.Cross
        };
        _previewImage.MouseLeftButtonDown += OnCanvasDown;
        _previewImage.MouseMove += OnCanvasMove;
        _previewImage.MouseLeftButtonUp += OnCanvasUp;
        root.Children.Add(_previewImage);

        Content = root;

        KeyDown += (_, e) =>
        {
            if (e.Key == Key.Z && (Keyboard.Modifiers & ModifierKeys.Control) != 0) Undo();
            else if (e.Key == Key.Escape) Close();
        };

        Closed += (_, _) => _baseBitmap.Dispose();
        RenderPreview();
    }

    private UIElement BuildToolbar()
    {
        var bar = new StackPanel
        {
            Orientation = System.Windows.Controls.Orientation.Horizontal,
            Margin = new Thickness(12, 8, 12, 8)
        };

        foreach (var (tool, label) in new[]
        {
            (AnnotateTool.Rectangle, "矩形"),
            (AnnotateTool.Arrow, "箭头"),
            (AnnotateTool.Brush, "画笔"),
            (AnnotateTool.Mosaic, "马赛克")
        })
        {
            var t = tool;
            var btn = new System.Windows.Controls.Button
            {
                Content = label,
                Margin = new Thickness(0, 0, 6, 0),
                Padding = new Thickness(10, 4, 10, 4)
            };
            btn.Click += (_, _) => _selectedTool = t;
            bar.Children.Add(btn);
        }

        foreach (var c in new[]
        {
            System.Drawing.Color.FromArgb(245, 60, 60),
            System.Drawing.Color.FromArgb(250, 198, 36),
            System.Drawing.Color.FromArgb(46, 142, 250),
            System.Drawing.Color.FromArgb(52, 198, 89)
        })
        {
            var col = c;
            var swatch = new System.Windows.Controls.Button
            {
                Width = 20,
                Height = 20,
                Margin = new Thickness(4, 0, 0, 0),
                Background = new SolidColorBrush(System.Windows.Media.Color.FromRgb(col.R, col.G, col.B)),
                BorderThickness = new Thickness(1)
            };
            swatch.Click += (_, _) => _selectedColor = col;
            bar.Children.Add(swatch);
        }

        var undoBtn = new System.Windows.Controls.Button { Content = "撤销 (Ctrl+Z)", Margin = new Thickness(16, 0, 6, 0), Padding = new Thickness(10, 4, 10, 4) };
        undoBtn.Click += (_, _) => Undo();
        bar.Children.Add(undoBtn);

        var saveBtn = new System.Windows.Controls.Button { Content = "完成入架", Margin = new Thickness(6, 0, 0, 0), Padding = new Thickness(12, 4, 12, 4) };
        saveBtn.Click += (_, _) => ExportAndClose();
        bar.Children.Add(saveBtn);

        return bar;
    }

    private System.Windows.Point? ToNormalized(System.Windows.Point pt)
    {
        if (_previewImage.ActualWidth <= 0 || _previewImage.ActualHeight <= 0) return null;
        double nx = Math.Clamp(pt.X / _previewImage.ActualWidth, 0, 1);
        double ny = Math.Clamp(pt.Y / _previewImage.ActualHeight, 0, 1);
        return new System.Windows.Point(nx, ny);
    }

    private void OnCanvasDown(object sender, MouseButtonEventArgs e)
    {
        var n = ToNormalized(e.GetPosition(_previewImage));
        if (n is null) return;
        _activeStroke = new Stroke
        {
            Tool = _selectedTool,
            Color = _selectedColor,
            LineWidth = _selectedTool == AnnotateTool.Brush ? 3.5f : 3.0f
        };
        _activeStroke.NormPoints.Add(n.Value);
        _previewImage.CaptureMouse();
    }

    private void OnCanvasMove(object sender, System.Windows.Input.MouseEventArgs e)
    {
        if (_activeStroke is null || e.LeftButton != MouseButtonState.Pressed) return;
        var n = ToNormalized(e.GetPosition(_previewImage));
        if (n is null) return;
        if (_activeStroke.Tool == AnnotateTool.Brush)
            _activeStroke.NormPoints.Add(n.Value);
        else if (_activeStroke.NormPoints.Count >= 2)
            _activeStroke.NormPoints[1] = n.Value;
        else
            _activeStroke.NormPoints.Add(n.Value);

        RenderPreview();
    }

    private void OnCanvasUp(object sender, MouseButtonEventArgs e)
    {
        if (_activeStroke is null) return;
        _previewImage.ReleaseMouseCapture();
        if (_activeStroke.NormPoints.Count >= 2)
            _strokes.Add(_activeStroke);
        _activeStroke = null;
        RenderPreview();
    }

    private void Undo()
    {
        if (_strokes.Count > 0)
        {
            _strokes.RemoveAt(_strokes.Count - 1);
            RenderPreview();
        }
    }

    private Bitmap RenderComposite()
    {
        var bmp = new Bitmap(_baseBitmap.Width, _baseBitmap.Height, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.DrawImage(_baseBitmap, 0, 0, bmp.Width, bmp.Height);

        foreach (var s in _strokes) DrawStroke(g, s, bmp.Width, bmp.Height);
        if (_activeStroke is not null) DrawStroke(g, _activeStroke, bmp.Width, bmp.Height);
        return bmp;
    }

    private void DrawStroke(Graphics g, Stroke s, int w, int h)
    {
        if (s.NormPoints.Count < 2) return;
        float scale = Math.Max(1f, Math.Min(w, h) / 500f);
        float lw = s.LineWidth * scale;
        PointF P(System.Windows.Point np) => new((float)(np.X * w), (float)(np.Y * h));

        var p1 = P(s.NormPoints[0]);
        var p2 = P(s.NormPoints[^1]);

        if (s.Tool == AnnotateTool.Rectangle)
        {
            using var pen = new System.Drawing.Pen(s.Color, lw);
            g.DrawRectangle(pen, Math.Min(p1.X, p2.X), Math.Min(p1.Y, p2.Y), Math.Abs(p2.X - p1.X), Math.Abs(p2.Y - p1.Y));
        }
        else if (s.Tool == AnnotateTool.Arrow)
        {
            using var pen = new System.Drawing.Pen(s.Color, lw)
            {
                StartCap = LineCap.Round,
                CustomEndCap = new AdjustableArrowCap(4.5f, 5.5f, true)
            };
            g.DrawLine(pen, p1, p2);
        }
        else if (s.Tool == AnnotateTool.Brush)
        {
            using var pen = new System.Drawing.Pen(s.Color, lw) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round };
            var pts = s.NormPoints.Select(P).ToArray();
            g.DrawLines(pen, pts);
        }
        else if (s.Tool == AnnotateTool.Mosaic)
        {
            var rect = Rectangle.Intersect(
                new Rectangle(0, 0, w, h),
                new Rectangle((int)Math.Min(p1.X, p2.X), (int)Math.Min(p1.Y, p2.Y), (int)Math.Abs(p2.X - p1.X), (int)Math.Abs(p2.Y - p1.Y)));
            if (rect.Width < 4 || rect.Height < 4) return;

            int block = Math.Max(8, Math.Min(w, h) / 55);
            int tw = Math.Max(1, rect.Width / block);
            int th = Math.Max(1, rect.Height / block);
            using var tiny = new Bitmap(tw, th);
            using (var tg = Graphics.FromImage(tiny))
            {
                tg.InterpolationMode = InterpolationMode.Low;
                tg.DrawImage(_baseBitmap, new Rectangle(0, 0, tw, th), rect, GraphicsUnit.Pixel);
            }
            var oldMode = g.InterpolationMode;
            g.InterpolationMode = InterpolationMode.NearestNeighbor;
            g.DrawImage(tiny, rect);
            g.InterpolationMode = oldMode;
        }
    }

    private void RenderPreview()
    {
        using var comp = RenderComposite();
        using var ms = new MemoryStream();
        comp.Save(ms, ImageFormat.Bmp);
        ms.Position = 0;
        var bi = new BitmapImage();
        bi.BeginInit();
        bi.CacheOption = BitmapCacheOption.OnLoad;
        bi.StreamSource = ms;
        bi.EndInit();
        bi.Freeze();
        _previewImage.Source = bi;
    }

    private void ExportAndClose()
    {
        try
        {
            var dir = ShelfStore.EnsureCacheDirectory();
            var stem = Path.GetFileNameWithoutExtension(_sourcePath);
            var shortId = Guid.NewGuid().ToString("N")[..4];
            var dest = Path.Combine(dir, $"{stem}-annotated-{shortId}.png");
            using var comp = RenderComposite();
            comp.Save(dest, ImageFormat.Png);
            _onSaved(dest, $"{stem}-已标注.png");
        }
        catch { }
        Close();
    }
}
