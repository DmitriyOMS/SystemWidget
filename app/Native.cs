using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace SystemWidget
{
    internal static class Native
    {
        [DllImport("user32.dll")] private static extern bool ReleaseCapture();
        [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
        [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
        [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int index);
        [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int index, int value);
        [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr handle);
        [DllImport("kernel32.dll")] public static extern ulong GetTickCount64();
        [DllImport("kernel32.dll")] private static extern bool GetSystemTimes(out long idle, out long kernel, out long user);
        [DllImport("kernel32.dll")] private static extern bool GlobalMemoryStatusEx(ref MemoryStatus status);

        [StructLayout(LayoutKind.Sequential)]
        private struct MemoryStatus
        {
            public uint Length, MemoryLoad;
            public ulong TotalPhys, AvailPhys, TotalPageFile, AvailPageFile, TotalVirtual, AvailVirtual, AvailExtendedVirtual;
        }

        public const int ExStyle = -20;
        public const int ExTransparent = 0x20;
        public const int ExLayered = 0x80000;

        /// <summary>Starts the system move loop; returns when the mouse button is released.</summary>
        public static void DragWindow(IntPtr hwnd)
        {
            ReleaseCapture();
            SendMessage(hwnd, 0xA1, (IntPtr)2, IntPtr.Zero);
        }

        /// <summary>Windows 11: rounded corners and a border colour; older Windows ignores these attributes.</summary>
        public static void StyleWindow(IntPtr hwnd, Color border)
        {
            int round = 2;
            int color = border.R | (border.G << 8) | (border.B << 16);
            DwmSetWindowAttribute(hwnd, 33, ref round, 4);
            DwmSetWindowAttribute(hwnd, 34, ref color, 4);
        }

        public static bool TryGetMemory(out ulong total, out ulong available)
        {
            var status = new MemoryStatus { Length = (uint)Marshal.SizeOf(typeof(MemoryStatus)) };
            bool ok = GlobalMemoryStatusEx(ref status);
            total = status.TotalPhys;
            available = status.AvailPhys;
            return ok;
        }

        private static long lastIdle, lastTotal;

        /// <summary>CPU load since the previous call, 0-100; NaN on the first call.</summary>
        public static double ReadCpu()
        {
            if (!GetSystemTimes(out long idle, out long kernel, out long user)) return double.NaN;
            long total = kernel + user;
            long elapsed = total - lastTotal;
            double percent = lastTotal == 0 || elapsed <= 0 ? double.NaN :
                Math.Max(0, Math.Min(100, (1 - (double)(idle - lastIdle) / elapsed) * 100));
            lastIdle = idle;
            lastTotal = total;
            return percent;
        }
    }

    /// <summary>Disk read / write speed from the PhysicalDisk(_Total) performance counters.</summary>
    internal sealed class DiskCounters : IDisposable
    {
        [DllImport("pdh.dll", CharSet = CharSet.Unicode)] private static extern uint PdhOpenQuery(string source, IntPtr data, out IntPtr query);
        [DllImport("pdh.dll", CharSet = CharSet.Unicode)] private static extern uint PdhAddEnglishCounter(IntPtr query, string path, IntPtr data, out IntPtr counter);
        [DllImport("pdh.dll")] private static extern uint PdhCollectQueryData(IntPtr query);
        [DllImport("pdh.dll")] private static extern uint PdhGetFormattedCounterValue(IntPtr counter, uint format, IntPtr type, out CounterValue value);
        [DllImport("pdh.dll")] private static extern uint PdhCloseQuery(IntPtr query);

        [StructLayout(LayoutKind.Explicit)]
        private struct CounterValue
        {
            [FieldOffset(0)] public uint Status;
            [FieldOffset(8)] public double Number;
        }

        private IntPtr query, read, write;

        public DiskCounters()
        {
            if (PdhOpenQuery(null, IntPtr.Zero, out query) != 0) return;
            if (PdhAddEnglishCounter(query, @"\PhysicalDisk(_Total)\Disk Read Bytes/sec", IntPtr.Zero, out read) != 0 ||
                PdhAddEnglishCounter(query, @"\PhysicalDisk(_Total)\Disk Write Bytes/sec", IntPtr.Zero, out write) != 0) Dispose();
        }

        public double[] Read()
        {
            if (query == IntPtr.Zero || PdhCollectQueryData(query) != 0 ||
                PdhGetFormattedCounterValue(read, 0x200, IntPtr.Zero, out CounterValue input) != 0 ||
                PdhGetFormattedCounterValue(write, 0x200, IntPtr.Zero, out CounterValue output) != 0 ||
                input.Status > 1 || output.Status > 1) return null;
            return new[] { input.Number, output.Number };
        }

        public void Dispose()
        {
            if (query != IntPtr.Zero) PdhCloseQuery(query);
            query = IntPtr.Zero;
        }
    }

    /// <summary>
    /// Magnetic edges: while the window is dragged, Windows asks (WM_MOVING) where to put it;
    /// near a screen edge the answer is "exactly at the edge", so the window sticks until pulled further.
    /// </summary>
    internal sealed class EdgeSnapper : NativeWindow
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct Rect { public int Left, Top, Right, Bottom; }

        public bool Enabled = true;
        public int Threshold = 28;
        public int Gap;

        public EdgeSnapper(IntPtr handle) => AssignHandle(handle);

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x0216 && Enabled)
            {
                var r = (Rect)Marshal.PtrToStructure(m.LParam, typeof(Rect));
                int w = r.Right - r.Left, h = r.Bottom - r.Top;
                Rectangle a = Screen.FromRectangle(Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom)).WorkingArea;
                int x = r.Left, y = r.Top;
                if (Math.Abs(x - (a.Left + Gap)) <= Threshold) x = a.Left + Gap;
                else if (Math.Abs(x + w - (a.Right - Gap)) <= Threshold) x = a.Right - Gap - w;
                if (Math.Abs(y - (a.Top + Gap)) <= Threshold) y = a.Top + Gap;
                else if (Math.Abs(y + h - (a.Bottom - Gap)) <= Threshold) y = a.Bottom - Gap - h;
                r.Left = x; r.Top = y; r.Right = x + w; r.Bottom = y + h;
                Marshal.StructureToPtr(r, m.LParam, false);
                m.Result = (IntPtr)1;
                return;
            }
            base.WndProc(ref m);
        }
    }

    /// <summary>Global hotkey: a hidden message-only window receives WM_HOTKEY.</summary>
    internal sealed class GlobalHotkey : NativeWindow, IDisposable
    {
        [DllImport("user32.dll")] private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint modifiers, uint key);
        [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

        public event EventHandler Pressed;
        private bool registered;

        public GlobalHotkey() => CreateHandle(new CreateParams { Parent = new IntPtr(-3) });

        public bool Register(uint modifiers, uint key)
        {
            Unregister();
            registered = RegisterHotKey(Handle, 1, modifiers | 0x4000, key);
            return registered;
        }

        public void Unregister()
        {
            if (registered) UnregisterHotKey(Handle, 1);
            registered = false;
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x312) Pressed?.Invoke(this, EventArgs.Empty);
            base.WndProc(ref m);
        }

        public void Dispose()
        {
            Unregister();
            DestroyHandle();
        }
    }
}
