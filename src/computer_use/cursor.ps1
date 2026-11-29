param([Parameter(Mandatory = $true)][string]$PositionPath)
if ([Console]::ReadLine() -ne "run") { exit 1 }
$ErrorActionPreference = "Stop"
$position = [System.IO.File]::ReadAllText($PositionPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json

# Uses the OCU software cursor's pointer and click feedback in a Windows overlay.
Add-Type -ReferencedAssemblies System.Windows.Forms,System.Drawing -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public sealed class RustDeskComputerUseCursor : Form {
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] static extern IntPtr GetThreadDpiAwarenessContext();
    [DllImport("user32.dll")] static extern int GetAwarenessFromDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT point);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr window, uint flags);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr window, uint command);
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out RECT bounds);
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }

    static readonly Color Key = Color.Magenta;
    readonly Stopwatch elapsed = new Stopwatch();
    readonly Timer timer = new Timer();
    readonly int x, y, fromX, fromY;
    readonly bool clicked;
    readonly long target;

    static bool TargetVisibleAt(int x, int y, long target) {
        if (target == 0) return false;
        IntPtr underPoint = WindowFromPoint(new POINT { X = x, Y = y });
        IntPtr window = GetAncestor(underPoint, 2 /* GA_ROOT */);
        if (window.ToInt64() != target) return false;

        // WindowFromPoint skips disabled windows. They can still cover the target.
        // Bound the walk because the Z order can change while we inspect it.
        for (int remaining = 256; remaining > 0; remaining--) {
            window = GetWindow(window, 3 /* GW_HWNDPREV */);
            if (window == IntPtr.Zero) return true;
            if (IsWindowEnabled(window) || !IsWindowVisible(window) || IsIconic(window)) continue;
            RECT bounds;
            if (!GetWindowRect(window, out bounds) ||
                (x >= bounds.Left && x < bounds.Right && y >= bounds.Top && y < bounds.Bottom)) {
                return false;
            }
        }
        return false;
    }

    public static void Run(int x, int y, int fromX, int fromY, bool clicked, long target) {
        IntPtr perMonitorV2 = new IntPtr(-4);
        try { SetProcessDpiAwarenessContext(perMonitorV2); } catch (EntryPointNotFoundException) { }
        if (SetThreadDpiAwarenessContext(perMonitorV2) == IntPtr.Zero ||
            GetAwarenessFromDpiAwarenessContext(GetThreadDpiAwarenessContext()) != 2) {
            throw new InvalidOperationException("Cannot establish per-monitor physical coordinates for the software cursor.");
        }
        if (!TargetVisibleAt(x, y, target)) return;
        if (!TargetVisibleAt(fromX, fromY, target)) { fromX = x; fromY = y; }
        Application.Run(new RustDeskComputerUseCursor(x, y, fromX, fromY, clicked, target));
    }

    RustDeskComputerUseCursor(int x, int y, int fromX, int fromY, bool clicked, long target) {
        this.x = x; this.y = y; this.fromX = fromX; this.fromY = fromY; this.clicked = clicked;
        this.target = target;
        BackColor = Key; TransparencyKey = Key;
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false; TopMost = true; DoubleBuffered = true;
        StartPosition = FormStartPosition.Manual;
        SetBounds(fromX - 24, fromY - 24, 68, 68);
        timer.Interval = 16;
        timer.Tick += Animate;
    }

    protected override bool ShowWithoutActivation { get { return true; } }

    protected override CreateParams CreateParams {
        get {
            CreateParams settings = base.CreateParams;
            settings.ExStyle |= 0x08000000 | 0x00080000 | 0x20 | 0x80;
            return settings;
        }
    }

    protected override void OnShown(EventArgs e) {
        base.OnShown(e); elapsed.Start(); timer.Start();
    }

    void Animate(object sender, EventArgs args) {
        if (elapsed.ElapsedMilliseconds >= 1800) { timer.Stop(); Close(); return; }
        double progress = 1 - Math.Pow(1 - Math.Min(1.0, elapsed.Elapsed.TotalSeconds / 0.22), 3);
        int nextX = (int)Math.Round(fromX + (x - fromX) * progress);
        int nextY = (int)Math.Round(fromY + (y - fromY) * progress);
        if (!TargetVisibleAt(nextX, nextY, target)) { timer.Stop(); Close(); return; }
        SetBounds(nextX - 24, nextY - 24, 68, 68);
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs paint) {
        Graphics graphics = paint.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        double progress = Math.Max(0, Math.Min(1.0, (elapsed.Elapsed.TotalSeconds - 0.22) / 0.55));
        if (clicked && progress < 1) {
            float radius = 5 + (float)progress * 18;
            using (Pen ring = new Pen(Color.FromArgb((int)(140 * (1 - progress)), 41, 143, 128), 2))
                graphics.DrawEllipse(ring, 24 - radius, 24 - radius, radius * 2, radius * 2);
        }
        using (GraphicsPath path = new GraphicsPath()) {
            path.AddLine(24, 24, 30, 46);
            path.AddBezier(30, 46, 31, 49, 33, 47, 35, 44);
            path.AddLine(35, 44, 38, 38);
            path.AddLine(38, 38, 45, 34);
            path.AddBezier(45, 34, 47, 33, 46, 31, 43, 30);
            path.CloseFigure();
            using (Brush fill = new SolidBrush(Color.FromArgb(235, 252, 245))) graphics.FillPath(fill, path);
            using (Pen edge = new Pen(Color.FromArgb(43, 122, 110), 1.6f)) {
                edge.LineJoin = LineJoin.Round;
                graphics.DrawPath(edge, path);
            }
        }
    }
}
"@
[RustDeskComputerUseCursor]::Run([int]$position.x, [int]$position.y, [int]$position.fromX, [int]$position.fromY, [bool]$position.clicked, [long]$position.target)
