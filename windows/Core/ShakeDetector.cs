using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using System.Windows.Threading;
using FileShelf.Native;

namespace FileShelf.Core;

public enum ShelfTriggerReason
{
    Shake,
    ScreenEdge,
    ShiftKey
}

/// <summary>
/// Zero-permission Windows global drag gesture detector powered by WH_MOUSE_LL:
/// - Shake cursor while dragging
/// - Dwell near left/right screen edge while dragging
/// - Press Shift while dragging
/// Automatically ignores window titlebar move/resize (GUI_INMOVESIZE).
/// </summary>
public sealed class ShakeDetector : IDisposable
{
    public bool ShakeEnabled { get; set; } = true;
    public bool EdgeTriggerEnabled { get; set; } = true;
    public bool ShiftTriggerEnabled { get; set; } = true;

    public double MinSegmentPx { get; set; } = 18.0;
    public double ShakeWindowMs { get; set; } = 360.0;
    public int RequiredReversals { get; set; } = 3;
    public double EdgeThresholdPx { get; set; } = 8.0;
    public double EdgeDwellMs { get; set; } = 150.0;

    public event Action<ShelfTriggerReason>? Triggered;
    public event Action? TriggeredDragEnded;

    private const double ReversalDotThreshold = -0.45;
    private const double PauseResetMs = 300.0;
    private const double CooldownMs = 800.0;
    private const double EdgeVerticalMarginRatio = 0.15;

    private readonly Dispatcher _dispatcher;
    private readonly Win32.LowLevelMouseProc _hookProc;
    private IntPtr _hookHandle = IntPtr.Zero;

    private bool _isLeftButtonDown;
    private bool _hasMovedEnoughForDrag;
    private bool _hasTriggeredInCurrentDrag;
    private bool _shiftWasDownBeforeDrag;
    private Win32.POINT _mouseDownPoint;
    private long _lastTriggerTick;

    // Shake vector accumulation
    private Win32.POINT? _segmentAnchor;
    private (double dx, double dy)? _lastVector;
    private long _lastMoveTick;
    private readonly List<long> _reversalTicks = [];

    // Edge dwell & Shift poll timers (active ONLY during drag -> 0 idle CPU)
    private readonly DispatcherTimer _edgeDwellTimer;
    private readonly DispatcherTimer _shiftPollTimer;
    private bool _inEdgeZone;

    public ShakeDetector(Dispatcher dispatcher)
    {
        _dispatcher = dispatcher;
        _hookProc = HookCallback;

        _edgeDwellTimer = new DispatcherTimer(DispatcherPriority.Normal, dispatcher);
        _edgeDwellTimer.Tick += OnEdgeDwellTick;

        _shiftPollTimer = new DispatcherTimer(DispatcherPriority.Normal, dispatcher)
        {
            Interval = TimeSpan.FromMilliseconds(50)
        };
        _shiftPollTimer.Tick += OnShiftPollTick;
    }

    public void ApplySettings(SettingsData s)
    {
        ShakeEnabled = s.ShakeEnabled;
        MinSegmentPx = s.ShakeMinSegmentPx;
        ShakeWindowMs = s.ShakeWindowMs;
        RequiredReversals = s.ShakeRequiredReversals;
        EdgeTriggerEnabled = s.EdgeTriggerEnabled;
        EdgeThresholdPx = s.EdgeThresholdPx;
        EdgeDwellMs = s.EdgeDwellMs;
        ShiftTriggerEnabled = s.ShiftTriggerEnabled;
    }

    public void Start()
    {
        if (_hookHandle != IntPtr.Zero) return;
        using var proc = Process.GetCurrentProcess();
        using var mod = proc.MainModule;
        IntPtr hMod = Win32.GetModuleHandle(mod?.ModuleName);
        _hookHandle = Win32.SetWindowsHookEx(Win32.WH_MOUSE_LL, _hookProc, hMod, 0);
    }

    public void Stop()
    {
        if (_hookHandle != IntPtr.Zero)
        {
            Win32.UnhookWindowsHookEx(_hookHandle);
            _hookHandle = IntPtr.Zero;
        }
        ResetAllState();
    }

    public void Dispose() => Stop();

    private IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            int msg = wParam.ToInt32();
            if (msg == Win32.WM_LBUTTONDOWN || msg == Win32.WM_LBUTTONUP || msg == Win32.WM_MOUSEMOVE)
            {
                var info = Marshal.PtrToStructure<Win32.MSLLHOOKSTRUCT>(lParam);
                var pt = info.pt;
                _dispatcher.BeginInvoke(() => HandleMouseEvent(msg, pt));
            }
        }
        return Win32.CallNextHookEx(_hookHandle, nCode, wParam, lParam);
    }

    private void HandleMouseEvent(int msg, Win32.POINT pt)
    {
        if (msg == Win32.WM_LBUTTONDOWN)
        {
            _isLeftButtonDown = true;
            _hasMovedEnoughForDrag = false;
            _hasTriggeredInCurrentDrag = false;
            _mouseDownPoint = pt;
            _shiftWasDownBeforeDrag = Win32.IsKeyDown(Win32.VK_SHIFT);
            ResetMotionState();
            return;
        }

        if (msg == Win32.WM_LBUTTONUP)
        {
            bool didTrigger = _hasTriggeredInCurrentDrag;
            ResetAllState();
            if (didTrigger) TriggeredDragEnded?.Invoke();
            return;
        }

        if (msg != Win32.WM_MOUSEMOVE) return;
        if (!_isLeftButtonDown || _hasTriggeredInCurrentDrag) return;
        if (!ShakeEnabled && !EdgeTriggerEnabled && !ShiftTriggerEnabled) return;

        // Ignore native window dragging / resizing (Aero Shake).
        if (Win32.IsWindowMoveSizeInProgress())
        {
            ResetMotionState();
            return;
        }

        if (!_hasMovedEnoughForDrag)
        {
            double mdx = pt.X - _mouseDownPoint.X;
            double mdy = pt.Y - _mouseDownPoint.Y;
            double dist = Math.Sqrt(mdx * mdx + mdy * mdy);
            if (dist < 10.0) return;
            _hasMovedEnoughForDrag = true;
        }

        long now = Environment.TickCount64;
        if (now - _lastTriggerTick < CooldownMs) return;

        if (ShiftTriggerEnabled)
        {
            if (CheckShiftTrigger(now)) return;
            if (!_shiftPollTimer.IsEnabled) _shiftPollTimer.Start();
        }

        if (ShakeEnabled)
        {
            ProcessShake(pt, now);
        }

        if (!_hasTriggeredInCurrentDrag && EdgeTriggerEnabled)
        {
            ProcessEdgeDwell(pt);
        }
    }

    private void ProcessShake(Win32.POINT pt, long now)
    {
        if (_lastMoveTick > 0 && now - _lastMoveTick > PauseResetMs)
        {
            ResetShakeBuffer();
        }
        _lastMoveTick = now;

        if (_segmentAnchor is null)
        {
            _segmentAnchor = pt;
            return;
        }

        double dx = pt.X - _segmentAnchor.Value.X;
        double dy = pt.Y - _segmentAnchor.Value.Y;
        double dist = Math.Sqrt(dx * dx + dy * dy);
        if (dist < MinSegmentPx) return;

        var vec = (dx: dx / dist, dy: dy / dist);
        _segmentAnchor = pt;

        if (_lastVector is { } prev)
        {
            double dot = prev.dx * vec.dx + prev.dy * vec.dy;
            if (dot <= ReversalDotThreshold)
            {
                _reversalTicks.Add(now);
                _reversalTicks.RemoveAll(t => now - t > ShakeWindowMs);
                if (_reversalTicks.Count >= RequiredReversals)
                {
                    FireTrigger(ShelfTriggerReason.Shake, now);
                    return;
                }
            }
        }
        _lastVector = vec;
    }

    private void ProcessEdgeDwell(Win32.POINT pt)
    {
        bool inEdge = IsPointInActiveScreenEdge(pt);
        _inEdgeZone = inEdge;
        if (inEdge)
        {
            if (!_edgeDwellTimer.IsEnabled)
            {
                _edgeDwellTimer.Interval = TimeSpan.FromMilliseconds(Math.Max(60, EdgeDwellMs));
                _edgeDwellTimer.Start();
            }
        }
        else
        {
            _edgeDwellTimer.Stop();
        }
    }

    private void OnEdgeDwellTick(object? sender, EventArgs e)
    {
        _edgeDwellTimer.Stop();
        if (!_isLeftButtonDown || !EdgeTriggerEnabled || _hasTriggeredInCurrentDrag || !_inEdgeZone) return;
        if (Win32.IsWindowMoveSizeInProgress()) return;
        if (!Win32.GetCursorPos(out var pt) || !IsPointInActiveScreenEdge(pt)) return;
        FireTrigger(ShelfTriggerReason.ScreenEdge, Environment.TickCount64);
    }

    private void OnShiftPollTick(object? sender, EventArgs e)
    {
        if (!_isLeftButtonDown || !_hasMovedEnoughForDrag || !ShiftTriggerEnabled || _hasTriggeredInCurrentDrag)
        {
            _shiftPollTimer.Stop();
            return;
        }
        if (Win32.IsWindowMoveSizeInProgress()) return;
        long now = Environment.TickCount64;
        if (now - _lastTriggerTick < CooldownMs) return;
        CheckShiftTrigger(now);
    }

    private bool CheckShiftTrigger(long now)
    {
        bool shiftDown = Win32.IsKeyDown(Win32.VK_SHIFT);
        if (!shiftDown)
        {
            _shiftWasDownBeforeDrag = false;
            return false;
        }
        if (!_shiftWasDownBeforeDrag)
        {
            FireTrigger(ShelfTriggerReason.ShiftKey, now);
            return true;
        }
        return false;
    }

    private bool IsPointInActiveScreenEdge(Win32.POINT pt)
    {
        var screen = Screen.FromPoint(new System.Drawing.Point(pt.X, pt.Y));
        var b = screen.Bounds;
        double minY = b.Top + b.Height * EdgeVerticalMarginRatio;
        double maxY = b.Bottom - b.Height * EdgeVerticalMarginRatio;
        if (pt.Y < minY || pt.Y > maxY) return false;

        return pt.X <= b.Left + EdgeThresholdPx || pt.X >= b.Right - EdgeThresholdPx;
    }

    private void FireTrigger(ShelfTriggerReason reason, long now)
    {
        _hasTriggeredInCurrentDrag = true;
        _lastTriggerTick = now;
        ResetMotionState();
        Triggered?.Invoke(reason);
    }

    private void ResetAllState()
    {
        _isLeftButtonDown = false;
        _hasMovedEnoughForDrag = false;
        _hasTriggeredInCurrentDrag = false;
        ResetMotionState();
    }

    private void ResetMotionState()
    {
        ResetShakeBuffer();
        _inEdgeZone = false;
        _edgeDwellTimer.Stop();
        _shiftPollTimer.Stop();
    }

    private void ResetShakeBuffer()
    {
        _segmentAnchor = null;
        _lastVector = null;
        _lastMoveTick = 0;
        _reversalTicks.Clear();
    }
}
