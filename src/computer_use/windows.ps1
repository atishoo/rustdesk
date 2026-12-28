param(
    [Parameter(Mandatory = $true)]
    [string]$OperationPath
)
if ([Console]::ReadLine() -ne "run") { exit 1 }
# Adapted from Open Computer Use (d6958b09). See OpenComputerUse-LICENSE.txt.

$ErrorActionPreference = "Stop"
$DefaultTextLimit = 500
$AccessibilityTreeMaxNodeCount = 1200
$AccessibilityTreeMaxDepth = 64
$AccessibilityDiscoveryBudgetMs = 3000
$AccessibilityTreeBudgetMs = 8000
$MinimumScreenshotDimension = 64
$MinimumScreenshotArea = 20000
$HangProbeTimeoutMs = 1000
$PayloadShare = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Drawing

Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class OCUWin32 {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [DllImport("user32.dll")]
    public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);

    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern int GetSystemMetrics(int index);

    [DllImport("dwmapi.dll")]
    public static extern int DwmGetWindowAttribute(IntPtr hWnd, int attribute, out int value, int valueSize);

    public class TopWindow {
        public IntPtr Handle, Owner, ContentHandle;
        public uint ProcessId, HostProcessId;
        public bool Enabled, Hosted;
        public string Title;
    }

    private delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr parameter);
    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr parameter);
    [DllImport("user32.dll")]
    private static extern IntPtr GetWindow(IntPtr hwnd, uint command);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string className, string title);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr hwnd, System.Text.StringBuilder text, int size);

    // Visible top-level windows in z-order, topmost first. A UWP app's window is an ApplicationFrameWindow that
    // belongs to ApplicationFrameHost.exe; it is reported under the pid of the app whose CoreWindow it hosts.
    public static System.Collections.Generic.List<TopWindow> TopLevelWindows() {
        System.Collections.Generic.List<TopWindow> windows = new System.Collections.Generic.List<TopWindow>();
        EnumWindows(delegate(IntPtr hwnd, IntPtr parameter) {
            if (!IsWindowVisible(hwnd)) return true;
            TopWindow window = new TopWindow();
            window.Handle = hwnd;
            window.Owner = GetWindow(hwnd, 4 /* GW_OWNER */);
            window.Enabled = IsWindowEnabled(hwnd);
            GetWindowThreadProcessId(hwnd, out window.ProcessId);
            window.HostProcessId = window.ProcessId;
            // Do not reinterpret an ordinary window just because it has a child with this class name.
            if (ClassName(hwnd) == "ApplicationFrameWindow") {
                IntPtr core = FindWindowEx(hwnd, IntPtr.Zero, "Windows.UI.Core.CoreWindow", null);
                uint corePid;
                if (core != IntPtr.Zero && GetWindowThreadProcessId(core, out corePid) != 0 && corePid != 0) {
                    window.Hosted = corePid != window.ProcessId;
                    window.ContentHandle = core;
                    window.ProcessId = corePid;
                }
            }
            System.Text.StringBuilder title = new System.Text.StringBuilder(512);
            GetWindowText(hwnd, title, title.Capacity);
            window.Title = title.ToString();
            windows.Add(window);
            return true;
        }, IntPtr.Zero);
        return windows;
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);

    [DllImport("gdi32.dll")]
    private static extern uint GetPixel(IntPtr hdc, int x, int y);

    public static bool PrintWindowWithContent(IntPtr hwnd, IntPtr hdc, int width, int height) {
        // PrintWindow can succeed without painting. Compare samples from the actual DC.
        const int grid = 8;
        uint[,] before = new uint[grid, grid];
        for (int y = 0; y < grid; y++) {
            for (int x = 0; x < grid; x++) {
                before[y, x] = GetPixel(hdc, (2 * x + 1) * width / (2 * grid), (2 * y + 1) * height / (2 * grid));
            }
        }
        if (!PrintWindow(hwnd, hdc, 2 /* PW_RENDERFULLCONTENT */)) return false;
        for (int y = 0; y < grid; y++) {
            for (int x = 0; x < grid; x++) {
                uint after = GetPixel(hdc, (2 * x + 1) * width / (2 * grid), (2 * y + 1) * height / (2 * grid));
                if (before[y, x] != uint.MaxValue && after != uint.MaxValue && after != before[y, x]) return true;
            }
        }
        return false;
    }

    [DllImport("user32.dll")]
    public static extern bool IsWindowEnabled(IntPtr hwnd);

    [DllImport("user32.dll")]
    public static extern bool IsChild(IntPtr parent, IntPtr child);

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);

    [DllImport("user32.dll")]
    private static extern IntPtr GetKeyboardLayout(uint thread);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern short VkKeyScanExW(char symbol, IntPtr layout);

    public static int ShortcutKey(IntPtr window, char symbol) {
        uint owner;
        uint thread = GetWindowThreadProcessId(window, out owner);
        if (thread == 0) return -1;
        IntPtr layout = GetKeyboardLayout(thread);
        if (layout == IntPtr.Zero) return -1;
        return VkKeyScanExW(symbol, layout);
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr hwnd, System.Text.StringBuilder name, int count);

    [StructLayout(LayoutKind.Sequential)]
    private struct GUITHREADINFO {
        public int cbSize, flags;
        public IntPtr hwndActive, hwndFocus, hwndCapture, hwndMenuOwner, hwndMoveSize, hwndCaret;
        public RECT rcCaret;
    }

    [DllImport("user32.dll")]
    private static extern bool GetGUIThreadInfo(uint threadId, ref GUITHREADINFO info);

    // The window with keyboard focus on the target window's own GUI thread, or zero when that thread has none.
    public static IntPtr FocusedWindow(IntPtr window) {
        uint pid;
        uint thread = GetWindowThreadProcessId(window, out pid);
        GUITHREADINFO info = new GUITHREADINFO();
        info.cbSize = Marshal.SizeOf(typeof(GUITHREADINFO));
        if (thread == 0 || !GetGUIThreadInfo(thread, ref info)) return IntPtr.Zero;
        uint focusPid;
        if (info.hwndFocus == IntPtr.Zero || GetWindowThreadProcessId(info.hwndFocus, out focusPid) == 0 || focusPid != pid)
            return IntPtr.Zero;
        return info.hwndFocus;
    }

    public static string ClassName(IntPtr hwnd) {
        StringBuilder name = new StringBuilder(256);
        return GetClassName(hwnd, name, name.Capacity) > 0 ? name.ToString() : "";
    }

    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")]
    public static extern int GetWindowLong(IntPtr hwnd, int index);

    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW", CharSet = CharSet.Unicode, ExactSpelling = true)]
    public static extern IntPtr SendTextMessageTimeout(IntPtr hWnd, uint msg, IntPtr wParam, string lParam, uint flags, uint timeout, out IntPtr result);

    [DllImport("user32.dll")]
    private static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")]
    private static extern bool IsHungAppWindow(IntPtr hWnd);
    [DllImport("kernel32.dll", EntryPoint = "SetLastError")]
    private static extern void ClearLastError(uint error);
    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SendMessageTimeout(IntPtr hWnd, UInt32 msg, IntPtr wParam, IntPtr lParam, uint flags, uint timeout, out IntPtr result);

    // A window whose thread has stopped pumping messages: Windows already flags it hung, or it does not answer
    // WM_NULL within timeoutMs. A handle that is no longer a window is not called hung.
    public static bool IsHung(IntPtr hWnd, uint timeoutMs) {
        IntPtr result;
        if (!IsWindow(hWnd)) return false;
        if (IsHungAppWindow(hWnd)) return true;
        ClearLastError(0);
        if (SendMessageTimeout(hWnd, 0 /* WM_NULL */, IntPtr.Zero, IntPtr.Zero,
            0x0022 /* SMTO_ABORTIFHUNG | SMTO_ERRORONEXIT */, timeoutMs, out result) != IntPtr.Zero) return false;
        int error = Marshal.GetLastWin32Error();
        if (error == 0 || error == 1460 /* ERROR_TIMEOUT */) return true;
        // A rejected probe (e.g. UIPI) is not evidence that the app hung.
        throw new System.ComponentModel.Win32Exception(error, "Window response probe failed");
    }

    [DllImport("user32.dll")]
    public static extern bool SetProcessDpiAwarenessContext(IntPtr value);

    [DllImport("user32.dll")]
    public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr value);

    [DllImport("user32.dll")]
    public static extern IntPtr GetThreadDpiAwarenessContext();
    [DllImport("user32.dll")]
    public static extern int GetAwarenessFromDpiAwarenessContext(IntPtr context);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern IntPtr GetShellWindow();

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct Display {
        public int Size;
        public RECT Bounds, Work;
        public uint Primary;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string Device;
    }
    private delegate bool MonitorProc(IntPtr monitor, IntPtr dc, IntPtr clip, IntPtr data);
    [DllImport("user32.dll")]
    private static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, MonitorProc callback, IntPtr data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool GetMonitorInfo(IntPtr monitor, ref Display info);
    public static List<Display> Displays() {
        var displays = new List<Display>();
        if (!EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, delegate(IntPtr monitor, IntPtr dc, IntPtr clip, IntPtr data) {
            var info = new Display { Size = Marshal.SizeOf(typeof(Display)) };
            if (!GetMonitorInfo(monitor, ref info)) return false;
            displays.Add(info);
            return true;
        }, IntPtr.Zero)) throw new InvalidOperationException("Cannot enumerate displays.");
        displays.Sort((a, b) => String.CompareOrdinal(a.Device, b.Device));
        return displays;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct POINT { public int X, Y; }
    [DllImport("user32.dll")]
    private static extern IntPtr WindowFromPoint(POINT point);
    [DllImport("user32.dll")]
    private static extern bool GetClipCursor(out RECT bounds);
    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int key);
    [StructLayout(LayoutKind.Sequential)]
    private struct MOUSEINPUT {
        public int X, Y, Data;
        public uint Flags, Time;
        public UIntPtr Extra;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct KEYBDINPUT {
        public ushort Key, Scan;
        public uint Flags, Time;
        public UIntPtr Extra;
    }
    [StructLayout(LayoutKind.Explicit)]
    private struct InputData {
        [FieldOffset(0)] public MOUSEINPUT Mouse;
        [FieldOffset(0)] public KEYBDINPUT Key;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct INPUT { public uint Type; public InputData Data; }
    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint count, INPUT[] events, int size);

    // Queue down/up together so even a script timeout cannot interrupt a drag or chord.
    public class DesktopInput {
        private readonly List<INPUT> events = new List<INPUT>();
        private readonly int x0 = GetSystemMetrics(76), y0 = GetSystemMetrics(77);
        private readonly int width = GetSystemMetrics(78), height = GetSystemMetrics(79);

        private void Mouse(uint flags, int x = 0, int y = 0, int data = 0) {
            var e = new INPUT();
            e.Data.Mouse = new MOUSEINPUT { X = x, Y = y, Flags = flags, Data = data };
            events.Add(e);
        }
        private void Move(int x, int y) {
            // Absolute virtual desktop coordinates specify the centre of the physical pixel.
            Mouse(0xC001 | 0x2000 /* MOVE_NOCOALESCE */,
                  (int)(((long)(x - x0) * 65536 + 32768) / width),
                  (int)(((long)(y - y0) * 65536 + 32768) / height));
        }
        public uint PointOwner(int x, int y) {
            RECT clip;
            uint owner;
            if (width <= 0 || height <= 0 || width > 65536 || height > 65536 ||
                !GetClipCursor(out clip) || x < clip.Left || x >= clip.Right || y < clip.Top || y >= clip.Bottom ||
                GetWindowThreadProcessId(WindowFromPoint(new POINT { X = x, Y = y }), out owner) == 0)
                throw new InvalidOperationException("background_unavailable: the desktop point is inaccessible.");
            return owner;
        }
        public void Pointer(string tool, int x, int y, int endX, int endY, string button, int count, string direction, double pages) {
            Move(x, y);
            if (tool == "move") return;
            if (tool == "drag") {
                Mouse(2);
                for (int i = 1; i <= 24; ++i) Move(x + (endX - x) * i / 24, y + (endY - y) * i / 24);
                Mouse(4);
            } else if (tool == "click") {
                uint down = button == "left" ? 2u : button == "right" ? 8u : button == "middle" ? 32u : 0u;
                if (down == 0 || count < 1 || count > 3) throw new ArgumentException("Invalid button or count.");
                for (int i = 0; i < count; i++) { Mouse(down); Mouse(down * 2); }
            } else if (tool == "scroll") {
                bool horizontal = direction == "left" || direction == "right";
                if (!(pages >= 0.1 && pages <= 10) || (!horizontal && direction != "up" && direction != "down"))
                    throw new ArgumentException("Invalid scroll direction or pages.");
                int delta = (direction == "up" || direction == "right") ? 120 : -120;
                for (int i = 0; i < (int)Math.Round(pages * 10); ++i) Mouse(horizontal ? 0x1000u : 0x800u, data: delta);
            } else throw new ArgumentException("Unsupported desktop action.");
        }
        private void Key(ushort key, ushort scan, uint flags) {
            var e = new INPUT { Type = 1 };
            e.Data.Key = new KEYBDINPUT { Key = key, Scan = scan, Flags = flags };
            events.Add(e);
        }
        public void Text(string text) {
            foreach (char c in text) { Key(0, c, 4); Key(0, c, 6); } // KEYEVENTF_UNICODE takes UTF-16 units.
        }
        public void Chord(ushort[] keys) {
            for (int i = 0; i < keys.Length * 2; ++i) {
                bool up = i >= keys.Length;
                ushort k = keys[up ? keys.Length * 2 - i - 1 : i];
                bool extended = (k >= 0x21 && k <= 0x28) || (k >= 0x2C && k <= 0x2E) || k == 0x5B;
                Key(k, 0, (extended ? 1u : 0u) | (up ? 2u : 0u));
            }
        }
        public void Submit() {
            foreach (int k in new int[] { 1, 2, 4, 16, 17, 18, 91, 92 }) {
                if (GetAsyncKeyState(k) < 0) throw new InvalidOperationException("background_unavailable: a button or modifier is already held.");
            }
            int size = Marshal.SizeOf(typeof(INPUT));
            uint sent = SendInput((uint)events.Count, events.ToArray(), size);
            if (sent == 0) throw new InvalidOperationException("background_unavailable: Windows refused input.");
            if (sent == events.Count) return;

            // Release just the unmatched presses in the inserted prefix. Never replay an action.
            var releases = new Stack<INPUT>();
            for (int i = 0; i < sent; ++i) {
                INPUT e = events[i];
                if (e.Type == 1) {
                    if ((e.Data.Key.Flags & 2) == 0) { e.Data.Key.Flags |= 2; releases.Push(e); }
                    else releases.Pop();
                } else if ((e.Data.Mouse.Flags & 0x2A) != 0) {
                    e.Data.Mouse.Flags *= 2;
                    releases.Push(e);
                } else if ((e.Data.Mouse.Flags & 0x54) != 0) releases.Pop();
            }
            bool released = true;
            foreach (INPUT e in releases) released &= SendInput(1, new INPUT[] { e }, size) == 1;
            throw new InvalidOperationException(released ? "action_unverified: Windows accepted only part of the input."
                                                        : "action_unverified: Windows could not release every button or key.");
        }
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr OpenProcess(uint access, bool inherit, uint processId);
    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool GetTokenInformation(IntPtr token, int infoClass, IntPtr info, int length, out int returned);
    [DllImport("advapi32.dll")]
    private static extern IntPtr GetSidSubAuthorityCount(IntPtr sid);
    [DllImport("advapi32.dll")]
    private static extern IntPtr GetSidSubAuthority(IntPtr sid, uint index);

    // The process's mandatory integrity level (0x2000 medium, 0x3000 high, 0x4000 system), or -1 if unreadable.
    public static int IntegrityLevel(uint processId) {
        IntPtr process = OpenProcess(0x1000 /* PROCESS_QUERY_LIMITED_INFORMATION */, false, processId);
        if (process == IntPtr.Zero) return -1;
        IntPtr token = IntPtr.Zero, buffer = IntPtr.Zero;
        try {
            if (!OpenProcessToken(process, 0x0008 /* TOKEN_QUERY */, out token)) return -1;
            int length;
            GetTokenInformation(token, 25 /* TokenIntegrityLevel */, IntPtr.Zero, 0, out length);
            if (length <= 0) return -1;
            buffer = Marshal.AllocHGlobal(length);
            if (!GetTokenInformation(token, 25, buffer, length, out length)) return -1;
            IntPtr sid = Marshal.ReadIntPtr(buffer); // TOKEN_MANDATORY_LABEL.Label.Sid
            int count = Marshal.ReadByte(GetSidSubAuthorityCount(sid));
            return count == 0 ? -1 : Marshal.ReadInt32(GetSidSubAuthority(sid, (uint)(count - 1)));
        } finally {
            if (buffer != IntPtr.Zero) Marshal.FreeHGlobal(buffer);
            if (token != IntPtr.Zero) CloseHandle(token);
            CloseHandle(process);
        }
    }
}
"@

$EM_REPLACESEL = 0x00C2
$GWL_STYLE = -16
$ES_READONLY = 0x0800

# Screenshot coordinates, UIA bounding rectangles and the windowBounds recorded in
# the operation file are physical pixels, while a DPI-unaware PowerShell process
# reports virtualized metrics from GetSystemMetrics/GetWindowRect. That mismatch
# makes the capturable-window checks reject windows sitting outside the
# virtualized screen and shifts every screenshot coordinate, so pin the process to
# the physical coordinate space before any bounds check runs.
$DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = [IntPtr](-4)
try { [void][OCUWin32]::SetProcessDpiAwarenessContext($DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) } catch { }
# The host may already have selected process awareness. A thread override must
# succeed; silently using virtualized coordinates can target another location.
$previousDpi = [OCUWin32]::SetThreadDpiAwarenessContext($DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
if ($previousDpi -eq [IntPtr]::Zero -or
    [OCUWin32]::GetAwarenessFromDpiAwarenessContext([OCUWin32]::GetThreadDpiAwarenessContext()) -ne 2) {
    throw "Cannot establish per-monitor physical coordinates for the Windows bridge."
}

function New-Frame($x, $y, $width, $height) {
    if ($width -lt 0 -or $height -lt 0) {
        return $null
    }
    [pscustomobject]@{
        x = [double]$x
        y = [double]$y
        width = [double]$width
        height = [double]$height
    }
}

function Get-WindowRectFrame([IntPtr]$hwnd) {
    $rect = New-Object OCUWin32+RECT
    if ([OCUWin32]::GetWindowRect($hwnd, [ref]$rect)) {
        return New-Frame $rect.Left $rect.Top ($rect.Right - $rect.Left) ($rect.Bottom - $rect.Top)
    }
    return $null
}

function Get-VirtualScreenFrame {
    $x = [OCUWin32]::GetSystemMetrics(76)
    $y = [OCUWin32]::GetSystemMetrics(77)
    $width = [OCUWin32]::GetSystemMetrics(78)
    $height = [OCUWin32]::GetSystemMetrics(79)
    if ($width -le 0 -or $height -le 0) {
        return $null
    }
    return New-Frame $x $y $width $height
}

function Test-FrameIntersectsVirtualScreen($frame) {
    if ($null -eq $frame) {
        return $false
    }
    $virtualScreen = Get-VirtualScreenFrame
    if ($null -eq $virtualScreen) {
        return $false
    }
    return (
        $frame.x -lt ($virtualScreen.x + $virtualScreen.width) -and
        ($frame.x + $frame.width) -gt $virtualScreen.x -and
        $frame.y -lt ($virtualScreen.y + $virtualScreen.height) -and
        ($frame.y + $frame.height) -gt $virtualScreen.y
    )
}

function Test-CapturableFrame($frame) {
    if ($null -eq $frame) {
        return $false
    }
    if ($frame.width -lt $MinimumScreenshotDimension -or $frame.height -lt $MinimumScreenshotDimension) {
        return $false
    }
    if (($frame.width * $frame.height) -lt $MinimumScreenshotArea) {
        return $false
    }
    return Test-FrameIntersectsVirtualScreen $frame
}

function Get-CapturableWindowFrame([IntPtr]$hwnd) {
    if ($hwnd -eq [IntPtr]::Zero) {
        return $null
    }
    if (-not [OCUWin32]::IsWindowVisible($hwnd) -or [OCUWin32]::IsIconic($hwnd)) {
        return $null
    }
    try {
        [int]$cloaked = 0
        $result = [OCUWin32]::DwmGetWindowAttribute($hwnd, 14, [ref]$cloaked, 4)
        if ($result -ne 0 -or $cloaked -ne 0) {
            return $null
        }
    } catch {
        # An unknown DWM visibility state is not a trustworthy screenshot
        # source. Keep the accessibility tree, but fail closed for the image.
        return $null
    }
    $frame = Get-WindowRectFrame $hwnd
    if (-not (Test-CapturableFrame $frame)) {
        return $null
    }
    return $frame
}

function Get-ElementFrame($element, $windowBounds) {
    try {
        $rect = $element.Current.BoundingRectangle
        if ($rect.IsEmpty -or $rect.Width -le 0 -or $rect.Height -le 0) {
            return $null
        }
        if ($null -ne $windowBounds) {
            return New-Frame ($rect.X - $windowBounds.x) ($rect.Y - $windowBounds.y) $rect.Width $rect.Height
        }
        return New-Frame $rect.X $rect.Y $rect.Width $rect.Height
    } catch {
        return $null
    }
}

function Get-FrameCenter($frame) {
    if ($null -eq $frame -or $frame.width -le 0 -or $frame.height -le 0) { return $null }
    return @{ x = $frame.x + $frame.width / 2; y = $frame.y + $frame.height / 2 }
}

function Assert-UsableWindowBounds($windowBounds) {
    if (-not (Test-CapturableFrame $windowBounds)) {
        throw "No usable screenshot coordinates are available. Restore a visible, non-minimized, on-screen window and run get_app_state again."
    }
}

function Assert-CurrentWindowBounds([IntPtr]$hwnd, $expected) {
    Assert-UsableWindowBounds $expected
    $current = Get-CapturableWindowFrame $hwnd
    foreach ($field in @("x", "y", "width", "height")) {
        if ($null -eq $current -or [double]$current.$field -ne [double]$expected.$field) {
            throw "Window geometry changed; run get_app_state before coordinate input."
        }
    }
}

function Assert-UnchangedForeground([IntPtr]$foreground) {
    if ([OCUWin32]::GetForegroundWindow() -ne $foreground) {
        throw "foreground_changed: action may have been partly delivered; observe before retrying"
    }
}

# A native edit child has an HWND that identifies the actual text receiver.
function Get-FocusedEditHandle([IntPtr]$hwnd) {
    $focus = [OCUWin32]::FocusedWindow($hwnd)
    if ($focus -ne [IntPtr]::Zero -and [OCUWin32]::IsChild($hwnd, $focus) -and
        [OCUWin32]::IsWindowEnabled($focus) -and [OCUWin32]::IsWindowVisible($focus) -and
        (Test-EditWindowClass ([OCUWin32]::ClassName($focus)))) {
        return $focus
    }
    return [IntPtr]::Zero
}

# Edit and RichEdit controls, including WinForms' superclasses (WindowsForms10.EDIT..., WindowsForms10.RichEdit20W...).
function Test-EditWindowClass([string]$className) {
    return $className -match '(^|\.)(Edit|RichEdit\w*)(\.|$)'
}

function Send-TextToEditHandle([IntPtr]$hwnd, [string]$text, $element, [IntPtr]$foreground, $process, [switch]$RequireFocus) {
    if ($hwnd -eq [IntPtr]::Zero -or -not (Test-EditWindowClass ([OCUWin32]::ClassName($hwnd)))) {
        return $false
    }
    $style = [OCUWin32]::GetWindowLong($hwnd, $GWL_STYLE)
    $valuePattern = if ($null -ne $element) { Get-CurrentPatternOrNull $element ([Windows.Automation.ValuePattern]::Pattern) }
    if ($style -eq 0 -or -not [OCUWin32]::IsWindowEnabled($hwnd) -or ($style -band $ES_READONLY) -ne 0 -or
        ($null -ne $valuePattern -and $valuePattern.Current.IsReadOnly)) {
        throw "background_unavailable: the target text field is read-only or disabled"
    }

    # Preserve the receiver's selection. Once a write is attempted, do not retry
    # through WM_SETTEXT: it could replace the entire value or duplicate input.
    if ($RequireFocus -and (Get-FocusedEditHandle ([IntPtr]$process.MainWindowHandle)) -ne $hwnd) {
        throw "background_unavailable: the focused text control changed; observe again"
    }
    if ($null -ne $element -and -not (Test-TextWindowHandleCandidate $process $element $hwnd)) {
        throw "background_unavailable: the selected text control changed; observe again"
    }
    Assert-UnchangedForeground $foreground
    if (-not [OCUWin32]::IsWindowVisible($hwnd)) {
        throw "background_unavailable: the target text field is hidden"
    }
    $result = [IntPtr]::Zero
    # SMTO_ABORTIFHUNG | SMTO_ERRORONEXIT
    if ([OCUWin32]::SendTextMessageTimeout($hwnd, $EM_REPLACESEL, [IntPtr]1, $text, 0x0022, $HangProbeTimeoutMs,
            [ref]$result) -eq [IntPtr]::Zero) {
        throw "Text delivery failed or timed out. The control may already have changed; observe before retrying."
    }
    return $true
}

# UIPI can block operations on higher-integrity processes.
# For hosted windows, both the content process and the frame host must be allowed.
function Assert-InputAllowed($process) {
    $own = [OCUWin32]::IntegrityLevel([uint32]$PID)
    $targets = @([uint32]$process.Id)
    if ($process.Hosted) { $targets += [uint32]$process.HostProcessId }
    foreach ($targetId in $targets) {
        $target = [OCUWin32]::IntegrityLevel($targetId)
        if ($targetId -eq 0 -or $target -lt 0 -or $own -lt 0) {
            throw "background_unavailable: Cannot verify process integrity levels; no input was sent. Check that the target is still running and accessible, then observe it again."
        }
        if ($target -gt $own) {
            throw "background_unavailable: $($process.ProcessName) or its window host runs elevated, at a higher integrity level than RustDesk. No input was sent."
        }
    }
}

function Resolve-App([string]$query, [switch]$AllowInstalled) {
    $normalized = $query.Trim()
    if ([string]::IsNullOrWhiteSpace($normalized)) { throw "app query must not be empty" }
    $processQuery = $normalized
    if ($processQuery.EndsWith(".exe", [System.StringComparison]::OrdinalIgnoreCase)) {
        $processQuery = $processQuery.Substring(0, $processQuery.Length - 4)
    }
    $windows = @(Get-AppWindows)
    $pidValue = 0
    $isPid = [int]::TryParse($normalized, [ref]$pidValue)
    $match = $null
    # A numeric PID is an identity, never a fallback title or executable name.
    if ($normalized -match '^window:([0-9]+)$') {
        $handle = [long]$Matches[1]
        $match = $windows | Where-Object { [long]$_.MainWindowHandle -eq $handle } | Select-Object -First 1
        if ($null -eq $match) { throw "appNotFound(`"$query`")" }
        return $match
    } elseif ($isPid) {
        $match = $windows | Where-Object { $_.Id -eq $pidValue } | Select-Object -First 1
        if ($null -eq $match) { throw "appNotFound(`"$query`")" }
    } else {
        $match = $windows | Where-Object { $_.ProcessName -ieq $processQuery } | Select-Object -First 1
    }
    if ($null -ne $match) { return (Resolve-ModalWindow $match) }

    $titleMatches = @($windows | Where-Object { $_.MainWindowTitle -ieq $normalized } | Select-Object -First 2)
    if ($titleMatches.Count -eq 0) {
        # A browser tab mentioning an app must not hide an exact Start menu match.
        if ($AllowInstalled -and $normalized -notmatch '[\\/:*?"<>|\x00-\x1F]' -and $normalized -notmatch '\.exe$') {
            try { $catalog = Get-StartApps } catch { $catalog = @() }
            $apps = @($catalog | Where-Object {
                [string]::Equals($_.Name, $normalized, [StringComparison]::OrdinalIgnoreCase)
            })
            if ($apps.Count -gt 1) { throw "Multiple installed apps have this name." }
            if ($apps.Count -eq 1 -and $apps[0].AppID -match '^[^"\x00-\x1F/:]+(?<!\\)$') {
                return $apps[0]
            }
        }
        $titleMatches = @($windows | Where-Object {
            ([string]$_.MainWindowTitle).IndexOf($normalized, [StringComparison]::OrdinalIgnoreCase) -ge 0
        } | Select-Object -First 2)
    }
    if ($titleMatches.Count -gt 1) {
        throw "The title matches multiple windows. Choose a window:<handle> from list_apps."
    }
    if ($titleMatches.Count -eq 1) { return $titleMatches[0] }
    throw "appNotFound(`"$query`")"
}

function Open-InstalledApp($operation) {
    $app = Resolve-App $operation.app -AllowInstalled
    if (-not $app.AppID -or -not [string]::Equals($app.AppID, $operation.launchID, [StringComparison]::Ordinal)) {
        throw "background_unavailable: the app changed. Run get_app_state again."
    }
    # Delegate to the logged-in Explorer shell. A directly started child dies with the script's job.
    if ([OCUWin32]::GetShellWindow() -eq [IntPtr]::Zero) { throw "background_unavailable: no desktop shell." }
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = [IO.Path]::Combine([Environment]::GetFolderPath('Windows'), 'explorer.exe')
    $start.UseShellExecute = $false
    $start.Arguments = '"shell:AppsFolder\' + $app.AppID + '"'
    $broker = [Diagnostics.Process]::Start($start)
    try {
        if (-not $broker.WaitForExit(5000)) { throw "action_unverified: Explorer did not finish app activation." }
    } finally { $broker.Dispose() }
    return @{ ok = $true; text = "Activation requested from Explorer. Verify the new window with list_apps." }
}

# Follow disabled owners through nested modal dialogs, bounded even if providers race or cycle.
function Resolve-ModalWindow($match) {
    $seen = @{}
    $windows = @([OCUWin32]::TopLevelWindows())
    for ($depth = 0; -not $match.Enabled; $depth++) {
        $key = [long]$match.MainWindowHandle
        if ($depth -ge 32 -or $seen.ContainsKey($key)) { throw "Modal window chain changed; observe the app again." }
        $seen[$key] = $true
        $dialog = $windows | Where-Object {
            $_.Owner -eq $match.MainWindowHandle -and $_.ProcessId -eq $match.Id
        } | Select-Object -First 1
        if ($null -eq $dialog) { break }
        $match.MainWindowHandle = $dialog.Handle
        $match.MainWindowTitle = $dialog.Title
        $match.Enabled = $dialog.Enabled
        $match.Hosted = [bool]$dialog.Hosted
        $match.HostProcessId = [int]$dialog.HostProcessId
        $match.ContentWindowHandle = [long]$dialog.ContentHandle
    }
    return $match
}

# The apps' visible top-level windows as (process, window) records, topmost first.
# Process.MainWindowHandle names one window per process and misses UWP apps, whose window belongs to
# ApplicationFrameHost.exe, so another app's title could match that frame instead.
function Get-AppWindows {
    $names = @{}
    foreach ($process in (Get-Process)) {
        $names[[uint32]$process.Id] = $process.ProcessName
    }
    foreach ($window in [OCUWin32]::TopLevelWindows()) {
        if (-not $names.ContainsKey($window.ProcessId)) {
            continue
        }
        [pscustomobject]@{
            ProcessName = $names[$window.ProcessId]
            Id = [int]$window.ProcessId
            MainWindowHandle = $window.Handle
            MainWindowTitle = $window.Title
            Enabled = $window.Enabled
            Hosted = [bool]$window.Hosted
            HostProcessId = [int]$window.HostProcessId
            ContentWindowHandle = [long]$window.ContentHandle
        }
    }
}

# A window whose thread has stopped pumping messages holds every UI Automation call and SendMessage made on it, so
# each call would run into the bridge timeout. Two unanswered probes tell a hung window from one busy for a moment.
function Assert-WindowResponds([IntPtr]$hwnd, [string]$name) {
    if ([OCUWin32]::IsHung($hwnd, $HangProbeTimeoutMs) -and [OCUWin32]::IsHung($hwnd, $HangProbeTimeoutMs)) {
        throw "$name is not responding: its window did not answer within $(2 * $HangProbeTimeoutMs / 1000) s. Try again once it responds."
    }
}

function Get-MainElement($process) {
    if ($process.MainWindowHandle -ne 0) {
        Assert-WindowResponds ([IntPtr]$process.MainWindowHandle) $process.ProcessName
        if ($process.Hosted) { Assert-WindowResponds ([IntPtr]$process.ContentWindowHandle) $process.ProcessName }
        return [Windows.Automation.AutomationElement]::FromHandle([IntPtr]$process.MainWindowHandle)
    }
    $condition = New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::ProcessIdProperty), $process.Id
    $children = [Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children, $condition)
    if ($children.Count -gt 0) {
        return $children.Item(0)
    }
    throw "No top-level UI Automation window is available for $($process.ProcessName). Run the Windows runtime in the signed-in desktop session."
}

function Get-PatternNames($element) {
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($pattern in $element.GetSupportedPatterns()) {
        $programmatic = $pattern.ProgrammaticName
        if ($programmatic -like "InvokePatternIdentifiers.Pattern") { $names.Add("Invoke") }
        elseif ($programmatic -like "TogglePatternIdentifiers.Pattern") { $names.Add("Toggle") }
        elseif ($programmatic -like "SelectionItemPatternIdentifiers.Pattern") { $names.Add("Select") }
        elseif ($programmatic -like "ExpandCollapsePatternIdentifiers.Pattern") {
            try {
                $state = $element.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Current.ExpandCollapseState
                if ($state -eq [Windows.Automation.ExpandCollapseState]::Collapsed) { $names.Add("Expand") }
                elseif ($state -eq [Windows.Automation.ExpandCollapseState]::Expanded) { $names.Add("Collapse") }
            } catch {
                $names.Add("Expand")
                $names.Add("Collapse")
            }
        }
        elseif ($programmatic -like "ScrollItemPatternIdentifiers.Pattern") { $names.Add("ScrollIntoView") }
        elseif ($programmatic -like "ScrollPatternIdentifiers.Pattern") { $names.Add("Scroll") }
        elseif ($programmatic -like "ValuePatternIdentifiers.Pattern") { $names.Add("SetValue") }
    }
    if ($names.Count -gt 0) {
        return @($names | Select-Object -Unique)
    }
    return @()
}

function Get-ElementString($element, [string]$propertyName) {
    try {
        $value = $element.Current.$propertyName
        if ($null -eq $value) {
            return ""
        }
        return [string]$value
    } catch {
        return ""
    }
}

function Get-ElementInt64($element, [string]$propertyName) {
    try {
        return [int64]$element.Current.$propertyName
    } catch {
        return 0
    }
}

function Get-ElementControlTypeName($element) {
    try {
        $controlType = $element.Current.ControlType
        if ($null -eq $controlType) {
            return ""
        }
        return [string]$controlType.ProgrammaticName
    } catch {
        return ""
    }
}

function Resolve-TextLimit($Value) {
    if ($null -eq $Value) {
        return $script:DefaultTextLimit
    }
    if ($Value -is [string] -and $Value.Trim().ToLowerInvariant() -eq "max") {
        return $null
    }
    if ($Value -is [bool]) {
        return $script:DefaultTextLimit
    }
    try {
        $integer = [int]$Value
        if ($integer -gt 0) {
            return $integer
        }
    } catch {
    }
    return $script:DefaultTextLimit
}

function Limit-Text([string]$Text, $TextLimit = $script:DefaultTextLimit) {
    if ($null -eq $Text) {
        return ""
    }
    if ($null -eq $TextLimit) {
        return $Text
    }
    $effectiveTextLimit = [int]$TextLimit
    if ($Text.Length -gt $effectiveTextLimit) {
        return $Text.Substring(0, $effectiveTextLimit) + "..."
    }
    return $Text
}

# Unknown password status is not permission to read a potentially sensitive value.
function Test-PasswordElement($element, [bool]$cached = $false) {
    try {
        $property = [Windows.Automation.AutomationElement]::IsPasswordProperty
        $value = if ($cached) { $element.GetCachedPropertyValue($property, $true) }
                 else { $element.GetCurrentPropertyValue($property, $true) }
        return ($value -isnot [bool] -or $value)
    } catch { return $true }
}

function Get-ElementValue($element, $TextLimit = $script:DefaultTextLimit) {
    if (Test-PasswordElement $element) { return "" }
    try {
        $valuePattern = $element.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern)
        $value = $valuePattern.Current.Value
        if ($null -eq $value) {
            return ""
        }
        $text = [string]$value
        return Limit-Text $text $TextLimit
    } catch {
        return ""
    }
}

function Get-NameDigest([string]$name) {
    $hash = [Security.Cryptography.SHA256]::Create()
    try { [Convert]::ToBase64String($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($name))) }
    finally { $hash.Dispose() }
}

function Get-ElementRecord($element, [int]$index, $windowBounds, $TextLimit = $script:DefaultTextLimit) {
    $frame = Get-ElementFrame $element $windowBounds
    $fullName = Get-ElementString $element "Name"
    $runtimeId = @()
    try { $runtimeId = @($element.GetRuntimeId()) } catch {}
    [pscustomobject]@{
        index = $index
        runtimeId = $runtimeId
        automationId = Get-ElementString $element "AutomationId"
        name = Limit-Text $fullName $TextLimit
        nameDigest = Get-NameDigest $fullName
        controlType = Get-ElementControlTypeName $element
        localizedControlType = Get-ElementString $element "LocalizedControlType"
        className = Get-ElementString $element "ClassName"
        value = Get-ElementValue $element $TextLimit
        nativeWindowHandle = Get-ElementInt64 $element "NativeWindowHandle"
        frame = $frame
        actions = @(Get-PatternNames $element)
    }
}

function Get-ElementTitle($record) {
    if (-not [string]::IsNullOrWhiteSpace($record.name)) {
        return $record.name
    }
    if (-not [string]::IsNullOrWhiteSpace($record.automationId)) {
        return "ID: $($record.automationId)"
    }
    return ""
}

function ConvertTo-ObservationLine([string]$text) {
    return $text.Replace("`r", '\r').Replace("`n", '\n')
}

# This cache lives only for one snapshot. Action targets are still resolved afresh.
function New-TreeCacheRequest {
    $cache = New-Object Windows.Automation.CacheRequest
    $cache.TreeScope = [Windows.Automation.TreeScope]::Element
    $cache.TreeFilter = [Windows.Automation.Condition]::TrueCondition
    foreach ($name in @('ControlType', 'IsPassword', 'IsOffscreen', 'BoundingRectangle', 'AutomationId', 'Name', 'LocalizedControlType', 'ClassName', 'NativeWindowHandle',
        'IsInvokePatternAvailable', 'IsTogglePatternAvailable', 'IsSelectionItemPatternAvailable', 'IsExpandCollapsePatternAvailable',
        'IsScrollItemPatternAvailable', 'IsScrollPatternAvailable', 'IsValuePatternAvailable')) {
        $cache.Add([Windows.Automation.AutomationElement]::($name + 'Property'))
    }
    $cache.Add([Windows.Automation.ExpandCollapsePattern]::ExpandCollapseStateProperty)
    return $cache
}

function Get-TreeRecord($element, [int]$index, $windowBounds, $TextLimit) {
    try {
        $info = $element.Cached
        $rect = $info.BoundingRectangle
        $frame = $null
        if (-not $rect.IsEmpty -and $rect.Width -gt 0 -and $rect.Height -gt 0) {
            $frame = if ($null -eq $windowBounds) { New-Frame $rect.X $rect.Y $rect.Width $rect.Height }
                     else { New-Frame ($rect.X - $windowBounds.x) ($rect.Y - $windowBounds.y) $rect.Width $rect.Height }
        }
        $actions = New-Object System.Collections.Generic.List[string]
        foreach ($pair in @(@('Invoke', 'Invoke'), @('Toggle', 'Toggle'), @('SelectionItem', 'Select'),
            @('ScrollItem', 'ScrollIntoView'), @('Scroll', 'Scroll'), @('Value', 'SetValue'))) {
            if ($element.GetCachedPropertyValue([Windows.Automation.AutomationElement]::('Is' + $pair[0] + 'PatternAvailableProperty'))) {
                $actions.Add($pair[1])
            }
        }
        if ($element.GetCachedPropertyValue([Windows.Automation.AutomationElement]::IsExpandCollapsePatternAvailableProperty)) {
            $state = $element.GetCachedPropertyValue([Windows.Automation.ExpandCollapsePattern]::ExpandCollapseStateProperty)
            if ($state -eq [Windows.Automation.ExpandCollapseState]::Collapsed) { $actions.Add('Expand') }
            elseif ($state -eq [Windows.Automation.ExpandCollapseState]::Expanded) { $actions.Add('Collapse') }
        }
        $value = ''
        if (-not (Test-PasswordElement $element $true)) {
            $value = Get-ElementValue $element $TextLimit
        }
        return [pscustomobject]@{
            index = $index
            runtimeId = @($element.GetCachedPropertyValue([Windows.Automation.AutomationElement]::RuntimeIdProperty))
            automationId = $info.AutomationId
            name = Limit-Text $info.Name $TextLimit
            nameDigest = Get-NameDigest $info.Name
            controlType = $info.ControlType.ProgrammaticName
            localizedControlType = $info.LocalizedControlType
            className = $info.ClassName
            value = $value
            nativeWindowHandle = [int64]$info.NativeWindowHandle
            frame = $frame
            actions = $actions.ToArray()
        }
    } catch {
        return Get-ElementRecord $element $index $windowBounds $TextLimit
    }
}

function Get-TreeChildren($node, [int]$limit, $cache, $clock) {
    $walker = [Windows.Automation.TreeWalker]::RawViewWalker
    $result = New-Object System.Collections.Generic.List[object]
    $child = $walker.GetFirstChild($node, $cache)
    while ($null -ne $child -and $result.Count -lt $limit -and $clock.ElapsedMilliseconds -lt $AccessibilityDiscoveryBudgetMs) {
        $result.Add($child)
        $child = $walker.GetNextSibling($child, $cache)
    }
    [pscustomobject]@{ children = $result.ToArray(); truncated = ($null -ne $child) }
}

function Get-PrioritizedTree($root, [int]$MaxNodes, [int]$MaxDepth, $cache, $clock) {
    $queues = @(); $offsets = @(0, 0, 0, 0, 0)
    for ($i = 0; $i -lt 5; $i++) { $queues += ,(New-Object System.Collections.Generic.List[object]) }
    $seen = New-Object System.Collections.Generic.HashSet[string]
    $selected = New-Object System.Collections.Generic.List[object]
    $state = @{ scanned = 0; truncated = $false; limit = [math]::Max(64, [math]::Min($MaxNodes, 2500) * 4) }
    function Enqueue($node, [int]$depth, [string]$path, [bool]$inCollection) {
        if ($depth -gt $MaxDepth -or $state.scanned -ge $state.limit -or
            $clock.ElapsedMilliseconds -ge $AccessibilityDiscoveryBudgetMs) {
            $state.truncated = $true
            return
        }
        $state.scanned++
        if ($null -eq $node) { return }
        try { $runtime = (@($node.GetCachedPropertyValue([Windows.Automation.AutomationElement]::RuntimeIdProperty)) -join '.') }
        catch { try { $runtime = (@($node.GetRuntimeId()) -join '.') } catch { $runtime = $path } }
        if ([string]::IsNullOrWhiteSpace($runtime)) { $runtime = $path }
        if (-not $seen.Add($runtime)) { return }
        try { $role = $node.Cached.ControlType.ProgrammaticName } catch { $role = Get-ElementControlTypeName $node }
        if ([string]::IsNullOrWhiteSpace($role)) { $role = Get-ElementControlTypeName $node }
        $collection = $inCollection -or $role -in @('ControlType.List', 'ControlType.DataGrid', 'ControlType.Tree', 'ControlType.Table')
        $hidden = $false
        try {
            $info = $node.Cached
            if ($null -eq $info) { $info = $node.Current }
            $hidden = [bool]$info.IsOffscreen
        } catch { try { $hidden = [bool]$node.Current.IsOffscreen } catch { } }
        $control = $role -in @('ControlType.Button', 'ControlType.CheckBox', 'ControlType.RadioButton', 'ControlType.Edit', 'ControlType.ComboBox', 'ControlType.Slider', 'ControlType.Spinner', 'ControlType.Hyperlink')
        $rank = if ($hidden) { 4 } elseif ($collection) { if ($control) { 2 } else { 3 } } elseif ($control) { 0 } else { 1 }
        $queues[$rank].Add([pscustomobject]@{ node = $node; depth = $depth; path = $path; collection = $collection })
    }
    Enqueue $root 0 '' $false
    while ($selected.Count -lt $MaxNodes -and $clock.ElapsedMilliseconds -lt $AccessibilityDiscoveryBudgetMs) {
        $rank = -1
        for ($i = 0; $i -lt 5; $i++) { if ($offsets[$i] -lt $queues[$i].Count) { $rank = $i; break } }
        if ($rank -lt 0) { break }
        $work = $queues[$rank][$offsets[$rank]]; $offsets[$rank]++
        $selected.Add($work)
        try {
            $remaining = if ($work.depth -ge $MaxDepth) { 0 } else { [math]::Max(0, $state.limit - $state.scanned) }
            $result = Get-TreeChildren $work.node $remaining $cache $clock
            if ($result.truncated) { $state.truncated = $true }
            for ($i = 0; $i -lt $result.children.Count; $i++) {
                Enqueue $result.children[$i] ($work.depth + 1) ($work.path + '/' + $i.ToString('D10')) $work.collection
            }
        } catch { $state.truncated = $true }
    }
    for ($i = 0; $i -lt 5; $i++) { if ($offsets[$i] -lt $queues[$i].Count) { $state.truncated = $true } }
    [pscustomobject]@{ nodes = @($selected | Sort-Object path); truncated = $state.truncated }
}

function Render-Tree($element, $windowBounds, $TextLimit = $script:DefaultTextLimit, [int]$MaxTreeNodes = $script:AccessibilityTreeMaxNodeCount, [int]$MaxTreeDepth = $script:AccessibilityTreeMaxDepth, $clock) {
    $records = New-Object System.Collections.Generic.List[object]
    $lines = New-Object System.Collections.Generic.List[string]
    $effectiveMaxTreeNodes = if ($MaxTreeNodes -gt 0) { $MaxTreeNodes } else { $script:AccessibilityTreeMaxNodeCount }
    $effectiveMaxTreeDepth = if ($MaxTreeDepth -gt 0) { $MaxTreeDepth } else { $script:AccessibilityTreeMaxDepth }
    $cache = New-TreeCacheRequest
    $scope = $cache.Activate()
    try {
        if ($clock.ElapsedMilliseconds -lt $AccessibilityDiscoveryBudgetMs) {
            try { $element = $element.GetUpdatedCache($cache) } catch { }
        }
        $plan = Get-PrioritizedTree $element $effectiveMaxTreeNodes $effectiveMaxTreeDepth $cache $clock
    } finally { $scope.Dispose() }
    foreach ($work in $plan.nodes) {
        if ($clock.ElapsedMilliseconds -ge $AccessibilityTreeBudgetMs) {
            $plan.truncated = $true
            break
        }
        $depth = $work.depth
        $index = $records.Count
        try { $record = Get-TreeRecord $work.node $index $windowBounds $TextLimit }
        catch { $plan.truncated = $true; break }
        $record | Add-Member -NotePropertyName path -NotePropertyValue ([string]$work.path)
        $records.Add($record)
        $role = $record.localizedControlType
        if ([string]::IsNullOrWhiteSpace($role)) {
            $role = $record.controlType
        }
        $title = Get-ElementTitle $record
        $actionsSegment = ""
        if ($record.actions.Count -gt 0) {
            $actionsSegment = " Secondary Actions: " + ($record.actions -join ", ")
        }
        $valueSegment = ""
        if (-not [string]::IsNullOrWhiteSpace($record.value) -and $record.value -ne $title) {
            $valueSegment = " Value: $($record.value)"
        }
        $frameSegment = ""
        if ($null -ne $record.frame) {
            $frameSegment = " Frame: {{x: {0}, y: {1}, width: {2}, height: {3}}}" -f [int][math]::Round($record.frame.x), [int][math]::Round($record.frame.y), [int][math]::Round($record.frame.width), [int][math]::Round($record.frame.height)
        }
        $line = ConvertTo-ObservationLine "$index $role $title$valueSegment$actionsSegment$frameSegment"
        $lines.Add(("`t" * ($depth + 1)) + $line)

    }
    if ($plan.truncated) {
        $lines.Add('[Accessibility tree truncated: prioritized visible controls; some nodes were omitted.]')
    }

    [pscustomobject]@{
        records = $records.ToArray()
        lines = $lines.ToArray()
    }
}

function Capture-PngBase64($bounds, [IntPtr]$hwnd, [switch]$Desktop) {
    if (-not (Test-CapturableFrame $bounds)) {
        return $null
    }
    $bitmap = $null
    $graphics = $null
    $scaled = $null
    $stream = $null
    try {
        $width = [int][math]::Round($bounds.width)
        $height = [int][math]::Round($bounds.height)
        if ([long]$width * $height -gt 32MB) { return $null }
        # GDI desktop pixels have no defined alpha channel.
        $bitmap = if ($Desktop) {
            [System.Drawing.Bitmap]::new($width, $height, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
        } else { New-Object System.Drawing.Bitmap $width, $height }
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        if ($Desktop) {
            $graphics.CopyFromScreen([int]$bounds.x, [int]$bounds.y, 0, 0, $bitmap.Size)
        } else {
            $graphics.Clear([System.Drawing.Color]::Magenta)
            Assert-CurrentWindowBounds $hwnd $bounds
            # Never substitute desktop pixels on failure: they may belong to another app.
            $hdc = $graphics.GetHdc()
            try {
                if (-not [OCUWin32]::PrintWindowWithContent($hwnd, $hdc, $width, $height)) { return $null }
            } finally { $graphics.ReleaseHdc($hdc) }
            Assert-CurrentWindowBounds $hwnd $bounds
        }
        $image = $bitmap
        $scale = 1400.0 / [math]::Max($width, $height)
        if ($scale -lt 1) {
            $scaledWidth = [math]::Max(1, [int][math]::Round($width * $scale))
            $scaledHeight = [math]::Max(1, [int][math]::Round($height * $scale))
            $scaled = New-Object System.Drawing.Bitmap $bitmap, $scaledWidth, $scaledHeight
            $image = $scaled
        }
        $stream = New-Object System.IO.MemoryStream
        $image.Save($stream, [System.Drawing.Imaging.ImageFormat]::Png)
        if ($stream.Length -gt 8MB) { return $null }
        return [Convert]::ToBase64String($stream.ToArray())
    } catch {
        return $null
    } finally {
        if ($null -ne $graphics) { $graphics.Dispose() }
        if ($null -ne $scaled) { $scaled.Dispose() }
        if ($null -ne $bitmap) { $bitmap.Dispose() }
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

function Get-DesktopContext($displayID, [switch]$Keyboard) {
    $hwnd = [OCUWin32]::GetForegroundWindow()
    [uint32]$owner = 0
    if ($hwnd -eq [IntPtr]::Zero -or [OCUWin32]::GetWindowThreadProcessId($hwnd, [ref]$owner) -eq 0) {
        throw "background_unavailable: no active desktop."
    }
    $process = Get-Process -Id $owner
    Assert-InputAllowed $process
    # A disappearing UIA provider must not prevent a desktop capture or a pointer action.
    $control = ''
    try {
        $focus = [Windows.Automation.AutomationElement]::FocusedElement
        if ($null -ne $focus) { $control = $focus.GetRuntimeId() -join ',' }
    } catch {
        if ($Keyboard) { throw }
    }
    if ($Keyboard -and $null -ne $focus) {
        Assert-InputAllowed @{ Id = $focus.Current.ProcessId }
        if ($focus.Current.IsPassword) { throw "background_unavailable: cannot send keys to a secure field." }
    }
    # Sample native focus and display layout after the potentially blocking UIA calls.
    $displays = [OCUWin32]::Displays()
    $layout = for ($i = 0; $i -lt $displays.Count; $i++) {
        $display = $displays[$i]
        if ($null -eq $displayID -and $display.Primary) { $displayID = $i + 1 }
        $r = $display.Bounds
        "$($display.Device):$($display.Primary):$($r.Left),$($r.Top),$($r.Right),$($r.Bottom)"
    }
    if ($displayID -lt 1 -or $displayID -gt $displays.Count) {
        throw "background_unavailable: the requested display is unavailable."
    }
    $r = $displays[$displayID - 1].Bounds
    $identity = @{
        layout = $layout -join ';'
        window = [long]$hwnd
        focus = [long][OCUWin32]::FocusedWindow($hwnd)
        control = $control
    }
    if ([OCUWin32]::GetForegroundWindow() -ne $hwnd) { throw "background_unavailable: foreground changed." }
    return @{
        displayID = $displayID
        displayIDs = @(1..$displays.Count)
        windowBounds = New-Frame $r.Left $r.Top ($r.Right - $r.Left) ($r.Bottom - $r.Top)
        app = @{ name = $process.ProcessName; pid = $owner }
        desktopIdentity = $identity
    }
}

function Assert-DesktopContext($current, $expected, $expectedPid) {
    $changed = $current.app.pid -ne $expectedPid
    foreach ($field in @('x', 'y', 'width', 'height')) {
        $changed = $changed -or $current.windowBounds.$field -ne $expected.windowBounds.$field
    }
    foreach ($field in $current.desktopIdentity.Keys) {
        $changed = $changed -or $current.desktopIdentity.$field -cne $expected.desktopIdentity.$field
    }
    if ($changed) { throw "background_unavailable: display or focus changed. Run get_desktop_state again." }
}

function Get-DesktopKeys([string]$chord, [long]$window) {
    $modifiers = @{ ctrl=17; control=17; alt=18; option=18; shift=16; win=91; windows=91; super=91; meta=91; cmd=91 }
    $named = @{
        enter=13; return=13; space=32; tab=9; esc=27; escape=27; backspace=8; delete=46; del=46
        insert=45; home=36; end=35; pageup=33; pagedown=34; left=37; up=38; right=39; down=40
        arrowleft=37; arrowup=38; arrowright=39; arrowdown=40
        printscreen=44; capslock=20
    }
    $parts = $chord.Split('+')
    $keys = @()
    foreach ($part in $parts) {
        $name = $part.Trim().ToUpperInvariant()
        if ($modifiers.ContainsKey($name)) { $code = $modifiers[$name] }
        elseif ($keys.Count -ne $parts.Count - 1) { throw "background_unavailable: A shortcut must start with its modifiers." }
        elseif ($named.ContainsKey($name)) { $code = $named[$name] }
        elseif ($name -cmatch '^[A-Z0-9]$') { $code = [int][char]$name }
        elseif ($name -cmatch '^F([1-9]|1[0-9]|2[0-4])$') { $code = 111 + [int]$Matches[1] }
        elseif ($name -in @('PLUS', 'MINUS') -or $name -cmatch '^[!-~]$') {
            if ($name -eq 'PLUS') { $name = '+' }
            if ($name -eq 'MINUS') { $name = '-' }
            $mapping = [OCUWin32]::ShortcutKey([IntPtr]$window, [char]$name)
            if ($mapping -lt 0 -or $mapping -gt 0x7ff) {
                throw "background_unavailable: Key is not mapped by the target keyboard layout."
            }
            # VkKeyScanExW returns Shift, Ctrl and Alt in the high byte, including AltGr as Ctrl+Alt.
            if (($mapping -band 0x200) -and $keys -notcontains $modifiers.ctrl) { $keys += $modifiers.ctrl }
            if (($mapping -band 0x400) -and $keys -notcontains $modifiers.alt) { $keys += $modifiers.alt }
            if (($mapping -band 0x100) -and $keys -notcontains $modifiers.shift) { $keys += $modifiers.shift }
            $code = $mapping -band 0xff
        }
        else { throw "background_unavailable: Unsupported key name." }
        if ($keys -contains $code) { throw "background_unavailable: Duplicate shortcut key." }
        $keys += $code
    }
    return $keys
}

function Invoke-DesktopAction($operation) {
    $batch = New-Object OCUWin32+DesktopInput
    $bounds = $operation.windowBounds
    $tool = $operation.tool
    if ($tool -eq 'type_text') {
        $batch.Text($operation.text)
    } elseif ($tool -ne 'press_key') {
        $prefixes = if ($tool -eq 'drag') { 'from_', 'to_' } else { '' }
        $points = foreach ($prefix in $prefixes) {
            $px = $operation.($prefix + 'x')
            $py = $operation.($prefix + 'y')
            if ($null -eq $px -or $null -eq $py -or $px -lt 0 -or $py -lt 0 -or
                $px -ge $bounds.width -or $py -ge $bounds.height) { throw "Invalid desktop coordinates." }
            $x = [int]($bounds.x + [math]::Floor([double]$px))
            $y = [int]($bounds.y + [math]::Floor([double]$py))
            Assert-InputAllowed @{ Id = $batch.PointOwner($x, $y) }
            $x
            $y
        }
        $batch.Pointer($tool, $points[0], $points[1], $points[2], $points[3],
            $operation.mouse_button, $operation.click_count, $operation.direction, $operation.pages)
    }
    $current = Get-DesktopContext $operation.display_id -Keyboard:($tool -in @('type_text', 'press_key'))
    Assert-DesktopContext $current $operation $operation.expected_pid
    if ($tool -eq 'press_key') {
        $batch.Chord([uint16[]]@(Get-DesktopKeys $operation.key $current.desktopIdentity.window))
    }
    if ($tool -eq 'type_text' -and -not $current.desktopIdentity.control) {
        throw "background_unavailable: no focused control for text input."
    }
    try { $batch.Submit() } catch { throw $_.Exception.GetBaseException().Message }
    return @{ ok = $true; text = "Desktop input sent. Use get_desktop_state to verify its effect." }
}

function Resolve-ObservationOptions($operation) {
    $values = @{ include_ax = $true; include_screenshot = $true }
    foreach ($key in @("include_ax", "include_screenshot")) {
        $property = $operation.PSObject.Properties[$key]
        if ($null -ne $property) {
            if ($property.Value -isnot [bool]) { throw "$key must be a boolean" }
            $values[$key] = $property.Value
        }
    }
    if (-not $values.include_ax -and -not $values.include_screenshot) {
        throw "At least one of include_ax or include_screenshot must be true"
    }
    return [pscustomobject]$values
}

function Build-Snapshot([string]$query, $TextLimit = $script:DefaultTextLimit, [int]$MaxTreeNodes = $script:AccessibilityTreeMaxNodeCount, [int]$MaxTreeDepth = $script:AccessibilityTreeMaxDepth, [bool]$IncludeAX = $true, [bool]$IncludeScreenshot = $true) {
    if (-not $IncludeAX -and -not $IncludeScreenshot) {
        throw "At least one of include_ax or include_screenshot must be true"
    }
    $process = Resolve-App $query -AllowInstalled
    if ($process.AppID) {
        return @{ app = @{ name = $process.Name }; canOpen = $true; launchID = $process.AppID }
    }
    $hwnd = [IntPtr]$process.MainWindowHandle
    $bounds = Get-WindowRectFrame $hwnd
    $rendered = @{ lines = @(); records = @() }
    $accessibilityIssue = $null
    $focus = [IntPtr]::Zero
    if ($IncludeAX) {
        try {
            $clock = [Diagnostics.Stopwatch]::StartNew()
            if (-not $process.Hosted) { $focus = Get-FocusedEditHandle $hwnd }
            $element = Get-MainElement $process
            $rendered = Render-Tree $element $bounds $TextLimit $MaxTreeNodes $MaxTreeDepth $clock
        } catch {
            $accessibilityIssue = $_.Exception.Message
        }
    }
    $focusRecord = $null
    if ($focus -ne [IntPtr]::Zero -and (Get-FocusedEditHandle $hwnd) -eq $focus) {
        $matches = @($rendered.records | Where-Object { $_.nativeWindowHandle -eq [long]$focus -and $_.runtimeId.Count -gt 0 })
        if ($matches.Count -eq 1) { $focusRecord = $matches[0] }
    }
    $snapshot = [pscustomobject]@{
        app = [pscustomobject]@{
            name = $process.ProcessName
            bundleIdentifier = $process.ProcessName
            pid = [int]$process.Id
        }
        windowHandle = [long]$process.MainWindowHandle
        windowTitle = Limit-Text $process.MainWindowTitle $TextLimit
        windowBounds = $bounds
        focusedElementIndex = $focusRecord.index
        screenshotPngBase64 = $null
        accessibilityUnavailable = $accessibilityIssue
        treeLines = @($rendered.lines)
        elements = @($rendered.records)
    }
    if ($IncludeScreenshot) {
        if ($snapshot.elements.Count -gt 0) {
            # The parent can still return the tree if the native screenshot call hangs.
            try {
                $treePath = [System.IO.Path]::ChangeExtension($OperationPath, "ax.json")
                $treeResult = [pscustomobject]@{ ok = $true; snapshot = $snapshot }
                $treeJson = $treeResult | ConvertTo-Json -Depth 50 -Compress
                $treeFile = [System.IO.File]::Open($treePath, 'Open', 'Write', $PayloadShare)
                try {
                    $treeBytes = [System.Text.Encoding]::UTF8.GetBytes($treeJson)
                    $treeFile.Write($treeBytes, 0, $treeBytes.Length)
                } finally { $treeFile.Dispose() }
            } catch {
                [Console]::Error.WriteLine("Could not save the control tree before capture: " + $_.Exception.Message)
            }
        }
        $snapshot.screenshotPngBase64 = Capture-PngBase64 $bounds $hwnd
        if ($null -ne $focusRecord -and (Get-FocusedEditHandle $hwnd) -ne $focus) {
            $snapshot.focusedElementIndex = $null
        }
    }
    return $snapshot
}

function List-Apps {
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($process in (Get-AppWindows | Sort-Object ProcessName, Id)) {
        $title = $process.MainWindowTitle
        if ([string]::IsNullOrWhiteSpace($title)) {
            $title = "untitled"
        }
        $line = "window:{0} {1} [pid={2}, window={3}]" -f [long]$process.MainWindowHandle, $process.ProcessName, $process.Id, $title
        $lines.Add((ConvertTo-ObservationLine $line))
    }
    return ($lines -join "`n")
}

function Same-RuntimeId($left, $right) {
    if ($null -eq $left -or $null -eq $right -or $left.Count -eq 0 -or $left.Count -ne $right.Count) {
        return $false
    }
    for ($i = 0; $i -lt $left.Count; $i++) {
        if ([int]$left[$i] -ne [int]$right[$i]) {
            return $false
        }
    }
    return $true
}

function Find-Element($process, $record) {
    if ($null -eq $record) { return $null }
    try {
        $element = Get-MainElement $process
        $walker = [Windows.Automation.TreeWalker]::RawViewWalker
        foreach ($step in $record.path.Split([char[]]'/', [StringSplitOptions]::RemoveEmptyEntries)) {
            $element = $walker.GetFirstChild($element)
            for ($i = 0; $null -ne $element -and $i -lt [int]$step; $i++) {
                $element = $walker.GetNextSibling($element)
            }
            if ($null -eq $element) { break }
        }
        if ($null -ne $element -and (Same-RuntimeId @($element.GetRuntimeId()) @($record.runtimeId))) {
            $current = $element.Current
            if ($current.ControlType.ProgrammaticName -ceq $record.controlType -and
                ([string]$current.AutomationId) -ceq ([string]$record.automationId) -and
                -not [string]::IsNullOrEmpty($record.nameDigest) -and
                (Get-NameDigest $current.Name) -ceq $record.nameDigest) {
                return $element
            }
        }
    } catch { }
    throw "Element $($record.index) changed or is no longer available. Run get_app_state again before acting; nothing was sent."
}

function Invoke-VerifiedSetValue($pattern, [string]$value, [IntPtr]$foreground) {
    if ($pattern.Current.IsReadOnly) { throw "background_unavailable: the control is read-only" }
    Assert-UnchangedForeground $foreground
    $pattern.SetValue($value)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $matched = $false
        try { $matched = [string]::Equals($pattern.Current.Value, $value, [StringComparison]::Ordinal) } catch { }
        if ($matched) { return }
        if ($clock.Elapsed.TotalSeconds -ge 0.6) {
            throw "set_value could not verify the requested value. Read the current value before retrying; the write may have changed the control."
        }
        Start-Sleep -Milliseconds 50
    }
}

# Toggle, Select, Expand and Collapse return nothing, and a control can ignore them (the app vetoes the change, or
# holds the state in a binding it does not let go of). As with set_value, the state is read back for up to 0.6 s
# and never sent twice; an unverified action may still apply, so the caller is told to observe before retrying.
function Wait-PatternState([scriptblock]$reached) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $held = $false
        try { $held = [bool](& $reached) } catch { }
        if ($held) { return $true }
        if ($clock.Elapsed.TotalSeconds -ge 0.6) { return $false }
        Start-Sleep -Milliseconds 50
    }
}

function Invoke-VerifiedToggle($pattern, [IntPtr]$foreground) {
    $before = [string]$pattern.Current.ToggleState
    Assert-UnchangedForeground $foreground
    $pattern.Toggle()
    if (-not (Wait-PatternState { [string]$pattern.Current.ToggleState -ne $before })) {
        throw "Toggle could not be verified: the control still reads $before. Read its state before retrying; the toggle may still apply."
    }
}

function Invoke-VerifiedSelect($pattern, [IntPtr]$foreground) {
    Assert-UnchangedForeground $foreground
    $pattern.Select()
    if (-not (Wait-PatternState { $pattern.Current.IsSelected })) {
        throw "Select could not be verified: the item is still not selected. Read its state before retrying; the selection may still apply."
    }
}

function Get-CurrentPatternOrNull($element, $pattern) {
    try {
        return $element.GetCurrentPattern($pattern)
    } catch {
        return $null
    }
}

function Invoke-PreferredClick($element, [IntPtr]$foreground) {
    $selection = Get-CurrentPatternOrNull $element ([Windows.Automation.SelectionItemPattern]::Pattern)
    if ($null -ne $selection) {
        try {
            $container = $selection.Current.SelectionContainer
            $containerSelection = Get-CurrentPatternOrNull $container ([Windows.Automation.SelectionPattern]::Pattern)
            if ($null -eq $containerSelection -or $containerSelection.Current.CanSelectMultiple -ne $false) {
                return $false
            }
        } catch { return $false }
        Invoke-VerifiedSelect $selection $foreground
        return $true
    }
    $toggle = Get-CurrentPatternOrNull $element ([Windows.Automation.TogglePattern]::Pattern)
    if ($null -ne $toggle) {
        Invoke-VerifiedToggle $toggle $foreground
        return $true
    }
    # Invoke on a list item can be a separate double-click command, such as opening a file.
    if ((Get-ElementControlTypeName $element) -in @("ControlType.Button", "ControlType.Hyperlink", "ControlType.MenuItem")) {
        $invoke = Get-CurrentPatternOrNull $element ([Windows.Automation.InvokePattern]::Pattern)
        if ($null -ne $invoke) {
            Assert-UnchangedForeground $foreground
            $invoke.Invoke()
            return $true
        }
    }
    return $false
}

function Get-AxisScrollPattern($element, [string]$direction) {
    $scroll = Get-CurrentPatternOrNull $element ([Windows.Automation.ScrollPattern]::Pattern)
    if ($null -ne $scroll) {
        $state = $scroll.Current
        if (($direction -in @("left", "right") -and $state.HorizontallyScrollable) -or
            ($direction -in @("up", "down") -and $state.VerticallyScrollable)) {
            return $scroll
        }
    }
    return $null
}

function Invoke-Scroll($scroll, [string]$direction, [double]$pages, [IntPtr]$foreground) {
    if ($pages -ne [math]::Truncate($pages)) {
        throw "background_unavailable: Windows background scrolling requires whole pages"
    }
    $horizontal = [Windows.Automation.ScrollAmount]::NoAmount
    $vertical = [Windows.Automation.ScrollAmount]::NoAmount
    if ($direction -eq "up") { $vertical = [Windows.Automation.ScrollAmount]::LargeDecrement }
    elseif ($direction -eq "down") { $vertical = [Windows.Automation.ScrollAmount]::LargeIncrement }
    elseif ($direction -eq "left") { $horizontal = [Windows.Automation.ScrollAmount]::LargeDecrement }
    elseif ($direction -eq "right") { $horizontal = [Windows.Automation.ScrollAmount]::LargeIncrement }
    for ($i = 0; $i -lt [int]$pages; $i++) {
        Assert-UnchangedForeground $foreground
        try {
            $scroll.Scroll($horizontal, $vertical)
        } catch {
            # A provider may act before throwing, even on the first page. Never
            # replay an attempted pattern action through a second input method.
            throw "ScrollPattern failed after $i completed page calls; scrolling may already have occurred. Run get_app_state before retrying."
        }
        Start-Sleep -Milliseconds 40
    }
}

function Get-NativeWindowHandle($element) {
    $handle = Get-ElementInt64 $element "NativeWindowHandle"
    if ($handle -le 0) {
        return [IntPtr]::Zero
    }
    return [IntPtr]$handle
}

function Test-TextWindowHandleCandidate($process, $element, [IntPtr]$handle) {
    if ($handle -eq [IntPtr]::Zero -or $handle -eq [IntPtr]$process.MainWindowHandle -or
        (Get-NativeWindowHandle $element) -ne $handle) {
        return $false
    }
    [uint32]$owner = 0
    if ([OCUWin32]::GetWindowThreadProcessId($handle, [ref]$owner) -eq 0 -or $owner -ne $process.Id -or
        -not [OCUWin32]::IsChild([IntPtr]$process.MainWindowHandle, $handle)) {
        return $false
    }
    $controlType = Get-ElementControlTypeName $element
    $className = Get-ElementString $element "ClassName"
    return (
        $controlType -like "*Edit*" -or
        $controlType -like "*Document*" -or
        $className -like "*Edit*" -or
        $className -like "*Rich*" -or
        $className -like "*Text*"
    )
}

function Get-ObservedEditHandle($process, $record) {
    if (-not $process.Hosted -and $null -ne $record) {
        $focus = Get-NativeWindowHandle (Find-Element $process $record)
        if ($focus -ne [IntPtr]::Zero -and [long]$focus -eq $record.nativeWindowHandle) {
            return $focus
        }
    }
    throw "background_unavailable: no focused native edit control could be confirmed from the observation"
}

# Read the operation file as UTF-8 explicitly. Windows PowerShell 5.1's
# Get-Content defaults to the system ANSI code page (e.g. GBK on Chinese
# systems) for files without a BOM, which corrupts non-ASCII input such as
# Chinese text passed to set_value/type_text.
$operationFile = [System.IO.File]::Open($OperationPath, 'Open', 'Read', $PayloadShare)
$operationReader = New-Object System.IO.StreamReader($operationFile, [System.Text.Encoding]::UTF8)
try { $operationJson = $operationReader.ReadToEnd() }
finally { $operationReader.Dispose() }
$operation = $operationJson | ConvertFrom-Json

try {
    if ($operation.tool -eq "list_apps") {
        $response = [pscustomobject]@{ ok = $true; text = (List-Apps) }
    } elseif ($operation.tool -eq "get_desktop_state") {
        $desktop = Get-DesktopContext $operation.display_id
        $desktop.screenshotPngBase64 = Capture-PngBase64 $desktop.windowBounds ([IntPtr]::Zero) -Desktop
        if (-not $desktop.screenshotPngBase64) { throw "background_unavailable: could not capture the desktop." }
        Assert-DesktopContext (Get-DesktopContext $desktop.displayID) $desktop $desktop.app.pid
        $response = @{ ok = $true; snapshot = $desktop }
    } elseif ($null -ne $operation.display_id) {
        $response = Invoke-DesktopAction $operation
    } elseif ($operation.tool -eq "open_app") {
        $response = Open-InstalledApp $operation
    } elseif ($operation.tool -eq "get_app_state") {
        $observation = Resolve-ObservationOptions $operation
        $response = [pscustomobject]@{ ok = $true; snapshot = (Build-Snapshot $operation.app (Resolve-TextLimit $operation.text_limit) ([int]$operation.max_tree_nodes) ([int]$operation.max_tree_depth) $observation.include_ax $observation.include_screenshot) }
    } else {
        if ($operation.windowHandle -le 0) {
            throw "The observation did not identify a window. Run get_app_state before acting."
        }
        $process = Resolve-App ("window:{0}" -f $operation.windowHandle)
        $hwnd = [IntPtr]$process.MainWindowHandle
        if ($process.Id -ne $operation.expected_pid) {
            throw "Target process/window changed; run get_app_state before acting."
        }
        if ($process.Enabled -eq $false) { throw "background_unavailable: the selected window is disabled" }
        Assert-InputAllowed $process
        # Before anything is sent: input posted to a hung window waits in its queue and lands whenever it recovers.
        Assert-WindowResponds $hwnd $process.ProcessName
        if ($process.Hosted) { Assert-WindowResponds ([IntPtr]$process.ContentWindowHandle) $process.ProcessName }
        $element = Find-Element $process $operation.element
        $foregroundBefore = [OCUWin32]::GetForegroundWindow()
        [uint32]$foregroundPid = 0
        [void][OCUWin32]::GetWindowThreadProcessId($foregroundBefore, [ref]$foregroundPid)
        if ($foregroundBefore -eq [IntPtr]::Zero -or $foregroundPid -eq $process.Id -or $foregroundBefore -eq $hwnd) {
            throw "background_unavailable: the target is in use in the foreground"
        }
        $cursorPosition = $null
        switch ($operation.tool) {
            "click" {
                if ([int]$operation.click_count -ne 1 -or $operation.mouse_button -ne "left") {
                    throw "background_unavailable: accessibility clicks support single left clicks"
                }
                if ($null -eq $element) {
                    throw "background_unavailable: Windows background clicks require element_index"
                }
                $cursorPosition = Get-FrameCenter (Get-ElementFrame $element $null)
                if (-not $element.Current.IsEnabled -or -not (Invoke-PreferredClick $element $foregroundBefore)) {
                    throw "background_unavailable: the selected control does not support an accessibility click"
                }
            }
            "scroll" {
                if ($null -eq $element) {
                    throw "background_unavailable: Windows background scrolling requires element_index"
                }
                $scroll = Get-AxisScrollPattern $element $operation.direction
                if ($null -eq $scroll -or -not $element.Current.IsEnabled) {
                    throw "background_unavailable: the selected control does not support the requested scroll direction"
                }
                $cursorPosition = Get-FrameCenter (Get-ElementFrame $element $null)
                Invoke-Scroll $scroll $operation.direction ([double]$operation.pages) $foregroundBefore
            }
            "drag" {
                throw "background_unavailable: Windows dragging can activate the target window"
            }
            "type_text" {
                if ($null -ne $element) {
                    $textTarget = Get-NativeWindowHandle $element
                    if ([long]$textTarget -ne $operation.element.nativeWindowHandle -or
                        -not (Send-TextToEditHandle $textTarget $operation.text $element $foregroundBefore $process)) {
                        throw "background_unavailable: the selected text control does not support isolated text input; try set_value"
                    }
                } else {
                    $textTarget = Get-ObservedEditHandle $process $operation.keyboardFocusElement
                    if (-not (Send-TextToEditHandle $textTarget $operation.text $null $foregroundBefore $process -RequireFocus)) {
                        throw "background_unavailable: the focused control does not support isolated text input"
                    }
                }
                $cursorPosition = Get-FrameCenter (Get-WindowRectFrame $textTarget)
            }
            "set_value" {
                if ($null -eq $element) { throw "unknown element_index '$($operation.element.index)'" }
                if (-not $element.Current.IsEnabled) {
                    throw "background_unavailable: the selected control is disabled"
                }
                if (Test-PasswordElement $element) {
                    throw "background_unavailable: password fields cannot be verified through UI Automation"
                }
                $valuePattern = Get-CurrentPatternOrNull $element ([Windows.Automation.ValuePattern]::Pattern)
                if ($null -eq $valuePattern) {
                    throw "background_unavailable: the control has no writable value pattern"
                }
                $cursorPosition = Get-FrameCenter (Get-ElementFrame $element $null)
                Invoke-VerifiedSetValue $valuePattern ([string]$operation.value) $foregroundBefore
            }
            default {
                throw "unsupportedTool(`"$($operation.tool)`")"
            }
        }

        Start-Sleep -Milliseconds 120
        Assert-UnchangedForeground $foregroundBefore
        $response = [pscustomobject]@{
            ok = $true
            text = "Action delivered. Observe the window to verify its effect."
            cursorPosition = $cursorPosition
        }
    }
} catch {
    $message = $_.Exception.Message
    if (-not [string]::IsNullOrWhiteSpace($_.ScriptStackTrace)) {
        $message = "$message at $($_.ScriptStackTrace)"
    }
    $response = [pscustomobject]@{ ok = $false; error = $message }
}

# The host redirects stdout to a file and starts this process without a console.
$json = $response | ConvertTo-Json -Depth 50 -Compress
$bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
$output = [Console]::OpenStandardOutput()
$output.Write($bytes, 0, $bytes.Length)
$output.Flush()
