using System.Windows.Interop;
using FileShelf.Native;

namespace FileShelf.Core;

public enum HotKeyAction
{
    ToggleShelf = 1,
    Screenshot = 2,
    ImportClipboard = 3
}

public sealed class HotKeyManager : IDisposable
{
    private const int EscapeHotKeyId = 99;
    private HwndSource? _messageWindow;
    private readonly HashSet<int> _registeredIds = [];
    private Action<HotKeyAction>? _onAction;
    private Action? _onEscape;
    private bool _escapeEnabled;

    public Dictionary<HotKeyAction, bool> Register(
        Dictionary<HotKeyAction, HotKeyBinding> bindings,
        Action<HotKeyAction> onAction)
    {
        EnsureMessageWindow();
        bool wasEscape = _escapeEnabled;
        var savedEsc = _onEscape;

        UnregisterAll();
        _onAction = onAction;

        var results = new Dictionary<HotKeyAction, bool>();
        IntPtr hwnd = _messageWindow!.Handle;

        foreach (var (action, binding) in bindings)
        {
            int id = (int)action;
            bool ok = Win32.RegisterHotKey(hwnd, id, binding.Modifiers | Win32.MOD_NOREPEAT, binding.VirtualKey);
            if (ok) _registeredIds.Add(id);
            results[action] = ok;
        }

        if (wasEscape && savedEsc is not null)
            SetTemporaryEscapeEnabled(true, savedEsc);

        return results;
    }

    public void SetTemporaryEscapeEnabled(bool enabled, Action? handler = null)
    {
        EnsureMessageWindow();
        IntPtr hwnd = _messageWindow!.Handle;

        if (enabled)
        {
            if (handler is not null) _onEscape = handler;
            if (_escapeEnabled) return;
            if (Win32.RegisterHotKey(hwnd, EscapeHotKeyId, Win32.MOD_NOREPEAT, 0x1B)) // VK_ESCAPE
            {
                _escapeEnabled = true;
            }
        }
        else if (_escapeEnabled)
        {
            Win32.UnregisterHotKey(hwnd, EscapeHotKeyId);
            _escapeEnabled = false;
        }
    }

    public void UnregisterAll()
    {
        if (_messageWindow is null) return;
        IntPtr hwnd = _messageWindow.Handle;
        SetTemporaryEscapeEnabled(false);
        foreach (int id in _registeredIds)
            Win32.UnregisterHotKey(hwnd, id);
        _registeredIds.Clear();
    }

    public void Dispose()
    {
        UnregisterAll();
        _messageWindow?.Dispose();
        _messageWindow = null;
    }

    private void EnsureMessageWindow()
    {
        if (_messageWindow is not null) return;
        var parameters = new HwndSourceParameters("FileShelfHotKeySink")
        {
            Width = 0,
            Height = 0,
            WindowStyle = 0
        };
        _messageWindow = new HwndSource(parameters);
        _messageWindow.AddHook(WndProc);
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == Win32.WM_HOTKEY)
        {
            int id = wParam.ToInt32();
            if (id == EscapeHotKeyId)
            {
                _onEscape?.Invoke();
                handled = true;
            }
            else if (Enum.IsDefined(typeof(HotKeyAction), id))
            {
                _onAction?.Invoke((HotKeyAction)id);
                handled = true;
            }
        }
        return IntPtr.Zero;
    }
}
