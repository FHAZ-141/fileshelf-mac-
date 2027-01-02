using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace FileShelf.UI;

/// <summary>
/// Reusable Win11 Fluent / Liquid-Glass UI helpers (zero external packages):
/// - Rounded pill & circle controls with smooth hover glow and spring-like press scale
/// - Native Windows 10/11 Segoe Fluent Icons / Segoe MDL2 Assets glyph fallback
/// - Specular glass border gradient and subtle entrance animations
/// </summary>
internal static class FluentUI
{
    public static readonly System.Windows.Media.FontFamily IconFont =
        new("Segoe Fluent Icons, Segoe MDL2 Assets");

    public static readonly System.Windows.Media.FontFamily UiFont =
        new("Segoe UI Variable Text, Microsoft YaHei UI, Segoe UI");

    public static readonly System.Windows.Media.Color AccentColor =
        System.Windows.Media.Color.FromRgb(52, 146, 255);

    public static readonly System.Windows.Media.Brush AccentBrush =
        Freeze(new SolidColorBrush(AccentColor));

    public static readonly System.Windows.Media.Brush SpecularBorderBrush = Freeze(new LinearGradientBrush(
        System.Windows.Media.Color.FromArgb(95, 255, 255, 255),
        System.Windows.Media.Color.FromArgb(24, 255, 255, 255),
        new System.Windows.Point(0, 0),
        new System.Windows.Point(1, 1)));

    public static readonly System.Windows.Media.Brush DragHighlightBorderBrush =
        Freeze(new SolidColorBrush(System.Windows.Media.Color.FromArgb(235, 58, 156, 255)));

    public static readonly System.Windows.Media.Brush SubtleTextBrush =
        Freeze(new SolidColorBrush(System.Windows.Media.Color.FromArgb(175, 255, 255, 255)));

    public static TextBlock Glyph(string code, double size = 12, System.Windows.Media.Brush? foreground = null) => new()
    {
        Text = code,
        FontFamily = IconFont,
        FontSize = size,
        Foreground = foreground ?? System.Windows.Media.Brushes.White,
        VerticalAlignment = VerticalAlignment.Center,
        HorizontalAlignment = System.Windows.HorizontalAlignment.Center
    };

    public static Border MakeCircleIconButton(
        string glyph,
        string tooltip,
        Action onClick,
        bool active = false,
        double size = 24,
        double glyphSize = 10.5)
    {
        var normalColor = active
            ? System.Windows.Media.Color.FromArgb(72, 52, 146, 255)
            : System.Windows.Media.Color.FromArgb(28, 255, 255, 255);
        var hoverColor = active
            ? System.Windows.Media.Color.FromArgb(108, 52, 146, 255)
            : System.Windows.Media.Color.FromArgb(56, 255, 255, 255);

        var bg = new SolidColorBrush(normalColor);
        var icon = Glyph(glyph, glyphSize, active ? AccentBrush : System.Windows.Media.Brushes.White);

        var border = new Border
        {
            Width = size,
            Height = size,
            CornerRadius = new CornerRadius(size / 2),
            Background = bg,
            ToolTip = tooltip,
            Cursor = System.Windows.Input.Cursors.Hand,
            Margin = new Thickness(4, 0, 0, 0),
            Child = icon,
            RenderTransformOrigin = new System.Windows.Point(0.5, 0.5),
            RenderTransform = new ScaleTransform(1, 1)
        };

        AttachInteractiveFeel(border, bg, normalColor, hoverColor, onClick);
        return border;
    }

    public static Border MakePillButton(
        string glyph,
        string label,
        string tooltip,
        Action onClick,
        bool destructive = false,
        bool centered = false,
        double height = 28)
    {
        var normalColor = destructive
            ? System.Windows.Media.Color.FromArgb(40, 255, 76, 76)
            : System.Windows.Media.Color.FromArgb(30, 255, 255, 255);
        var hoverColor = destructive
            ? System.Windows.Media.Color.FromArgb(76, 255, 76, 76)
            : System.Windows.Media.Color.FromArgb(58, 255, 255, 255);
        var fg = destructive
            ? Freeze(new SolidColorBrush(System.Windows.Media.Color.FromRgb(255, 118, 118)))
            : System.Windows.Media.Brushes.White;

        var bg = new SolidColorBrush(normalColor);

        var content = new StackPanel
        {
            Orientation = System.Windows.Controls.Orientation.Horizontal,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = centered ? System.Windows.HorizontalAlignment.Center : System.Windows.HorizontalAlignment.Left
        };
        content.Children.Add(Glyph(glyph, 11.5, fg));
        content.Children.Add(new TextBlock
        {
            Text = label,
            FontFamily = UiFont,
            FontSize = 11.5,
            FontWeight = FontWeights.Medium,
            Foreground = fg,
            Margin = new Thickness(6, 0, 0, 0),
            VerticalAlignment = VerticalAlignment.Center
        });

        var border = new Border
        {
            Height = height,
            CornerRadius = new CornerRadius(height / 2),
            Padding = new Thickness(10, 0, 10, 0),
            Background = bg,
            BorderThickness = new Thickness(0.75),
            BorderBrush = Freeze(new SolidColorBrush(
                destructive
                    ? System.Windows.Media.Color.FromArgb(65, 255, 95, 95)
                    : System.Windows.Media.Color.FromArgb(32, 255, 255, 255))),
            ToolTip = tooltip,
            Cursor = System.Windows.Input.Cursors.Hand,
            Child = content,
            RenderTransformOrigin = new System.Windows.Point(0.5, 0.5),
            RenderTransform = new ScaleTransform(1, 1)
        };

        AttachInteractiveFeel(border, bg, normalColor, hoverColor, onClick);
        return border;
    }

    public static void AttachInteractiveFeel(
        Border target,
        SolidColorBrush animatedBg,
        System.Windows.Media.Color normalColor,
        System.Windows.Media.Color hoverColor,
        Action onClick)
    {
        target.MouseEnter += (_, _) =>
        {
            animatedBg.BeginAnimation(SolidColorBrush.ColorProperty,
                new ColorAnimation(hoverColor, TimeSpan.FromMilliseconds(120)));
        };
        target.MouseLeave += (_, _) =>
        {
            animatedBg.BeginAnimation(SolidColorBrush.ColorProperty,
                new ColorAnimation(normalColor, TimeSpan.FromMilliseconds(150)));
            AnimateScale(target, 1.0, 140);
        };
        target.MouseLeftButtonDown += (_, e) =>
        {
            e.Handled = true;
            AnimateScale(target, 0.93, 70);
        };
        target.MouseLeftButtonUp += (_, e) =>
        {
            e.Handled = true;
            AnimateScale(target, 1.0, 140);
            onClick();
        };
    }

    public static void AnimateScale(UIElement element, double to, double durationMs)
    {
        if (element.RenderTransform is not ScaleTransform st) return;
        var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
        var anim = new DoubleAnimation(to, TimeSpan.FromMilliseconds(durationMs)) { EasingFunction = ease };
        st.BeginAnimation(ScaleTransform.ScaleXProperty, anim);
        st.BeginAnimation(ScaleTransform.ScaleYProperty, anim);
    }

    public static void PlayEntranceAnimation(UIElement element, double fromOffsetY = 8, double durationMs = 180)
    {
        var tt = new TranslateTransform(0, fromOffsetY);
        element.RenderTransform = tt;
        element.Opacity = 0;

        var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
        element.BeginAnimation(UIElement.OpacityProperty,
            new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(durationMs)) { EasingFunction = ease });
        tt.BeginAnimation(TranslateTransform.YProperty,
            new DoubleAnimation(fromOffsetY, 0, TimeSpan.FromMilliseconds(durationMs)) { EasingFunction = ease });
    }

    private static T Freeze<T>(T freezable) where T : Freezable
    {
        if (freezable.CanFreeze) freezable.Freeze();
        return freezable;
    }
}
