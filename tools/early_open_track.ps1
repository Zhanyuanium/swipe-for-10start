#requires -Version 7.0
<#
.SYNOPSIS
Track the reveal panel's top edge during one pull, on the bottom-taskbar layout.

.DESCRIPTION
The panel is a translucent dark surface, and on this desktop its interior has the
same grey as the wallpaper behind it: the pixel that says where the panel is is
its 2 px top border, a uniform line that differs from the closed desktop along the
panel's whole width. This tool captures one band per frame, stamps each frame with
the same Stopwatch the injection runs on, and answers the panel's top edge as the
topmost row whose sampled columns differ from the closed-menu baseline almost
everywhere. A row of content or of the auto-hidden taskbar does not pass that
test, because some of its columns equal the desktop; the border passes at nearly
every column.

The baseline is captured while the menu is closed *and the bar hidden*, which is
the state a pull starts in: the revealed auto-hidden bar is darker than the
desktop and must not be read as a panel. `-Validate` prints the two states the
caller already knows: a settled menu must read the panel's rest edge (520 px on
this layout) and a closed one must read no panel at all.

Injection and capture run on separate threads. The capture is paced by the
compositor (one BitBlt waits for one presented frame, ~17 ms), and the injection
must keep its 5 ms cadence through it: the mod ends a contact after 18 ms
without a report, so a capture inside the injection loop turns one pull into a
series of taps. Each frame carries the two stamps around its BitBlt, which bound
the moment the frame was presented.

The pull is the shared injection lifecycle: DOWN inside the taskbar band, an UPDATE every ~5 ms along a straight line away from the taskbar at
`-SpeedDipPerMs`, the contact held at the end point for `-HoldMs`, then one UP.

Output is CSV on stdout: `F,<tPre>,<tPost>,<fingerYPre>,<fingerYPost>,<top>` per
frame, with `-1` for "no panel", and one `R,<t>,<fingerY>` at the release. Times
are ms from the DOWN; finger positions are the physical y the injector sent.

.EXAMPLE
pwsh -File tools/early_open_track.ps1 -Validate
pwsh -File tools/early_open_track.ps1 -SpeedDipPerMs 3 -TravelDip 450
#>
[CmdletBinding()]
param(
    [int]$StartX = 1654,
    [int]$StartY = 1768,
    [double]$SpeedDipPerMs = 3.0,
    [int]$TravelDip = 450,
    [int]$HoldMs = 0,
    [int]$SettleMs = 700,
    [int]$Thresh = 12,
    [int]$BandX0 = 1400,
    [int]$BandX1 = 1800,
    [int]$TapAtDip = 0,
    [int]$TapMode = 0,
    [int]$Runs = 1,
    [switch]$NoCapture,
    [switch]$Validate
)

$ErrorActionPreference = 'Stop'

$code = @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class EarlyTrack {
    [StructLayout(LayoutKind.Sequential)]
    struct BIH { public int biSize, biWidth, biHeight; public short biPlanes, biBitCount;
                 public int biCompression, biSizeImage, biXPelsPerMeter, biYPelsPerMeter;
                 public int biClrUsed, biClrImportant; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int x, y; }
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int left, top, right, bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct POINTER_INFO {
        public uint pointerType, pointerId, frameId, pointerFlags;
        public IntPtr sourceDevice, hwndTarget;
        public POINT ptPixelLocation, ptHimetricLocation, ptPixelLocationRaw, ptHimetricLocationRaw;
        public uint dwTime, historyCount; public int InputData; public uint dwKeyStates;
        public ulong PerformanceCount; public int ButtonChangeType; }
    [StructLayout(LayoutKind.Sequential)] public struct POINTER_TOUCH_INFO {
        public POINTER_INFO pointerInfo; public uint touchFlags, touchMask;
        public RECT rcContact, rcContactRaw; public uint orientation, pressure; }

    const uint SRCCOPY = 0x00CC0020;
    public static int X0 = 1400, X1 = 1800;   // inside the panel, clear of its corners
    public static int Y0 = 400, Y1 = 1800;    // rows a reveal edge can occupy
    public static int STRIDE = 4;             // sampled columns
    public static int Thresh = 12;
    public static bool NoCapture = false;
    public static int TapMode = 0;   // 0 worker, 1 inline, 2 inline + moving touch
    static int W, BH, ROW;

    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateDIBSection(IntPtr dc, ref BIH bmi,
        uint u, out IntPtr bits, IntPtr s, uint o);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
    [DllImport("gdi32.dll")] static extern bool BitBlt(IntPtr d, int x, int y, int w, int h,
        IntPtr s, int sx, int sy, uint rop);
    [DllImport("user32.dll")] static extern bool InitializeTouchInjection(uint max, uint mode);
    [DllImport("user32.dll", SetLastError=true)] static extern bool InjectTouchInput(uint count, POINTER_TOUCH_INFO[] c);
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int v, int size);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);

    const uint INRANGE = 2, INCONTACT = 4, DOWN = 0x10000, UPDATE = 0x20000, UP = 0x40000;

    static IntPtr screen, mem, dib, bits;
    static byte[] buf, baseline;
    static POINTER_TOUCH_INFO[] one = new POINTER_TOUCH_INFO[1];
    static bool inited;
    static volatile bool capturing;
    static volatile int fingerY;
    static StringBuilder frames = new StringBuilder();
    static double t0;

    public static IntPtr Hwnd;

    public static double Now() { return Stopwatch.GetTimestamp() * 1000.0 / Stopwatch.Frequency; }
    static void Spin(double ms) { double e = Now() + ms; while (Now() < e) Thread.SpinWait(40); }

    public static bool MenuOpen() {
        int v = -1;
        return Hwnd != IntPtr.Zero && DwmGetWindowAttribute(Hwnd, 14, out v, 4) == 0 && v == 0;
    }

    public static string Init() {
        SetProcessDpiAwarenessContext(new IntPtr(-4));
        W = X1 - X0; BH = Y1 - Y0; ROW = W * 4;
        screen = GetDC(IntPtr.Zero);
        BIH bmi = new BIH();
        bmi.biSize = Marshal.SizeOf(typeof(BIH));
        bmi.biWidth = W; bmi.biHeight = -BH; bmi.biPlanes = 1; bmi.biBitCount = 32;
        dib = CreateDIBSection(screen, ref bmi, 0, out bits, IntPtr.Zero, 0);
        mem = CreateCompatibleDC(screen);
        SelectObject(mem, dib);
        buf = new byte[W * BH * 4];
        if (!inited) { InitializeTouchInjection(256, 3); inited = true; }
        return dib == IntPtr.Zero ? "dib failed" : "OK";
    }

    static void Grab() {
        BitBlt(mem, 0, 0, W, BH, screen, X0, Y0, SRCCOPY);
        Marshal.Copy(bits, buf, 0, buf.Length);
    }

    public static void Baseline() { Grab(); baseline = (byte[])buf.Clone(); }

    // The topmost row whose sampled columns differ from the baseline by at least
    // Thresh grey levels almost everywhere (97 % of them): the panel's top border
    // spans its width, while a row of content, the auto-hidden bar or the
    // wallpaper behind the panel has columns that match the baseline exactly. The
    // rounded corners and a few columns that happen to coincide are the 3 %.
    public static int Top() {
        int n = 0;
        for (int x = 0; x < W; x += STRIDE) n++;
        int need = (int)Math.Ceiling(n * 0.97);
        for (int y = 0; y < BH; y++) {
            int row = y * ROW;
            int count = 0;
            for (int x = 0; x < W; x += STRIDE) {
                int i = row + x * 4;
                int d = (Math.Abs(buf[i] - baseline[i]) +
                         Math.Abs(buf[i + 1] - baseline[i + 1]) +
                         Math.Abs(buf[i + 2] - baseline[i + 2])) / 3;
                if (d >= Thresh) {
                    if (++count >= need) return y + Y0;
                }
            }
        }
        return -1;
    }

    // One grab and one edge answer, for validation.
    public static int GrabTop() { Grab(); return Top(); }

    // Per-phase cost of one capture and of one scan, so the band is chosen from a
    // measurement rather than a guess.
    public static string Bench(int n) {
        double t0 = Now();
        for (int i = 0; i < n; i++) Grab();
        double t1 = Now();
        for (int i = 0; i < n; i++) Top();
        double t2 = Now();
        return "grab=" + ((t1 - t0) / n).ToString("F2") + "ms top=" +
               ((t2 - t1) / n).ToString("F2") + "ms band=" + W + "x" + BH;
    }

    static void Inject(int x, int y, uint f) {
        one[0].pointerInfo.pointerType = 2; one[0].pointerInfo.pointerId = 0;
        one[0].pointerInfo.frameId = 0; one[0].pointerInfo.pointerFlags = f;
        one[0].pointerInfo.ptPixelLocation = new POINT { x = x, y = y };
        InjectTouchInput(1, one);
    }

    // The capture thread. One BitBlt waits for one presented frame (~17 ms), so
    // this loop paces itself; nothing here may touch the contact.
    static void CaptureLoop() {
        if (NoCapture) {
            while (capturing) Thread.SpinWait(2000);
            return;
        }
        while (capturing) {
            double tPre = Now() - t0;
            int yPre = fingerY;
            Grab();
            int top = Top();
            double tPost = Now() - t0;
            frames.AppendFormat("F,{0:F1},{1:F1},{2},{3},{4}\n", tPre, tPost,
                                yPre, fingerY, top);
        }
    }

    // One pull. speedPxPerMs is physical px per ms; 2 px = 1 DIP on this layout.
    // The caller owns the menu state; this method only drives the contact.
    // `-TapAtDip` sends the same 60 ms Windows tap from this process when the
    // travel reaches it, on its own thread: the tap must not stall the contact,
    // because 18 ms without a report ends it.
    public static string Pull(int x, int yStart, double speedPxPerMs, int travelPx,
                              int holdMs, int settleMs, int tapAtPx) {
        frames.Clear();
        fingerY = yStart;
        bool tapped = false;
        t0 = Now();
        Inject(x, yStart, DOWN | INRANGE | INCONTACT);
        capturing = true;
        Thread capture = new Thread(CaptureLoop);
        capture.IsBackground = true;
        capture.Start();

        int endY = yStart - travelPx;
        double travelMs = travelPx / speedPxPerMs;
        double lastInject = t0;
        double releaseAt = -1;
        while (true) {
            double now = Now();
            double el = now - t0;
            if (releaseAt < 0) {
                double tMove = Math.Min(el, travelMs);
                int y = yStart - (int)Math.Round(speedPxPerMs * tMove);
                if (tapAtPx > 0 && !tapped && yStart - y >= tapAtPx) {
                    tapped = true;
                    frames.AppendFormat("T,{0:F1},{1}\n", el, y);
                    if (TapMode == 1) {
                        TapKey();                    // inline: the touch pauses
                    } else if (TapMode == 2) {
                        // inline key, touch keeps moving on a worker
                        tapX = x; tapY0 = yStart; tapPxPerMs = (int)(speedPxPerMs);
                        tapTravelPx = travelPx; tapT0 = t0;
                        keepingMotion = true;
                        Thread motion = new Thread(MotionLoop);
                        motion.IsBackground = true;
                        motion.Start();
                        TapKey();
                        keepingMotion = false;
                        motion.Join(500);
                        releaseAt = -1;
                        lastInject = Now();
                    } else {
                        Thread tap = new Thread(TapKey);    // worker: touch unaffected
                        tap.IsBackground = true;
                        tap.Start();
                    }
                }
                if (el >= travelMs + holdMs) {
                    Inject(x, y, UP | INRANGE);
                    releaseAt = el;
                    frames.AppendFormat("R,{0:F1},{1}\n", el, y);
                } else if (now - lastInject >= 5.0) {
                    Inject(x, y, UPDATE | INRANGE | INCONTACT);
                    fingerY = y;
                    lastInject = now;
                }
            } else if (el > releaseAt + settleMs) {
                break;
            }
            Thread.SpinWait(60);
        }
        capturing = false;
        capture.Join(2000);
        return frames.ToString() + "endY=" + endY + "\n";
    }

    static void TapKey() {
        keybd_event(0x5B, 0, 0, UIntPtr.Zero);
        Spin(60);
        keybd_event(0x5B, 0, 2, UIntPtr.Zero);
    }

    // The tap while a worker keeps the contact moving on the same path: the same
    // key, the same hold, the same stream, but the touch does not pause.
    static volatile bool keepingMotion;
    static int tapX, tapY0, tapPxPerMs, tapTravelPx;
    static double tapT0;

    static void MotionLoop() {
        double last = 0;
        while (keepingMotion) {
            double el = Now() - tapT0;
            if (el - last >= 5.0) {
                double tMove = Math.Min(el, tapTravelPx / (double)tapPxPerMs);
                int y = tapY0 - (int)Math.Round(tapPxPerMs * tMove);
                Inject(tapX, y, UPDATE | INRANGE | INCONTACT);
                fingerY = y;
                last = el;
            }
            Thread.SpinWait(80);
        }
    }
}
'@

Add-Type -TypeDefinition $code

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;
public static class LaneTap {
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    public static void Tap() { keybd_event(0x5B, 0, 0, UIntPtr.Zero); Thread.Sleep(60); keybd_event(0x5B, 0, 2, UIntPtr.Zero); }
}
'@

function Get-StartHwnd {
    $out = & winapp ui list-windows -a StartMenuExperienceHost 2>&1
    foreach ($line in $out) {
        $plain = $line -replace "`e\[[0-9;]*m", ''
        $m = [regex]::Match($plain, 'HWND\s+(\d+)')
        if ($m.Success) { return [int64]$m.Groups[1].Value }
    }
    return 0
}

[EarlyTrack]::X0 = $BandX0
[EarlyTrack]::X1 = $BandX1
[EarlyTrack]::Thresh = $Thresh
[EarlyTrack]::NoCapture = $NoCapture.IsPresent
[EarlyTrack]::TapMode = $TapMode

$dpi = @'
using System;
using System.Runtime.InteropServices;
public static class LaneDpi {
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr v);
    public static void Enable() { SetProcessDpiAwarenessContext(new IntPtr(-4)); }
}
'@
Add-Type -TypeDefinition $dpi
[LaneDpi]::Enable()

$init = [EarlyTrack]::Init()
if ($init -ne 'OK') { throw "capture init: $init" }
[EarlyTrack]::Hwnd = [IntPtr](Get-StartHwnd)
if ([EarlyTrack]::Hwnd -eq [IntPtr]::Zero) { throw "no Start window" }

function Ensure-Closed {
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        if (-not [EarlyTrack]::MenuOpen()) { break }
        [LaneTap]::Tap()
        $end = [EarlyTrack]::Now() + 1500
        while ([EarlyTrack]::Now() -lt $end) {
            if (-not [EarlyTrack]::MenuOpen()) { break }
            Start-Sleep -Milliseconds 20
        }
    }
    Start-Sleep -Milliseconds 400
    if ([EarlyTrack]::MenuOpen()) { throw "the menu is still open" }
}

Ensure-Closed

if ($Validate) {
    [EarlyTrack]::Baseline()
    "CLOSED top={0}" -f [EarlyTrack]::GrabTop()
    [LaneTap]::Tap()
    Start-Sleep -Milliseconds 1200
    "OPEN top={0}" -f [EarlyTrack]::GrabTop()
    "STATE {0}" -f $(if ([EarlyTrack]::MenuOpen()) { 'open' } else { 'closed' })
    [EarlyTrack]::Bench(10)
    exit 0
}

if (-not $NoCapture) { [EarlyTrack]::Baseline() }
# The first contact a fresh process injects does not reach the shell's Start
# toggle the way every later one does: measured, the tap of that first pull opened
# the menu 210-300 ms later (or the shell's own edge gesture opened it), while the
# second and later contacts opened it 94 ms after the tap. The cause is the
# injected stream itself — a real finger is not the first synthetic contact of a
# process — so the tool spends one pull on a warm-up contact and marks it.
"# warmup"
Ensure-Closed
[EarlyTrack]::Pull($StartX, $StartY, $SpeedDipPerMs * 2.0, $TravelDip * 2,
                   $HoldMs, $SettleMs, ($TapAtDip * 2)) | Out-Null
for ($run = 1; $run -le $Runs; $run++) {
    Ensure-Closed
    "# run $run"
    [EarlyTrack]::Pull($StartX, $StartY, $SpeedDipPerMs * 2.0, $TravelDip * 2,
                       $HoldMs, $SettleMs, ($TapAtDip * 2))
}

