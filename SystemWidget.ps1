param([switch]$Check, [string]$Snapshot)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public sealed class WidgetDisk : IDisposable {
    [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
    private static extern uint PdhOpenQuery(string source, IntPtr data, out IntPtr query);
    [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
    private static extern uint PdhAddEnglishCounter(IntPtr query, string path, IntPtr data, out IntPtr counter);
    [DllImport("pdh.dll")]
    private static extern uint PdhCollectQueryData(IntPtr query);
    [DllImport("pdh.dll")]
    private static extern uint PdhGetFormattedCounterValue(IntPtr counter, uint format, IntPtr type, out CounterValue value);
    [DllImport("pdh.dll")]
    private static extern uint PdhCloseQuery(IntPtr query);

    [StructLayout(LayoutKind.Explicit)]
    private struct CounterValue {
        [FieldOffset(0)] public uint Status;
        [FieldOffset(8)] public double Number;
    }

    private IntPtr query, read, write;
    public WidgetDisk() {
        if (PdhOpenQuery(null, IntPtr.Zero, out query) != 0) return;
        if (PdhAddEnglishCounter(query, @"\PhysicalDisk(_Total)\Disk Read Bytes/sec", IntPtr.Zero, out read) != 0 ||
            PdhAddEnglishCounter(query, @"\PhysicalDisk(_Total)\Disk Write Bytes/sec", IntPtr.Zero, out write) != 0) Dispose();
    }

    public double[] Read() {
        CounterValue input, output;
        if (query == IntPtr.Zero || PdhCollectQueryData(query) != 0 ||
            PdhGetFormattedCounterValue(read, 0x200, IntPtr.Zero, out input) != 0 ||
            PdhGetFormattedCounterValue(write, 0x200, IntPtr.Zero, out output) != 0 ||
            input.Status > 1 || output.Status > 1) return null;
        return new double[] { input.Number, output.Number };
    }

    public void Dispose() {
        if (query != IntPtr.Zero) PdhCloseQuery(query);
        query = IntPtr.Zero;
    }
}

public static class WidgetCpu {
    [DllImport("kernel32.dll")]
    private static extern bool GetSystemTimes(out long idle, out long kernel, out long user);

    private static long lastIdle, lastTotal;

    public static double Read() {
        long idle, kernel, user;
        if (!GetSystemTimes(out idle, out kernel, out user)) return double.NaN;
        long total = kernel + user;
        long elapsed = total - lastTotal;
        double percent = lastTotal == 0 || elapsed <= 0 ? double.NaN :
            Math.Max(0, Math.Min(100, (1 - (double)(idle - lastIdle) / elapsed) * 100));
        lastIdle = idle;
        lastTotal = total;
        return percent;
    }
}

public static class WidgetNative {
    [DllImport("user32.dll")] private static extern bool ReleaseCapture();
    [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
    [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int index);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int index, int value);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr handle);
    [DllImport("kernel32.dll")] public static extern ulong GetTickCount64();

    // Starts the system move loop; returns when the mouse button is released.
    public static void DragWindow(IntPtr hwnd) {
        ReleaseCapture();
        SendMessage(hwnd, 0xA1, (IntPtr)2, IntPtr.Zero);
    }

    // Windows 11: rounded corners and a border colour; older Windows simply ignores these attributes.
    public static void StyleWindow(IntPtr hwnd, int borderColor) {
        int round = 2;
        DwmSetWindowAttribute(hwnd, 33, ref round, 4);
        DwmSetWindowAttribute(hwnd, 34, ref borderColor, 4);
    }
}

// Magnetic edges: while the window is dragged, Windows asks (WM_MOVING) where to put it;
// near a screen edge the answer is "exactly at the edge", so the window sticks until pulled further.
public sealed class WidgetSnapper : NativeWindow {
    [StructLayout(LayoutKind.Sequential)]
    private struct RECT { public int Left, Top, Right, Bottom; }

    public bool Enabled = true;
    public int Threshold = 24;
    public int Gap = 0;

    public WidgetSnapper(IntPtr handle) { AssignHandle(handle); }

    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0216 && Enabled) {
            RECT r = (RECT)Marshal.PtrToStructure(m.LParam, typeof(RECT));
            int w = r.Right - r.Left, h = r.Bottom - r.Top;
            System.Drawing.Rectangle a = Screen.FromRectangle(System.Drawing.Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom)).WorkingArea;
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

// Global hotkey: a hidden message-only window receives WM_HOTKEY.
public sealed class WidgetHotkey : NativeWindow, IDisposable {
    [DllImport("user32.dll")] private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    public event EventHandler Pressed;
    private bool registered;

    public WidgetHotkey() {
        CreateParams cp = new CreateParams();
        cp.Parent = new IntPtr(-3);
        CreateHandle(cp);
    }

    public bool Register(uint modifiers, uint key) {
        Unregister();
        registered = RegisterHotKey(Handle, 1, modifiers | 0x4000, key);
        return registered;
    }

    public void Unregister() {
        if (registered) UnregisterHotKey(Handle, 1);
        registered = false;
    }

    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x312 && Pressed != null) Pressed(this, EventArgs.Empty);
        base.WndProc(ref m);
    }

    public void Dispose() {
        Unregister();
        DestroyHandle();
    }
}
'@

# Sharp text at 125-150 % screen scaling: the widget sizes itself from the real DPI.
if (-not $Check) { [void][WidgetNative]::SetProcessDPIAware() }
$screenGraphics = [Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
$dpiScale = $screenGraphics.DpiX / 96
$screenGraphics.Dispose()

$computer = New-Object Microsoft.VisualBasic.Devices.ComputerInfo
$disk = New-Object System.IO.DriveInfo ([System.IO.Path]::GetPathRoot($env:SystemRoot))
$dataDir = Join-Path $env:LOCALAPPDATA 'SystemWidget'

# ---------- Background worker: everything slow runs here, not in the window thread ----------
# $want (set before each run) says what to collect; globals keep state between runs.
$workerScript = {
    $result = @{}

    if ($want.Sensors) {
        $result.SensorsAsked = $true
        try {
            $sensors = @(Get-CimInstance -Namespace root/LibreHardwareMonitor -ClassName Sensor -OperationTimeoutSec 3 -ErrorAction Stop |
                Where-Object { $null -ne $_.Value -and -not [double]::IsNaN($_.Value) })
            $result.HasSensors = $sensors.Count -gt 0
            $cpu = @($sensors | Where-Object { $_.SensorType -eq 'Temperature' -and $_.Identifier -match '^/(intelcpu|amdcpu)/' })
            $package = @($cpu | Where-Object { $_.Name -match 'CPU Package|\(Tctl/Tdie\)' })
            if ($package.Count) { $cpu = $package }
            if ($cpu.Count) { $result.CpuTemp = ($cpu | Measure-Object Value -Maximum).Maximum }

            $gpus = @($sensors | Where-Object { $_.Identifier -match '^/gpu-[^/]+/[^/]+/' } |
                Group-Object { ($_.Identifier -split '/')[1..2] -join '/' })
            $gpu = $gpus | Sort-Object { ($_.Group | Where-Object { $_.SensorType -eq 'Load' -and $_.Name -eq 'GPU Core' } | Select-Object -First 1).Value } -Descending |
                Select-Object -First 1
            if ($gpu) {
                $result.GpuLoad = ($gpu.Group | Where-Object { $_.SensorType -eq 'Load' -and $_.Name -eq 'GPU Core' } | Select-Object -First 1).Value
                $result.GpuTemp = ($gpu.Group | Where-Object { $_.SensorType -eq 'Temperature' -and $_.Name -eq 'GPU Core' } | Select-Object -First 1).Value
                $vram = $gpu.Group | Where-Object { $_.SensorType -in @('SmallData', 'Data') -and $_.Name -eq 'GPU Memory Used' } | Select-Object -First 1
                if ($vram) {
                    $result.Vram = [double]$vram.Value
                    if ($vram.SensorType -eq 'SmallData') { $result.Vram = $result.Vram / 1024 }
                }
            }
            $ssd = @($sensors | Where-Object { $_.SensorType -eq 'Temperature' -and $_.Identifier -match '^/(nvme|ssd)/' })
            if ($ssd.Count) { $result.SsdTemp = ($ssd | Measure-Object Value -Maximum).Maximum }
            $fans = @($sensors | Where-Object { $_.SensorType -eq 'Fan' })
            if ($fans.Count) { $result.Fan = ($fans | Measure-Object Value -Maximum).Maximum }
        } catch { $result.HasSensors = $false }
    }

    if ($want.Processes) {
        # Raw counters: CPU % is computed from the difference with the previous run.
        try {
            $cores = [Environment]::ProcessorCount
            $rows = Get-CimInstance Win32_PerfRawData_PerfProc_Process -OperationTimeoutSec 5 -ErrorAction Stop -Property Name, IDProcess, PercentProcessorTime, WorkingSetPrivate, Timestamp_Sys100NS
            $previous = $global:processPrevious
            $current = @{}
            $cpu = @{}
            $ram = @{}
            foreach ($row in $rows) {
                if ($row.Name -eq '_Total' -or $row.Name -eq 'Idle') { continue }
                $name = $row.Name -replace '#\d+$', ''
                $current[$row.IDProcess] = @([double]$row.PercentProcessorTime, [double]$row.Timestamp_Sys100NS)
                $ram[$name] += [double]$row.WorkingSetPrivate
                if ($previous -and $previous.ContainsKey($row.IDProcess)) {
                    $before = $previous[$row.IDProcess]
                    $elapsed = [double]$row.Timestamp_Sys100NS - $before[1]
                    if ($elapsed -gt 0) { $cpu[$name] += 100 * ([double]$row.PercentProcessorTime - $before[0]) / $elapsed / $cores }
                }
            }
            $global:processPrevious = $current
            if ($previous) {
                $result.TopCpu = @($cpu.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 3 |
                    ForEach-Object { @{ Name = $_.Key; Value = [Math]::Max(0.0, [double]$_.Value) } })
            }
            $result.TopRam = @($ram.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 3 |
                ForEach-Object { @{ Name = $_.Key; Value = $_.Value } })
        } catch {}
    }

    if ($want.PingHost) {
        $result.PingAsked = $true
        try {
            $reply = (New-Object Net.NetworkInformation.Ping).Send($want.PingHost, 1000)
            $result.Ping = if ($reply.Status -eq 'Success') { [double]$reply.RoundtripTime } else { -1 }
        } catch { $result.Ping = -1 }
    }

    if ($want.Wifi) {
        $result.WifiAsked = $true
        try {
            $ssid = $null
            $signal = $null
            foreach ($line in @(netsh wlan show interfaces 2>$null)) {
                if (-not $ssid -and $line -match '^\s*SSID\s*:\s*(.+?)\s*$') { $ssid = $Matches[1] }
                elseif ($null -eq $signal -and $line -match ':\s*(\d{1,3})\s*%\s*$') { $signal = [int]$Matches[1] }
            }
            $result.Wifi = @{ Ssid = $ssid; Signal = $signal }
        } catch {}
    }

    if ($want.Health) {
        # SMART status changes rarely: ask Windows once in five minutes.
        if (-not $global:healthTime -or ((Get-Date) - $global:healthTime).TotalMinutes -ge 5) {
            $global:healthTime = Get-Date
            try {
                $disks = @(Get-PhysicalDisk -ErrorAction Stop)
                $wear = $null
                foreach ($physical in $disks) {
                    try {
                        $counter = $physical | Get-StorageReliabilityCounter -ErrorAction Stop
                        if ($null -ne $counter.Wear) { $wear = [Math]::Max([double]$wear, [double]$counter.Wear) }
                    } catch {}
                }
                $states = @($disks | ForEach-Object { [string]$_.HealthStatus })
                $status = if ($states -contains 'Unhealthy') { 'Unhealthy' } elseif ($states -contains 'Warning') { 'Warning' } else { 'Healthy' }
                $global:health = @{ Status = $status; Count = $disks.Count; Wear = $wear }
            } catch { $global:health = @{ Status = 'Unknown' } }
        }
        $result.Health = $global:health
    }
    $result
}

# ---------- Appearance ----------
function New-Color($r, $g, $b) { [Drawing.Color]::FromArgb($r, $g, $b) }
$themes = @{
    Dark = @{
        Back   = New-Color 24 29 40
        Header = New-Color 18 22 31
        Field  = New-Color 33 40 54
        Hover  = New-Color 38 46 62
        Line   = New-Color 44 52 68
        Text   = New-Color 231 237 246
        Muted  = New-Color 140 154 176
        Group  = New-Color 110 180 255
        Accent = New-Color 96 170 255
        Warn   = New-Color 240 184 76
        Danger = New-Color 242 104 92
    }
    Light = @{
        Back   = New-Color 248 249 251
        Header = New-Color 234 237 243
        Field  = New-Color 255 255 255
        Hover  = New-Color 219 225 234
        Line   = New-Color 208 214 224
        Text   = New-Color 27 32 42
        Muted  = New-Color 88 100 120
        Group  = New-Color 16 96 200
        Accent = New-Color 18 104 214
        Warn   = New-Color 168 104 0
        Danger = New-Color 196 46 36
    }
}
$closeHover = New-Color 196 43 28
$colors = @{}
foreach ($key in $themes.Dark.Keys) { $colors[$key] = $themes.Dark[$key] }

function New-Fonts($factor) {
    @{
        Row   = New-Object Drawing.Font('Segoe UI', (9.75 * $factor))
        Title = New-Object Drawing.Font('Segoe UI Semibold', (10 * $factor))
        Group = New-Object Drawing.Font('Segoe UI Semibold', (9 * $factor))
        Small = New-Object Drawing.Font('Segoe UI', (8.25 * $factor))
        Icon  = New-Object Drawing.Font('Segoe MDL2 Assets', (10 * $factor))
        Page  = New-Object Drawing.Font('Segoe UI Semibold', (13 * $factor))
    }
}
$settingsFonts = New-Fonts 1

# Every control registers the theme colours and font it uses, so theme and scale switches repaint everything.
$themed = New-Object System.Collections.ArrayList
$listThemed = New-Object System.Collections.ArrayList
function Register-Themed($control, $fore = $null, $back = $null, $font = $null, [switch]$Widget, $list = $themed) {
    [void]$list.Add(@{ Control = $control; Fore = $fore; Back = $back; Font = $font; Widget = [bool]$Widget })
    Set-ControlTheme $list[$list.Count - 1]
    $control
}
function Set-ControlTheme($entry) {
    $control = $entry.Control
    if ($entry.Fore) { $control.ForeColor = $colors[$entry.Fore] }
    if ($entry.Back) { $control.BackColor = $colors[$entry.Back] }
    if ($control -is [Windows.Forms.ButtonBase] -and $control.FlatStyle -eq 'Flat') {
        $control.FlatAppearance.MouseOverBackColor = $colors.Hover
        if ($control -is [Windows.Forms.Button]) { $control.FlatAppearance.BorderColor = $colors.Accent }
        else { $control.FlatAppearance.BorderColor = $colors.Muted; $control.FlatAppearance.CheckedBackColor = $colors.Back }
    }
}

# ---------- Metrics catalogue ----------
# Sensor: needs Libre Hardware Monitor. Spark: how the mini graph is scaled. Rows: lines the metric takes.
$groups = @(
    @{ Id = 'System'; Title = 'Система'; Items = @(
        @{ Key = 'Clock'; Caption = 'Время' }
        @{ Key = 'Uptime'; Caption = 'Без перезагрузки' }) }
    @{ Id = 'Cpu'; Title = 'Процессор'; Items = @(
        @{ Key = 'CpuLoad'; Caption = 'Загрузка'; Spark = 'Percent' }
        @{ Key = 'CpuTemp'; Caption = 'Температура'; Sensor = $true; Spark = 'Temp' }) }
    @{ Id = 'Memory'; Title = 'Память и диск'; Items = @(
        @{ Key = 'Ram'; Caption = 'Оперативная память'; Spark = 'Percent' }
        @{ Key = 'DiskFree'; Caption = ('Свободно на ' + $disk.Name.TrimEnd('\')) }
        @{ Key = 'DiskIo'; Caption = 'Чтение / запись'; Spark = 'Auto' }
        @{ Key = 'SsdTemp'; Caption = 'Температура SSD'; Sensor = $true; Spark = 'Temp' }
        @{ Key = 'DiskHealth'; Caption = 'Здоровье дисков' }) }
    @{ Id = 'Gpu'; Title = 'Видеокарта'; Items = @(
        @{ Key = 'GpuLoad'; Caption = 'Загрузка'; Sensor = $true; Spark = 'Percent' }
        @{ Key = 'GpuTemp'; Caption = 'Температура'; Sensor = $true; Spark = 'Temp' }
        @{ Key = 'Vram'; Caption = 'Видеопамять'; Sensor = $true; Spark = 'Auto' }) }
    @{ Id = 'Net'; Title = 'Сеть'; Items = @(
        @{ Key = 'Net'; Caption = 'Приём / отправка'; Spark = 'Auto' }
        @{ Key = 'Ping'; Caption = 'Пинг'; Spark = 'Auto' }
        @{ Key = 'Wifi'; Caption = 'Wi‑Fi' }
        @{ Key = 'TrafficDay'; Caption = 'Трафик за сегодня' }
        @{ Key = 'TrafficMonth'; Caption = 'Трафик за месяц' }) }
    @{ Id = 'TopCpu'; Title = 'Процессы · нагрузка ЦП'; Items = @(
        @{ Key = 'TopCpu'; Caption = 'Больше всех грузят ЦП'; Rows = 3 }) }
    @{ Id = 'TopRam'; Title = 'Процессы · память'; Items = @(
        @{ Key = 'TopRam'; Caption = 'Больше всех занимают памяти'; Rows = 3 }) }
    @{ Id = 'Power'; Title = 'Питание и охлаждение'; Items = @(
        @{ Key = 'Fan'; Caption = 'Вентиляторы, макс.'; Sensor = $true; Spark = 'Auto' }
        @{ Key = 'Battery'; Caption = 'Батарея' }) }
)
$metrics = @{}
foreach ($group in $groups) {
    foreach ($item in $group.Items) {
        if (-not $item.Rows) { $item.Rows = 1 }
        $item.Group = $group
        $item.ValueRole = 'Muted'
        $item.History = New-Object System.Collections.Generic.List[double]
        $item.Last = $null
        $metrics[$item.Key] = $item
    }
}

# Alert thresholds: red colour, notification; yellow starts Warn units earlier.
$alertDefs = [ordered]@{
    CpuLoad  = @{ Caption = 'Загрузка ЦП'; Unit = '%'; Default = 95; Min = 50; Max = 100; Warn = 15 }
    CpuTemp  = @{ Caption = 'Температура ЦП'; Unit = '°C'; Default = 90; Min = 50; Max = 110; Warn = 15 }
    Ram      = @{ Caption = 'Занято ОЗУ'; Unit = '%'; Default = 92; Min = 50; Max = 100; Warn = 12 }
    DiskFree = @{ Caption = ('Свободно на ' + $disk.Name.TrimEnd('\') + ' меньше'); Unit = '%'; Default = 5; Min = 1; Max = 50; Below = $true }
    GpuLoad  = @{ Caption = 'Загрузка ГП'; Unit = '%'; Default = 97; Min = 50; Max = 100; Warn = 12 }
    GpuTemp  = @{ Caption = 'Температура ГП'; Unit = '°C'; Default = 88; Min = 50; Max = 110; Warn = 13 }
    SsdTemp  = @{ Caption = 'Температура SSD'; Unit = '°C'; Default = 70; Min = 40; Max = 100; Warn = 10 }
    Ping     = @{ Caption = 'Пинг'; Unit = 'мс'; Default = 250; Min = 20; Max = 2000; Warn = 150 }
}

$trayChoices = [ordered]@{
    Logo = 'Логотип'; CpuLoad = 'Загрузка ЦП'; CpuTemp = 'Температура ЦП'; Ram = 'Занято ОЗУ'; GpuLoad = 'Загрузка ГП'; GpuTemp = 'Температура ГП'
}
$scaleChoices = @(50, 60, 70, 80, 90, 100, 115, 130, 150)
$gapChoices = [ordered]@{ 0 = 'вплотную'; 8 = '8 пикселей'; 16 = '16 пикселей' }

# ---------- Settings ----------
$settingsPath = Join-Path $dataDir 'settings.json'
$settings = @{
    Hidden = New-Object 'System.Collections.Generic.HashSet[string]'
    GroupOrder = New-Object 'System.Collections.Generic.List[string]'
    MetricOrder = New-Object 'System.Collections.Generic.List[string]'
    TopMost = $true; Theme = 'Dark'; TrayOnClose = $false; X = $null; Y = $null
    Scale = 100; Opacity = 100; Sparklines = $true; ClickThrough = $false; Snap = $true; SnapGap = 0
    Hotkey = ''; TrayMetric = 'Logo'; PingHost = '8.8.8.8'
    Alerts = $true; AlertMinutes = 5; Thresholds = @{}
}
foreach ($key in $alertDefs.Keys) { $settings.Thresholds[$key] = $alertDefs[$key].Default }
try {
    if (Test-Path -LiteralPath $settingsPath) {
        $saved = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($key in @($saved.Hidden)) { if ($key -and $metrics.ContainsKey($key)) { [void]$settings.Hidden.Add($key) } }
        foreach ($id in @($saved.GroupOrder)) { if ($id -and (@($groups | ForEach-Object { $_.Id }) -contains $id) -and -not $settings.GroupOrder.Contains($id)) { $settings.GroupOrder.Add($id) } }
        foreach ($key in @($saved.MetricOrder)) { if ($key -and $metrics.ContainsKey($key) -and -not $settings.MetricOrder.Contains($key)) { $settings.MetricOrder.Add($key) } }
        foreach ($name in 'TopMost', 'TrayOnClose', 'Sparklines', 'ClickThrough', 'Snap', 'Alerts') {
            if ($null -ne $saved.$name) { $settings[$name] = [bool]$saved.$name }
        }
        if ($saved.Theme -and $themes.ContainsKey([string]$saved.Theme)) { $settings.Theme = [string]$saved.Theme }
        if ($scaleChoices -contains [int]$saved.Scale) { $settings.Scale = [int]$saved.Scale }
        if ($null -ne $saved.SnapGap -and $gapChoices.Contains([int]$saved.SnapGap)) { $settings.SnapGap = [int]$saved.SnapGap }
        if ($saved.Opacity) { $settings.Opacity = [Math]::Max(30, [Math]::Min(100, [int]$saved.Opacity)) }
        if ($null -ne $saved.Hotkey) { $settings.Hotkey = [string]$saved.Hotkey }
        if ($saved.TrayMetric -and $trayChoices.Contains([string]$saved.TrayMetric)) { $settings.TrayMetric = [string]$saved.TrayMetric }
        if ($saved.PingHost) { $settings.PingHost = [string]$saved.PingHost }
        if ($saved.AlertMinutes) { $settings.AlertMinutes = [Math]::Max(1, [Math]::Min(120, [int]$saved.AlertMinutes)) }
        foreach ($key in $alertDefs.Keys) {
            $value = $saved.Thresholds.$key
            if ($null -ne $value) { $settings.Thresholds[$key] = [Math]::Max($alertDefs[$key].Min, [Math]::Min($alertDefs[$key].Max, [int]$value)) }
        }
        if ($null -ne $saved.X -and $null -ne $saved.Y) { $settings.X = [int]$saved.X; $settings.Y = [int]$saved.Y }
    }
} catch {}
# New groups and metrics go to the end of the saved order.
foreach ($group in $groups) {
    if (-not $settings.GroupOrder.Contains($group.Id)) { $settings.GroupOrder.Add($group.Id) }
    foreach ($item in $group.Items) { if (-not $settings.MetricOrder.Contains($item.Key)) { $settings.MetricOrder.Add($item.Key) } }
}

function Save-Settings {
    if ($Check) { return }
    try {
        [void](New-Item -ItemType Directory -Force -Path $dataDir)
        [ordered]@{
            Hidden       = @($settings.Hidden | Sort-Object)
            GroupOrder   = @($settings.GroupOrder)
            MetricOrder  = @($settings.MetricOrder)
            TopMost      = $settings.TopMost
            Theme        = $settings.Theme
            TrayOnClose  = $settings.TrayOnClose
            Scale        = $settings.Scale
            Opacity      = $settings.Opacity
            Sparklines   = $settings.Sparklines
            ClickThrough = $settings.ClickThrough
            Snap         = $settings.Snap
            SnapGap      = $settings.SnapGap
            Hotkey       = $settings.Hotkey
            TrayMetric   = $settings.TrayMetric
            PingHost     = $settings.PingHost
            Alerts       = $settings.Alerts
            AlertMinutes = $settings.AlertMinutes
            Thresholds   = $settings.Thresholds
            X            = $form.Left
            Y            = $form.Top
        } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $settingsPath -Encoding UTF8
    } catch {}
}

function Test-Shown($key) { -not $settings.Hidden.Contains($key) }
function Get-OrderedGroups { $groups | Sort-Object { $settings.GroupOrder.IndexOf($_.Id) } }
function Get-OrderedItems($group) { $group.Items | Sort-Object { $settings.MetricOrder.IndexOf($_.Key) } }
function Test-SensorsWanted {
    foreach ($item in $metrics.Values) { if ($item.Sensor -and (Test-Shown $item.Key)) { return $true } }
    $settings.TrayMetric -in @('CpuTemp', 'GpuLoad', 'GpuTemp')
}

# ---------- Traffic totals (kept between runs) ----------
$trafficPath = Join-Path $dataDir 'traffic.json'
$traffic = @{ Day = ''; DayIn = 0.0; DayOut = 0.0; Month = ''; MonthIn = 0.0; MonthOut = 0.0 }
try {
    if (Test-Path -LiteralPath $trafficPath) {
        $saved = Get-Content -LiteralPath $trafficPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($name in @($traffic.Keys)) { if ($null -ne $saved.$name) { $traffic[$name] = $saved.$name } }
    }
} catch {}
function Add-Traffic($received, $sent) {
    $now = Get-Date
    $day = $now.ToString('yyyy-MM-dd')
    $month = $now.ToString('yyyy-MM')
    if ($traffic.Day -ne $day) { $traffic.Day = $day; $traffic.DayIn = 0.0; $traffic.DayOut = 0.0 }
    if ($traffic.Month -ne $month) { $traffic.Month = $month; $traffic.MonthIn = 0.0; $traffic.MonthOut = 0.0 }
    $traffic.DayIn += $received; $traffic.DayOut += $sent
    $traffic.MonthIn += $received; $traffic.MonthOut += $sent
}
function Save-Traffic {
    if ($Check) { return }
    try {
        [void](New-Item -ItemType Directory -Force -Path $dataDir)
        $traffic | ConvertTo-Json | Set-Content -LiteralPath $trafficPath -Encoding UTF8
    } catch {}
}

# ---------- Shared control helpers ----------
$state = @{
    Scale = $dpiScale * $settings.Scale / 100; Pending = $null; Want = $null; Network = @{}; NetworkTime = $null
    Sensors = $null; HasWifiAdapter = $false; Syncing = $false; TrayHandle = [IntPtr]::Zero; TrayKey = $null
    AlertCount = @{}; AlertTime = @{}; Exiting = $false; TrayHintShown = $false; Ticks = 0
}
$widgetFonts = New-Fonts ($settings.Scale / 100)
function Px($value) { [int][Math]::Round($value * $state.Scale) }
function Pd($value) { [int][Math]::Round($value * $dpiScale) }

function New-Text($parent, $text, $font, $role, [switch]$Widget, $align = 'MiddleLeft', $list = $themed) {
    $label = New-Object Windows.Forms.Label
    $label.Text = $text
    $label.BackColor = [Drawing.Color]::Transparent
    $label.TextAlign = $align
    $label.AutoSize = $false
    $label.AutoEllipsis = $true
    $label.UseMnemonic = $false
    $label.Font = if ($Widget) { $widgetFonts[$font] } else { $settingsFonts[$font] }
    $parent.Controls.Add($label)
    Register-Themed $label $role $null $font -Widget:$Widget -list $list
}

function New-RoundedPath($x, $y, $w, $h, $r) {
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $d = 2 * $r
    $path.AddArc($x, $y, $d, $d, 180, 90)
    $path.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $path.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $path.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $path.CloseFigure()
    $path
}

function Set-DoubleBuffered($control) {
    $property = $control.GetType().GetProperty('DoubleBuffered', [Reflection.BindingFlags]'Instance, NonPublic')
    $property.SetValue($control, $true, $null)
}

function Set-WindowBorder($window) {
    if (-not $window.IsHandleCreated) { return }
    $c = $colors.Line
    [WidgetNative]::StyleWindow($window.Handle, $c.R -bor ($c.G -shl 8) -bor ($c.B -shl 16))
}

function New-HeaderButton($parent, $glyph, $isClose, $tip, $font, [switch]$Widget) {
    $button = New-Text $parent $glyph $font $null -Widget:$Widget 'MiddleCenter'
    $button.Cursor = [Windows.Forms.Cursors]::Hand
    $button.Tag = $isClose
    $button.ForeColor = $colors.Muted
    $button.Add_MouseEnter({
        if ($this.Tag) { $this.BackColor = $closeHover; $this.ForeColor = [Drawing.Color]::White }
        else { $this.BackColor = $colors.Hover; $this.ForeColor = $colors.Text }
    })
    $button.Add_MouseLeave({ $this.BackColor = [Drawing.Color]::Transparent; $this.ForeColor = $colors.Muted })
    $toolTip.SetToolTip($button, $tip)
    $button
}
$toolTip = New-Object Windows.Forms.ToolTip

# ---------- Widget window ----------
$form = New-Object Windows.Forms.Form
$form.Text = 'Системный виджет'
$form.FormBorderStyle = 'None'
$form.ShowInTaskbar = $false
$form.TopMost = $settings.TopMost
$form.StartPosition = 'Manual'
$form.AutoScaleMode = 'None'
Set-DoubleBuffered $form
$iconPath = Join-Path $PSScriptRoot 'logo.ico'
$appIcon = $null
if (Test-Path -LiteralPath $iconPath) { try { $appIcon = New-Object Drawing.Icon($iconPath); $form.Icon = $appIcon } catch {} }
[void](Register-Themed $form 'Text' 'Back')
$form.Add_HandleCreated({
    Set-WindowBorder $form
    Set-WindowStyle
    $state.Snapper = New-Object WidgetSnapper($form.Handle)
    Update-Snapper
})

$header = New-Object Windows.Forms.Panel
$form.Controls.Add($header)
[void](Register-Themed $header $null 'Header')
$titleLabel = New-Text $header 'Система' 'Title' 'Text' -Widget
$gearButton = New-HeaderButton $header ([string][char]0xE713) $false 'Настройки' 'Icon' -Widget
$closeButton = New-HeaderButton $header ([string][char]0xE8BB) $true 'Закрыть' 'Icon' -Widget
$closeButton.Add_Click({ $form.Close() })
$gearButton.Add_Click({ Show-Settings })
$dragHandler = {
    if ($_.Button -eq 'Left') {
        [WidgetNative]::DragWindow($form.Handle)
        Complete-Drag
    }
}
$header.Add_MouseDown($dragHandler)
$titleLabel.Add_MouseDown($dragHandler)

foreach ($group in $groups) {
    $group.Label = New-Text $form $group.Title 'Group' 'Group' -Widget 'BottomLeft'
    foreach ($item in $group.Items) {
        $item.Pairs = @(for ($row = 0; $row -lt $item.Rows; $row++) {
            $caption = if ($item.Rows -eq 1) { $item.Caption } else { '—' }
            @{
                Caption = New-Text $form $caption 'Row' 'Muted' -Widget
                Value   = New-Text $form '—' 'Row' $null -Widget 'MiddleRight'
            }
        })
    }
}
$metrics.Ping.Pairs[0].Caption.Text = 'Пинг ' + $settings.PingHost
$footerLabel = New-Text $form '' 'Small' 'Muted' -Widget 'TopLeft'
$footerLabel.AutoEllipsis = $false

# Border and mini graphs are painted on the window itself.
$form.Add_Paint({
    $g = $_.Graphics
    $pen = New-Object Drawing.Pen($colors.Line)
    $g.DrawRectangle($pen, 0, 0, $form.ClientSize.Width - 1, $form.ClientSize.Height - 1)
    $pen.Dispose()
    if (-not $settings.Sparklines) { return }
    $g.SmoothingMode = 'AntiAlias'
    foreach ($item in $metrics.Values) {
        if (-not $item.Spark -or -not $item.SparkRect -or $item.History.Count -lt 2 -or -not (Test-Shown $item.Key)) { continue }
        $rect = $item.SparkRect
        $values = $item.History
        switch ($item.Spark) {
            'Percent' { $low = 0; $high = 100 }
            'Temp' { $low = 20; $high = [Math]::Max(100.0, [double]($values | Measure-Object -Maximum).Maximum) }
            default { $low = 0; $high = [Math]::Max(1e-9, ($values | Measure-Object -Maximum).Maximum * 1.15) }
        }
        $points = New-Object 'Drawing.PointF[]' $values.Count
        $step = $rect.Width / [Math]::Max(1, $state.HistorySize - 1)
        $start = $rect.Right - $step * ($values.Count - 1)
        for ($i = 0; $i -lt $values.Count; $i++) {
            $share = ([Math]::Min($high, [Math]::Max($low, $values[$i])) - $low) / ($high - $low)
            $points[$i] = New-Object Drawing.PointF(($start + $step * $i), ($rect.Bottom - $share * $rect.Height))
        }
        $color = if ($item.ValueRole -in @('Warn', 'Danger')) { $colors[$item.ValueRole] } else { $colors.Accent }
        $pen = New-Object Drawing.Pen($color, ([Math]::Max(1.0, 1.5 * $state.Scale)))
        $g.DrawLines($pen, $points)
        $pen.Dispose()
    }
})
$state.HistorySize = 30

# ---------- Widget layout: only checked rows are shown, the window shrinks to fit ----------
function Update-Layout {
    $form.SuspendLayout()
    $width = Px 380
    $pad = Px 14
    $rowHeight = Px 24
    $headerHeight = Px 36
    $header.SetBounds(0, 0, $width, $headerHeight)
    $titleLabel.SetBounds($pad, 0, (Px 200), $headerHeight)
    $closeButton.SetBounds($width - (Px 36), 0, (Px 36), $headerHeight)
    $gearButton.SetBounds($width - (Px 72), 0, (Px 36), $headerHeight)

    $captionWidth = Px 136
    $sparkX = Px 156
    $sparkWidth = Px 52
    $plainValueX = Px 154
    $sparkValueX = Px 214
    $y = $headerHeight + (Px 4)
    $shownCount = 0

    foreach ($group in Get-OrderedGroups) {
        $anyShown = @($group.Items | Where-Object { Test-Shown $_.Key }).Count -gt 0
        $group.Label.Visible = $anyShown
        if ($anyShown) { $group.Label.SetBounds($pad, $y, $width - 2 * $pad, (Px 24)); $y += Px 24 }
        foreach ($item in Get-OrderedItems $group) {
            $on = Test-Shown $item.Key
            $item.SparkRect = $null
            # Rows with a mini graph keep room for it; the rest give the value more width.
            $rowCaptionWidth = if ($item.Rows -gt 1) { Px 200 } else { $captionWidth }
            $rowValueX = if ($item.Rows -gt 1) { $pad + $rowCaptionWidth }
                elseif ($item.Spark -and $settings.Sparklines) { $sparkValueX }
                else { $plainValueX }
            foreach ($pair in $item.Pairs) {
                $pair.Caption.Visible = $on
                $pair.Value.Visible = $on
                if (-not $on) { continue }
                $pair.Caption.SetBounds($pad, $y, $rowCaptionWidth, $rowHeight)
                $pair.Value.SetBounds($rowValueX, $y, $width - $pad - $rowValueX, $rowHeight)
                if ($item.Spark -and $settings.Sparklines -and $null -eq $item.SparkRect) {
                    $item.SparkRect = New-Object Drawing.RectangleF($sparkX, ($y + (Px 6)), $sparkWidth, ($rowHeight - (Px 12)))
                }
                $y += $rowHeight
            }
            if ($on) { $shownCount++ }
        }
    }

    $footer = $null
    if ($shownCount -eq 0) { $footer = 'Все показатели скрыты. Нажмите на шестерёнку вверху, чтобы выбрать.' }
    elseif ($settings.ClickThrough) { $footer = 'Сквозные щелчки включены: управление — из значка в трее.' }
    elseif ((Test-SensorsWanted) -and $null -eq $state.Sensors) { $footer = 'Поиск датчиков…' }
    elseif ((Test-SensorsWanted) -and -not $state.Sensors) { $footer = 'Нет данных Libre Hardware Monitor: температуры, видеокарта и вентиляторы недоступны.' }
    $footerLabel.Visible = [bool]$footer
    if ($footer) {
        $footerLabel.Text = $footer
        $footerHeight = $footerLabel.GetPreferredSize((New-Object Drawing.Size(($width - 2 * $pad), 0))).Height
        $footerLabel.SetBounds($pad, ($y + (Px 8)), ($width - 2 * $pad), $footerHeight)
        $y += (Px 8) + $footerHeight
    }
    $y += Px 12

    if ($form.ClientSize.Width -ne $width -or $form.ClientSize.Height -ne $y) {
        # Windows in the lower half of the screen keep their bottom edge, so they shrink towards it.
        $area = [Windows.Forms.Screen]::FromControl($form).WorkingArea
        $keepBottom = $form.Visible -and -not $Snapshot -and ($form.Top + $form.Height / 2) -gt ($area.Top + $area.Height / 2)
        $bottom = $form.Bottom
        $right = $form.Right
        $keepRight = $form.Visible -and -not $Snapshot -and ($form.Left + $form.Width / 2) -gt ($area.Left + $area.Width / 2)
        $form.ClientSize = New-Object Drawing.Size($width, $y)
        if ($keepBottom) { $form.Top = $bottom - $form.Height }
        if ($keepRight) { $form.Left = $right - $form.Width }
        if ($form.Visible -and -not $Snapshot) {
            $form.Top = [Math]::Max($area.Top, [Math]::Min($form.Top, $area.Bottom - $form.Height))
            $form.Left = [Math]::Max($area.Left, [Math]::Min($form.Left, $area.Right - $form.Width))
        }
    }
    $form.ResumeLayout()
    $form.Invalidate()
}

function Set-Scale([int]$percent) {
    $settings.Scale = $percent
    $state.Scale = $dpiScale * $percent / 100
    $old = $widgetFonts
    $script:widgetFonts = New-Fonts ($percent / 100)
    foreach ($entry in $themed) { if ($entry.Widget -and $entry.Font) { $entry.Control.Font = $widgetFonts[$entry.Font] } }
    foreach ($font in $old.Values) { $font.Dispose() }
    Update-Layout
}

# ---------- Window behaviour: opacity, click-through, snapping, monitors ----------
function Set-WindowStyle {
    $opacity = $settings.Opacity / 100
    # Click-through needs a layered window; WinForms keeps it layered while opacity is below 100 %.
    if ($settings.ClickThrough -and $opacity -gt 0.99) { $opacity = 0.99 }
    if ($form.Opacity -ne $opacity) { $form.Opacity = $opacity }
    if ($form.IsHandleCreated) {
        $style = [WidgetNative]::GetWindowLong($form.Handle, -20)
        $style = if ($settings.ClickThrough) { $style -bor 0x20 -bor 0x80000 } else { $style -band (-bnot 0x20) }
        [void][WidgetNative]::SetWindowLong($form.Handle, -20, $style)
    }
}

function Set-ClickThrough([bool]$on) {
    $settings.ClickThrough = $on
    Set-WindowStyle
    $trayClickThrough.Checked = $on
    if ($clickThroughBox.Checked -ne $on) { $state.Syncing = $true; $clickThroughBox.Checked = $on; $state.Syncing = $false }
    Update-Layout
    Save-Settings
}

# Snapping happens during the drag itself (WidgetSnapper); here only the gap and the on/off switch are passed on.
function Get-EdgeGap { if ($settings.Snap) { Pd $settings.SnapGap } else { Px 20 } }

function Update-Snapper {
    if (-not $state.Snapper) { return }
    $state.Snapper.Enabled = $settings.Snap
    $state.Snapper.Gap = Pd $settings.SnapGap
    $state.Snapper.Threshold = Pd 28
}

function Complete-Drag { Save-Settings }

# Moves the widget into the bottom-right corner of a monitor.
function Move-ToScreen([int]$index) {
    $screens = [Windows.Forms.Screen]::AllScreens
    if ($index -lt 0 -or $index -ge $screens.Count) { return }
    $area = $screens[$index].WorkingArea
    $gap = Get-EdgeGap
    $form.Location = New-Object Drawing.Point(($area.Right - $form.Width - $gap), ($area.Bottom - $form.Height - $gap))
    Save-Settings
}

# ---------- Global hotkey ----------
$hotkey = $null
if (-not $Check) {
    $hotkey = New-Object WidgetHotkey
    $hotkey.add_Pressed({ if ($form.Visible) { Hide-ToTray } else { Show-Widget } })
}
function Register-WidgetHotkey {
    if (-not $hotkey) { return 'off' }
    $hotkey.Unregister()
    if (-not $settings.Hotkey) { return 'off' }
    $modifiers = 0
    $key = $null
    foreach ($part in $settings.Hotkey -split '\+') {
        switch ($part) {
            'Alt' { $modifiers = $modifiers -bor 1 }
            'Ctrl' { $modifiers = $modifiers -bor 2 }
            'Shift' { $modifiers = $modifiers -bor 4 }
            default { try { $key = [int][Windows.Forms.Keys]$part } catch {} }
        }
    }
    if ($null -eq $key -or $modifiers -eq 0) { return 'bad' }
    if ($hotkey.Register([uint32]$modifiers, [uint32]$key)) { 'ok' } else { 'busy' }
}

# ---------- Tray ----------
$tray = New-Object Windows.Forms.NotifyIcon
$tray.Text = 'Системный виджет'
$tray.Icon = if ($appIcon) { $appIcon } else { [Drawing.SystemIcons]::Application }
$trayMenu = New-Object Windows.Forms.ContextMenuStrip
$trayShow = $trayMenu.Items.Add('Показать')
$traySettings = $trayMenu.Items.Add('Настройки')
$trayClickThrough = New-Object Windows.Forms.ToolStripMenuItem('Сквозные щелчки')
$trayClickThrough.Checked = $settings.ClickThrough
[void]$trayMenu.Items.Add($trayClickThrough)
[void]$trayMenu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
$trayExit = $trayMenu.Items.Add('Выход')
$trayShow.Font = New-Object Drawing.Font($trayMenu.Font, [Drawing.FontStyle]::Bold)
$tray.ContextMenuStrip = $trayMenu
$trayMenu.Add_Opening({ $trayShow.Text = if ($form.Visible) { 'Скрыть' } else { 'Показать' } })
$trayShow.Add_Click({ if ($form.Visible) { Hide-ToTray } else { Show-Widget } })
$traySettings.Add_Click({ Show-Widget; Show-Settings })
$trayClickThrough.Add_Click({ Set-ClickThrough (-not $settings.ClickThrough) })
$trayExit.Add_Click({ Exit-Widget })
$tray.Add_MouseClick({ if ($_.Button -eq 'Left') { if ($form.Visible) { Hide-ToTray } else { Show-Widget } } })

# The tray icon can show a number instead of the logo.
function Update-TrayIcon {
    if ($Check) { return }
    if ($settings.TrayMetric -eq 'Logo') {
        if ($state.TrayKey) {
            $tray.Icon = if ($appIcon) { $appIcon } else { [Drawing.SystemIcons]::Application }
            if ($state.TrayHandle -ne [IntPtr]::Zero) { [void][WidgetNative]::DestroyIcon($state.TrayHandle) }
            $state.TrayHandle = [IntPtr]::Zero
            $state.TrayKey = $null
        }
        return
    }
    $item = $metrics[$settings.TrayMetric]
    $text = if ($null -eq $item.Last) { '–' } else { [string][int][Math]::Min(99, [Math]::Round($item.Last)) }
    $role = if ($null -eq $item.Last) { 'Muted' } elseif ($item.ValueRole -in @('Warn', 'Danger')) { $item.ValueRole } else { 'Accent' }
    $key = "$text|$role|$($settings.Theme)"
    if ($state.TrayKey -eq $key) { return }

    $size = [Windows.Forms.SystemInformation]::SmallIconSize.Width
    $bitmap = New-Object Drawing.Bitmap($size, $size)
    $g = [Drawing.Graphics]::FromImage($bitmap)
    $g.SmoothingMode = 'AntiAlias'
    $g.TextRenderingHint = 'AntiAliasGridFit'
    $path = New-RoundedPath 0 0 ($size - 1) ($size - 1) ([Math]::Max(2, $size / 5))
    $brush = New-Object Drawing.SolidBrush($themes.Dark[$role])
    if ($role -eq 'Accent') { $brush.Color = $themes.Light.Accent }
    $g.FillPath($brush, $path)
    $font = New-Object Drawing.Font('Segoe UI Semibold', ($size * 0.6), [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)
    $format = New-Object Drawing.StringFormat
    $format.Alignment = 'Center'
    $format.LineAlignment = 'Center'
    $g.DrawString($text, $font, [Drawing.Brushes]::White, (New-Object Drawing.RectangleF(0, 0, $size, ($size + 1))), $format)
    $handle = $bitmap.GetHicon()
    $tray.Icon = [Drawing.Icon]::FromHandle($handle)
    if ($state.TrayHandle -ne [IntPtr]::Zero) { [void][WidgetNative]::DestroyIcon($state.TrayHandle) }
    $state.TrayHandle = $handle
    $state.TrayKey = $key
    $format.Dispose(); $font.Dispose(); $brush.Dispose(); $path.Dispose(); $g.Dispose(); $bitmap.Dispose()
}

function Update-TrayText {
    $parts = @()
    foreach ($pair in @(@('CpuLoad', 'ЦП'), @('Ram', 'ОЗУ'), @('CpuTemp', 'ЦП'), @('GpuTemp', 'ГП'))) {
        $item = $metrics[$pair[0]]
        if ($null -eq $item.Last) { continue }
        $unit = if ($pair[0] -like '*Temp') { ' °C' } else { '%' }
        $parts += '{0} {1:N0}{2}' -f $pair[1], $item.Last, $unit
    }
    $text = 'Системный виджет'
    if ($parts) { $text += "`n" + ($parts -join ' · ') }
    $tray.Text = if ($text.Length -gt 63) { $text.Substring(0, 63) } else { $text }
}

function Show-Widget {
    $form.Show()
    $form.Activate()
    Update-Widget
}

function Hide-ToTray {
    Save-Settings
    $form.Hide()
    if (-not $state.TrayHintShown) {
        $state.TrayHintShown = $true
        $tray.ShowBalloonTip(3000, 'Системный виджет', 'Виджет работает в трее. Щёлкните по значку, чтобы открыть его снова.', 'Info')
    }
}

function Exit-Widget {
    $state.Exiting = $true
    $form.Close()
}

$form.Add_FormClosing({
    # The close button and Alt+F4 hide the widget when the option is on; tray "Exit" and Windows shutdown really close it.
    if ($settings.TrayOnClose -and -not $state.Exiting -and $_.CloseReason -eq 'UserClosing') {
        $_.Cancel = $true
        Hide-ToTray
        return
    }
    Save-Settings
    Save-Traffic
    $tray.Visible = $false
})

# ---------- Values ----------
function Get-Role([string]$key, $level) {
    if ($null -eq $level -or -not $alertDefs.Contains($key)) { return 'Text' }
    $def = $alertDefs[$key]
    $limit = $settings.Thresholds[$key]
    if ($def.Below) {
        if ($level -le $limit) { 'Danger' } elseif ($level -le 2 * $limit) { 'Warn' } else { 'Text' }
    } else {
        if ($level -ge $limit) { 'Danger' } elseif ($level -ge $limit - $def.Warn) { 'Warn' } else { 'Text' }
    }
}

# $level decides the colour (and alerts); $sample feeds the mini graph and the tray number.
function Set-Value([string]$key, $text, $level = $null, $sample = $null, [string]$role = $null) {
    $item = $metrics[$key]
    $pair = $item.Pairs[0]
    if ($null -eq $text) {
        $pair.Value.Text = '—'
        $item.ValueRole = 'Muted'
        $item.Last = $null
    } else {
        $pair.Value.Text = $text
        $item.ValueRole = if ($role) { $role } else { Get-Role $key $level }
        $item.Last = if ($null -ne $sample) { [double]$sample } elseif ($null -ne $level) { [double]$level } else { $null }
        if ($item.Spark -and $null -ne $item.Last) {
            $item.History.Add($item.Last)
            while ($item.History.Count -gt $state.HistorySize) { $item.History.RemoveAt(0) }
        }
        Test-Alert $key $text
    }
    # The role, not the colour, is remembered, so a theme switch recolours values too.
    $pair.Value.ForeColor = $colors[$item.ValueRole]
}

function Set-Rows([string]$key, $rows, [scriptblock]$format) {
    $item = $metrics[$key]
    for ($i = 0; $i -lt $item.Rows; $i++) {
        $pair = $item.Pairs[$i]
        if ($rows -and $i -lt @($rows).Count) {
            $row = @($rows)[$i]
            $pair.Caption.Text = $row.Name
            $pair.Value.Text = & $format $row.Value
            $pair.Value.ForeColor = $colors.Text
        } else {
            $pair.Caption.Text = if ($i -eq 0) { '—' } else { '' }
            $pair.Value.Text = ''
        }
    }
    $item.ValueRole = 'Text'
}

# Notification once the value stays critical for two samples; then not more often than the set interval.
function Test-Alert([string]$key, $text) {
    if (-not $alertDefs.Contains($key)) { return }
    $item = $metrics[$key]
    if ($item.ValueRole -ne 'Danger') { $state.AlertCount[$key] = 0; return }
    $state.AlertCount[$key] = [int]$state.AlertCount[$key] + 1
    if (-not $settings.Alerts -or $Check -or $state.AlertCount[$key] -lt 2) { return }
    $last = $state.AlertTime[$key]
    if ($last -and ((Get-Date) - $last).TotalMinutes -lt $settings.AlertMinutes) { return }
    $state.AlertTime[$key] = Get-Date
    $def = $alertDefs[$key]
    $limit = '{0} {1}' -f $settings.Thresholds[$key], $def.Unit
    $message = if ($def.Below) { "$($def.Caption) $limit`: сейчас $text" } else { "$($def.Caption): $text (порог $limit)" }
    $tray.ShowBalloonTip(5000, 'Системный виджет', $message, 'Warning')
}

function Format-Rates($first, $second) {
    if ([Math]::Max($first, $second) -ge 1MB) { '{0:N1} / {1:N1} МиБ/с' -f ($first / 1MB), ($second / 1MB) }
    else { '{0:N0} / {1:N0} КиБ/с' -f ($first / 1KB), ($second / 1KB) }
}

function Format-Bytes($bytes) {
    if ($bytes -ge 1GB) { '{0:N2} ГиБ' -f ($bytes / 1GB) }
    elseif ($bytes -ge 1MB) { '{0:N0} МиБ' -f ($bytes / 1MB) }
    else { '{0:N0} КиБ' -f ($bytes / 1KB) }
}

function Format-Duration([TimeSpan]$span) {
    if ($span.TotalDays -ge 1) { '{0} д {1} ч {2} мин' -f [int][Math]::Floor($span.TotalDays), $span.Hours, $span.Minutes }
    elseif ($span.TotalHours -ge 1) { '{0} ч {1} мин' -f $span.Hours, $span.Minutes }
    else { '{0} мин' -f $span.Minutes }
}

$runspace = [RunspaceFactory]::CreateRunspace()
$runspace.Open()
$worker = [PowerShell]::Create()
$worker.Runspace = $runspace
[void]$worker.AddScript($workerScript.ToString())
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 2000
$diskCounters = New-Object WidgetDisk

function Start-Worker {
    if ($state.Pending) { return }
    $want = @{
        Sensors   = Test-SensorsWanted
        Processes = (Test-Shown 'TopCpu') -or (Test-Shown 'TopRam')
        PingHost  = if ((Test-Shown 'Ping') -or $settings.TrayMetric -eq 'Ping') { $settings.PingHost } else { $null }
        Wifi      = (Test-Shown 'Wifi') -and $state.HasWifiAdapter
        Health    = Test-Shown 'DiskHealth'
    }
    if (-not ($want.Sensors -or $want.Processes -or $want.PingHost -or $want.Wifi -or $want.Health)) { return }
    $runspace.SessionStateProxy.SetVariable('want', $want)
    $state.Want = $want
    $state.Pending = $worker.BeginInvoke()
}

function Read-WorkerResult {
    if (-not $state.Pending -or -not $state.Pending.IsCompleted) { return }
    $result = $null
    try { $result = @($worker.EndInvoke($state.Pending))[0] } catch {}
    $state.Pending = $null
    if (-not $result) { return }

    if ($result.SensorsAsked) {
        Set-Value 'CpuTemp' $(if ($null -ne $result.CpuTemp) { '{0:N0} °C' -f $result.CpuTemp }) $result.CpuTemp
        Set-Value 'GpuLoad' $(if ($null -ne $result.GpuLoad) { '{0:N0}%' -f $result.GpuLoad }) $result.GpuLoad
        Set-Value 'GpuTemp' $(if ($null -ne $result.GpuTemp) { '{0:N0} °C' -f $result.GpuTemp }) $result.GpuTemp
        Set-Value 'Vram' $(if ($null -ne $result.Vram) { '{0:N2} ГиБ' -f $result.Vram }) $null $result.Vram
        Set-Value 'SsdTemp' $(if ($null -ne $result.SsdTemp) { '{0:N0} °C' -f $result.SsdTemp }) $result.SsdTemp
        Set-Value 'Fan' $(if ($null -ne $result.Fan) { '{0:N0} об/мин' -f $result.Fan }) $null $result.Fan
        $had = $state.Sensors
        $state.Sensors = [bool]$result.HasSensors
        if ($had -ne $state.Sensors) { Update-Layout }
    }
    if ($result.ContainsKey('TopCpu')) { Set-Rows 'TopCpu' $result.TopCpu { param($v) '{0:N1}%' -f $v } }
    if ($result.ContainsKey('TopRam')) { Set-Rows 'TopRam' $result.TopRam { param($v) Format-Bytes $v } }
    if ($result.PingAsked) {
        if ($result.Ping -lt 0) { Set-Value 'Ping' 'нет ответа' $null $null 'Danger' }
        else { Set-Value 'Ping' ('{0:N0} мс' -f $result.Ping) $result.Ping }
    }
    if ($result.WifiAsked) {
        $wifi = $result.Wifi
        if ($wifi -and $wifi.Ssid) {
            $text = if ($null -ne $wifi.Signal) { '{0} · {1}%' -f $wifi.Ssid, $wifi.Signal } else { $wifi.Ssid }
            $role = if ($null -ne $wifi.Signal -and $wifi.Signal -lt 30) { 'Warn' } else { 'Text' }
            Set-Value 'Wifi' $text $null $null $role
        } else { Set-Value 'Wifi' 'не подключено' $null $null 'Muted' }
    }
    if ($result.Health) {
        $health = $result.Health
        switch ($health.Status) {
            'Healthy' {
                $text = if ($health.Count -gt 1) { "исправны ($($health.Count))" } else { 'исправен' }
                if ($null -ne $health.Wear) { $text += ' · износ {0:N0}%' -f $health.Wear }
                Set-Value 'DiskHealth' $text $null $null 'Text'
            }
            'Warning' { Set-Value 'DiskHealth' 'есть предупреждения' $null $null 'Warn' }
            'Unhealthy' { Set-Value 'DiskHealth' 'неисправен' $null $null 'Danger' }
            default { Set-Value 'DiskHealth' 'нет данных' $null $null 'Muted' }
        }
    }
}

function Update-Network {
    $now = [Diagnostics.Stopwatch]::GetTimestamp()
    $samples = @{}
    $received = 0
    $sent = 0
    $hasRate = $false
    $hasWifi = $false
    foreach ($adapter in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($adapter.NetworkInterfaceType -eq 'Wireless80211') { $hasWifi = $true }
        if ($adapter.OperationalStatus -ne 'Up' -or $adapter.NetworkInterfaceType -in @('Loopback', 'Tunnel')) { continue }
        try { $sample = $adapter.GetIPStatistics() } catch { continue }
        $samples[$adapter.Id] = $sample
        $previous = $state.Network[$adapter.Id]
        if ($previous) {
            $received += [Math]::Max(0, $sample.BytesReceived - $previous.BytesReceived)
            $sent += [Math]::Max(0, $sample.BytesSent - $previous.BytesSent)
            $hasRate = $true
        }
    }
    $state.HasWifiAdapter = $hasWifi
    if (-not $hasWifi) { Set-Value 'Wifi' 'нет адаптера' $null $null 'Muted' }
    $text = $null
    $rate = $null
    if ($hasRate -and $now -gt $state.NetworkTime) {
        $seconds = ($now - $state.NetworkTime) / [Diagnostics.Stopwatch]::Frequency
        $text = Format-Rates ($received / $seconds) ($sent / $seconds)
        $rate = ($received + $sent) / $seconds
        Add-Traffic $received $sent
    }
    Set-Value 'Net' $text $null $rate
    Add-Traffic 0 0
    Set-Value 'TrafficDay' ('{0} / {1}' -f (Format-Bytes $traffic.DayIn), (Format-Bytes $traffic.DayOut))
    Set-Value 'TrafficMonth' ('{0} / {1}' -f (Format-Bytes $traffic.MonthIn), (Format-Bytes $traffic.MonthOut))
    $state.Network = $samples
    $state.NetworkTime = $now
}

function Update-Widget {
    Set-Value 'Clock' ((Get-Date).ToString('HH:mm · ddd, d MMM'))
    Set-Value 'Uptime' (Format-Duration ([TimeSpan]::FromMilliseconds([double][WidgetNative]::GetTickCount64())))

    $total = $computer.TotalPhysicalMemory
    $used = $total - $computer.AvailablePhysicalMemory
    $ramPercent = 100 * $used / $total
    Set-Value 'Ram' ('{0:N1} / {1:N1} ГиБ · {2:N0}%' -f ($used / 1GB), ($total / 1GB), $ramPercent) $ramPercent
    try {
        $freePercent = 100 * $disk.AvailableFreeSpace / $disk.TotalSize
        Set-Value 'DiskFree' ('{0:N1} ГиБ · {1:N0}%' -f ($disk.AvailableFreeSpace / 1GB), $freePercent) $freePercent
    } catch { Set-Value 'DiskFree' $null }
    $cpu = [WidgetCpu]::Read()
    if (-not [double]::IsNaN($cpu)) { Set-Value 'CpuLoad' ('{0:N0}%' -f $cpu) $cpu }

    $diskRates = $diskCounters.Read()
    if ($diskRates) { Set-Value 'DiskIo' (Format-Rates $diskRates[0] $diskRates[1]) $null ($diskRates[0] + $diskRates[1]) }
    else { Set-Value 'DiskIo' $null }
    Update-Network

    $power = [Windows.Forms.SystemInformation]::PowerStatus
    $battery = $null
    if ($power.BatteryChargeStatus -ne 'Unknown' -and
        -not $power.BatteryChargeStatus.HasFlag([Windows.Forms.BatteryChargeStatus]::NoSystemBattery)) {
        $mode = switch ($power.PowerLineStatus) {
            'Online' {
                if ($power.BatteryChargeStatus.HasFlag([Windows.Forms.BatteryChargeStatus]::Charging)) { 'заряжается' }
                else { 'от сети' }
            }
            'Offline' { 'от батареи' }
        }
        $battery = ('{0:P0} {1}' -f $power.BatteryLifePercent, $mode).TrimEnd()
    }
    Set-Value 'Battery' $battery

    Read-WorkerResult
    Start-Worker
    Update-TrayIcon
    Update-TrayText
    $form.Invalidate()
}

# ---------- Settings window ----------
$settingsForm = New-Object Windows.Forms.Form
$settingsForm.Text = 'Настройки — Системный виджет'
$settingsForm.FormBorderStyle = 'None'
$settingsForm.StartPosition = 'CenterScreen'
$settingsForm.AutoScaleMode = 'None'
$settingsForm.KeyPreview = $true
$settingsForm.Font = $settingsFonts.Row
$settingsForm.ClientSize = New-Object Drawing.Size((Pd 640), (Pd 580))
if ($appIcon) { $settingsForm.Icon = $appIcon }
Set-DoubleBuffered $settingsForm
[void](Register-Themed $settingsForm 'Text' 'Back')
$settingsForm.Add_HandleCreated({ Set-WindowBorder $settingsForm })
$settingsForm.Add_Paint({
    $pen = New-Object Drawing.Pen($colors.Line)
    $_.Graphics.DrawRectangle($pen, 0, 0, $settingsForm.ClientSize.Width - 1, $settingsForm.ClientSize.Height - 1)
    $pen.Dispose()
})
$settingsForm.Add_KeyDown({ if ($_.KeyCode -eq 'Escape' -and -not ($settingsForm.ActiveControl -is [Windows.Forms.TextBox])) { $settingsForm.Close() } })
$settingsForm.Add_FormClosing({
    if ($_.CloseReason -eq 'UserClosing') { $_.Cancel = $true; $settingsForm.Hide(); Save-Settings }
})

$sfWidth = $settingsForm.ClientSize.Width
$sfHeight = $settingsForm.ClientSize.Height
$sfHeader = New-Object Windows.Forms.Panel
$sfHeader.SetBounds(0, 0, $sfWidth, (Pd 40))
$settingsForm.Controls.Add($sfHeader)
[void](Register-Themed $sfHeader $null 'Header')
$sfTitle = New-Text $sfHeader 'Настройки' 'Title' 'Text'
$sfTitle.SetBounds((Pd 16), 0, (Pd 300), (Pd 40))
$sfClose = New-HeaderButton $sfHeader ([string][char]0xE8BB) $true 'Закрыть' 'Icon'
$sfClose.SetBounds($sfWidth - (Pd 40), 0, (Pd 40), (Pd 40))
$sfClose.Add_Click({ $settingsForm.Close() })
$sfDrag = { if ($_.Button -eq 'Left') { [WidgetNative]::DragWindow($settingsForm.Handle) } }
$sfHeader.Add_MouseDown($sfDrag)
$sfTitle.Add_MouseDown($sfDrag)

$nav = New-Object Windows.Forms.Panel
$nav.SetBounds(0, (Pd 40), (Pd 170), $sfHeight - (Pd 40))
$settingsForm.Controls.Add($nav)
[void](Register-Themed $nav $null 'Header')

$pageX = Pd 190
$pageWidth = $sfWidth - $pageX - (Pd 20)
$pageTop = Pd 56
$pageHeight = $sfHeight - $pageTop - (Pd 64)
$pages = [ordered]@{}
$navItems = @{}
$pageTitles = [ordered]@{ Metrics = 'Показатели'; Look = 'Оформление'; Behavior = 'Поведение'; Alerts = 'Уведомления' }
$navY = Pd 12
foreach ($id in $pageTitles.Keys) {
    $page = New-Object Windows.Forms.Panel
    $page.SetBounds($pageX, $pageTop, $pageWidth, $pageHeight)
    $page.Visible = $false
    $settingsForm.Controls.Add($page)
    [void](Register-Themed $page 'Text' 'Back')
    $pages[$id] = $page

    $navItem = New-Text $nav ('   ' + $pageTitles[$id]) 'Row' 'Text'
    $navItem.SetBounds((Pd 8), $navY, (Pd 154), (Pd 36))
    $navItem.Cursor = [Windows.Forms.Cursors]::Hand
    $navItem.Tag = $id
    $navItem.Add_Click({ Select-SettingsPage $this.Tag })
    $navItem.Add_MouseEnter({ if ($this.Tag -ne $state.Page) { $this.BackColor = $colors.Hover } })
    $navItem.Add_MouseLeave({ if ($this.Tag -ne $state.Page) { $this.BackColor = [Drawing.Color]::Transparent } })
    $navItems[$id] = $navItem
    $navY += Pd 40
}

function Select-SettingsPage([string]$id) {
    if (-not $pages.Contains($id)) { $id = 'Metrics' }
    $state.Page = $id
    foreach ($key in $pages.Keys) {
        $pages[$key].Visible = $key -eq $id
        $navItems[$key].BackColor = if ($key -eq $id) { $colors.Hover } else { [Drawing.Color]::Transparent }
        $navItems[$key].ForeColor = if ($key -eq $id) { $colors.Accent } else { $colors.Text }
        $navItems[$key].Font = if ($key -eq $id) { $settingsFonts.Group } else { $settingsFonts.Row }
    }
}

$doneButton = New-Object Windows.Forms.Button
$doneButton.Text = 'Готово'
$doneButton.FlatStyle = 'Flat'
$doneButton.Cursor = [Windows.Forms.Cursors]::Hand
$doneButton.SetBounds($sfWidth - (Pd 130), $sfHeight - (Pd 50), (Pd 110), (Pd 32))
$doneButton.Add_Click({ $settingsForm.Close() })
$settingsForm.Controls.Add($doneButton)
[void](Register-Themed $doneButton 'Accent' 'Back')

# Page building helpers.
function Add-PageTitle($page, $text, $hint) {
    $title = New-Text $page $text 'Page' 'Text'
    $title.SetBounds(0, 0, $pageWidth, (Pd 30))
    if ($hint) {
        $label = New-Text $page $hint 'Small' 'Muted' 'TopLeft'
        $label.SetBounds(0, (Pd 32), $pageWidth, (Pd 34))
        $label.AutoEllipsis = $false
    }
}
function Add-Caption($page, $text, $x, $y, $width, $role = 'Text', $font = 'Row') {
    $label = New-Text $page $text $font $role
    $label.SetBounds($x, $y, $width, (Pd 28))
    $label
}
function Add-Check($page, $text, $y, [scriptblock]$onChange) {
    $box = New-Object Windows.Forms.CheckBox
    $box.Text = $text
    $box.FlatStyle = 'Flat'
    $box.Cursor = [Windows.Forms.Cursors]::Hand
    $box.SetBounds((Pd 2), $y, $pageWidth - (Pd 4), (Pd 28))
    $box.Add_CheckedChanged($onChange)
    $page.Controls.Add($box)
    Register-Themed $box 'Text' 'Back'
}
function Add-Combo($page, $x, $y, $width, $items, [scriptblock]$onChange) {
    $combo = New-Object Windows.Forms.ComboBox
    $combo.DropDownStyle = 'DropDownList'
    $combo.FlatStyle = 'Flat'
    $combo.SetBounds($x, $y, $width, (Pd 28))
    foreach ($text in $items) { [void]$combo.Items.Add($text) }
    $combo.Add_SelectedIndexChanged($onChange)
    $page.Controls.Add($combo)
    Register-Themed $combo 'Text' 'Field'
}
function Add-Number($page, $x, $y, $width, $min, $max, [scriptblock]$onChange) {
    $number = New-Object Windows.Forms.NumericUpDown
    $number.Minimum = $min
    $number.Maximum = $max
    $number.BorderStyle = 'FixedSingle'
    $number.SetBounds($x, $y, $width, (Pd 28))
    $number.Add_ValueChanged($onChange)
    $page.Controls.Add($number)
    Register-Themed $number 'Text' 'Field'
}
function Add-TextBox($page, $x, $y, $width) {
    $box = New-Object Windows.Forms.TextBox
    $box.BorderStyle = 'FixedSingle'
    $box.SetBounds($x, $y, $width, (Pd 28))
    $page.Controls.Add($box)
    Register-Themed $box 'Text' 'Field'
}

# Page: metrics — checkboxes and order arrows, rebuilt after every move.
Add-PageTitle $pages.Metrics 'Показатели' 'Отметьте, что показывать в виджете. Стрелки меняют порядок групп и строк внутри группы.'
$metricList = New-Object Windows.Forms.Panel
$metricList.SetBounds(0, (Pd 70), $pageWidth, $pageHeight - (Pd 70))
$metricList.AutoScroll = $true
$pages.Metrics.Controls.Add($metricList)
[void](Register-Themed $metricList 'Text' 'Back')

function New-ArrowButton($parent, $glyph, $x, $y, $tag) {
    $button = New-Text $parent $glyph 'Icon' 'Muted' 'MiddleCenter' -list $listThemed
    $button.Font = New-Object Drawing.Font('Segoe MDL2 Assets', 8)
    $button.SetBounds($x, $y, (Pd 28), (Pd 26))
    $button.Cursor = [Windows.Forms.Cursors]::Hand
    $button.Tag = $tag
    $button.Add_MouseEnter({ $this.BackColor = $colors.Hover; $this.ForeColor = $colors.Text })
    $button.Add_MouseLeave({ $this.BackColor = [Drawing.Color]::Transparent; $this.ForeColor = $colors.Muted })
    $button.Add_Click({ Move-Entry $this.Tag })
}

function Update-MetricList {
    $scroll = $metricList.VerticalScroll.Value
    $metricList.SuspendLayout()
    foreach ($control in @($metricList.Controls)) { $control.Dispose() }
    $metricList.Controls.Clear()
    $listThemed.Clear()
    $listWidth = $pageWidth - (Pd 24)
    $y = 0
    foreach ($group in Get-OrderedGroups) {
        $title = New-Text $metricList $group.Title 'Group' 'Group' 'BottomLeft' -list $listThemed
        $title.SetBounds(0, $y, $listWidth - (Pd 60), (Pd 26))
        New-ArrowButton $metricList ([string][char]0xE70E) ($listWidth - (Pd 58)) $y "g|$($group.Id)|-1"
        New-ArrowButton $metricList ([string][char]0xE70D) ($listWidth - (Pd 28)) $y "g|$($group.Id)|1"
        $y += Pd 30
        foreach ($item in Get-OrderedItems $group) {
            $box = New-Object Windows.Forms.CheckBox
            $box.Text = $item.Caption + $(if ($item.Sensor) { '  ·  LHM' } else { '' })
            $box.Tag = $item.Key
            $box.Checked = Test-Shown $item.Key
            $box.FlatStyle = 'Flat'
            $box.Cursor = [Windows.Forms.Cursors]::Hand
            $box.SetBounds((Pd 4), $y, $listWidth - (Pd 66), (Pd 26))
            $box.Add_CheckedChanged({
                if ($this.Checked) { [void]$settings.Hidden.Remove($this.Tag) } else { [void]$settings.Hidden.Add($this.Tag) }
                Update-Layout
                Start-Worker
            })
            $metricList.Controls.Add($box)
            [void](Register-Themed $box 'Text' 'Back' -list $listThemed)
            if ($group.Items.Count -gt 1) {
                New-ArrowButton $metricList ([string][char]0xE70E) ($listWidth - (Pd 58)) $y "m|$($item.Key)|-1"
                New-ArrowButton $metricList ([string][char]0xE70D) ($listWidth - (Pd 28)) $y "m|$($item.Key)|1"
            }
            $y += Pd 28
        }
        $y += Pd 8
    }
    $metricList.ResumeLayout()
    $metricList.AutoScrollPosition = New-Object Drawing.Point(0, $scroll)
}

function Move-Entry([string]$tag) {
    $kind, $id, $direction = $tag -split '\|'
    $direction = [int]$direction
    if ($kind -eq 'g') {
        $order = @(Get-OrderedGroups | ForEach-Object { $_.Id })
        $list = $settings.GroupOrder
    } else {
        $order = @(Get-OrderedItems $metrics[$id].Group | ForEach-Object { $_.Key })
        $list = $settings.MetricOrder
    }
    $i = [array]::IndexOf($order, $id)
    $j = $i + $direction
    if ($j -lt 0 -or $j -ge $order.Count) { return }
    $a = $list.IndexOf($id)
    $b = $list.IndexOf($order[$j])
    $list[$a] = $order[$j]
    $list[$b] = $id
    Update-MetricList
    Update-Layout
}

# Page: look.
$look = $pages.Look
Add-PageTitle $look 'Оформление'
[void](Add-Caption $look 'Тема' 0 (Pd 50) (Pd 150))
$darkRadio = New-Object Windows.Forms.RadioButton
$lightRadio = New-Object Windows.Forms.RadioButton
foreach ($pair in @(@($darkRadio, 'Тёмная', 'Dark', 160), @($lightRadio, 'Светлая', 'Light', 270))) {
    $radio = $pair[0]
    $radio.Text = $pair[1]
    $radio.Tag = $pair[2]
    $radio.FlatStyle = 'Flat'
    $radio.Cursor = [Windows.Forms.Cursors]::Hand
    $radio.SetBounds((Pd $pair[3]), (Pd 50), (Pd 105), (Pd 28))
    $radio.Add_CheckedChanged({ if ($this.Checked -and -not $state.Syncing) { Set-Theme $this.Tag; Update-TrayIcon } })
    $look.Controls.Add($radio)
    [void](Register-Themed $radio 'Text' 'Back')
}
[void](Add-Caption $look 'Масштаб виджета' 0 (Pd 92) (Pd 150))
$scaleCombo = Add-Combo $look (Pd 160) (Pd 92) (Pd 110) ($scaleChoices | ForEach-Object { "$_ %" }) {
    if ($state.Syncing -or $this.SelectedIndex -lt 0) { return }
    Set-Scale $scaleChoices[$this.SelectedIndex]
}
[void](Add-Caption $look 'Прозрачность' 0 (Pd 134) (Pd 150))
$opacityBar = New-Object Windows.Forms.TrackBar
$opacityBar.Minimum = 30
$opacityBar.Maximum = 100
$opacityBar.SmallChange = 5
$opacityBar.LargeChange = 10
$opacityBar.TickFrequency = 10
$opacityBar.SetBounds((Pd 154), (Pd 130), (Pd 220), (Pd 40))
$look.Controls.Add($opacityBar)
[void](Register-Themed $opacityBar 'Text' 'Back')
$opacityValue = Add-Caption $look '' (Pd 380) (Pd 134) (Pd 60) 'Muted'
$opacityBar.Add_ValueChanged({
    $opacityValue.Text = "$($this.Value) %"
    if ($state.Syncing) { return }
    $settings.Opacity = $this.Value
    Set-WindowStyle
})
$sparkBox = Add-Check $look 'Мини-графики за последнюю минуту' (Pd 182) {
    if ($state.Syncing) { return }
    $settings.Sparklines = $this.Checked
    Update-Layout
}

# Page: behaviour.
$behavior = $pages.Behavior
Add-PageTitle $behavior 'Поведение'
$topMostBox = Add-Check $behavior 'Поверх всех окон' (Pd 46) {
    if ($state.Syncing) { return }
    $settings.TopMost = $this.Checked
    $form.TopMost = $this.Checked
}
$trayBox = Add-Check $behavior 'Сворачивать в трей при закрытии' (Pd 76) {
    if (-not $state.Syncing) { $settings.TrayOnClose = $this.Checked }
}
$snapBox = Add-Check $behavior 'Прилипать к краям экрана при перетаскивании' (Pd 106) {
    if ($state.Syncing) { return }
    $settings.Snap = $this.Checked
    $gapCombo.Enabled = $this.Checked
    Update-Snapper
}
[void](Add-Caption $behavior 'Отступ от края' (Pd 22) (Pd 136) (Pd 150))
$gapCombo = Add-Combo $behavior (Pd 176) (Pd 136) (Pd 170) @($gapChoices.Values) {
    if ($state.Syncing -or $this.SelectedIndex -lt 0) { return }
    $settings.SnapGap = [int]@($gapChoices.Keys)[$this.SelectedIndex]
    Update-Snapper
}
$clickThroughBox = Add-Check $behavior 'Сквозные щелчки: мышь проходит сквозь виджет' (Pd 176) {
    if (-not $state.Syncing) { Set-ClickThrough $this.Checked }
}
$clickHint = Add-Caption $behavior 'Выключаются из меню значка в трее или горячей клавишей.' (Pd 22) (Pd 202) ($pageWidth - (Pd 22)) 'Muted' 'Small'

[void](Add-Caption $behavior 'Монитор' 0 (Pd 244) (Pd 170))
$screenCombo = Add-Combo $behavior (Pd 176) (Pd 244) (Pd 240) @() {
    if (-not $state.Syncing -and $this.SelectedIndex -ge 0) { Move-ToScreen $this.SelectedIndex }
}
[void](Add-Caption $behavior 'Горячая клавиша' 0 (Pd 284) (Pd 170))
$hotkeyBox = Add-TextBox $behavior (Pd 176) (Pd 284) (Pd 170)
$hotkeyBox.ReadOnly = $true
$hotkeyBox.Cursor = [Windows.Forms.Cursors]::Hand
$hotkeyStatus = Add-Caption $behavior '' (Pd 354) (Pd 284) ($pageWidth - (Pd 354)) 'Muted' 'Small'
$hotkeyHint = Add-Caption $behavior 'Показать или скрыть виджет. Щёлкните в поле и нажмите сочетание; Backspace — убрать.' 0 (Pd 312) $pageWidth 'Muted' 'Small'
$hotkeyHint.AutoEllipsis = $false
$hotkeyHint.Height = Pd 34
$hotkeyBox.Add_KeyDown({
    $_.SuppressKeyPress = $true
    $_.Handled = $true
    $code = $_.KeyCode
    if ($_.Modifiers -eq 'None' -and $code -in @('Back', 'Delete', 'Escape')) { $settings.Hotkey = '' }
    elseif ($code -in @('ControlKey', 'ShiftKey', 'Menu', 'LWin', 'RWin', 'None')) { return }
    elseif ($_.Modifiers -eq 'None') { return }
    else {
        $parts = @()
        if ($_.Control) { $parts += 'Ctrl' }
        if ($_.Alt) { $parts += 'Alt' }
        if ($_.Shift) { $parts += 'Shift' }
        $settings.Hotkey = ($parts + [string]$code) -join '+'
    }
    Sync-Hotkey
})
function Sync-Hotkey {
    $hotkeyBox.Text = if ($settings.Hotkey) { $settings.Hotkey } else { 'не задана' }
    $status = Register-WidgetHotkey
    $hotkeyStatus.Text = switch ($status) { 'ok' { 'работает' } 'busy' { 'занята другой программой' } 'bad' { 'нужна клавиша с Ctrl, Alt или Shift' } default { '' } }
    $hotkeyStatus.ForeColor = if ($status -in @('busy', 'bad')) { $colors.Danger } else { $colors.Muted }
}

[void](Add-Caption $behavior 'В значке трея' 0 (Pd 354) (Pd 170))
$trayCombo = Add-Combo $behavior (Pd 176) (Pd 354) (Pd 200) @($trayChoices.Values) {
    if ($state.Syncing -or $this.SelectedIndex -lt 0) { return }
    $settings.TrayMetric = @($trayChoices.Keys)[$this.SelectedIndex]
    Update-TrayIcon
    Start-Worker
}
[void](Add-Caption $behavior 'Адрес для пинга' 0 (Pd 394) (Pd 170))
$pingBox = Add-TextBox $behavior (Pd 176) (Pd 394) (Pd 200)
$pingBox.Add_TextChanged({
    if ($state.Syncing) { return }
    $value = $this.Text.Trim()
    if ($value) {
        $settings.PingHost = $value
        $metrics.Ping.Pairs[0].Caption.Text = 'Пинг ' + $value
    }
})

# Page: alerts.
$alertsPage = $pages.Alerts
Add-PageTitle $alertsPage 'Уведомления' 'Выше порога значение краснеет, немного ниже — желтеет. Уведомление приходит из значка в трее, если значение держится выше порога.'
$alertsBox = Add-Check $alertsPage 'Предупреждать уведомлением' (Pd 72) {
    if (-not $state.Syncing) { $settings.Alerts = $this.Checked }
}
[void](Add-Caption $alertsPage 'Повторять не чаще, мин' 0 (Pd 106) (Pd 230))
$alertMinutes = Add-Number $alertsPage (Pd 240) (Pd 106) (Pd 80) 1 120 {
    if (-not $state.Syncing) { $settings.AlertMinutes = [int]$this.Value }
}
$thresholdBoxes = @{}
$alertY = Pd 152
[void](Add-Caption $alertsPage 'Пороги' 0 ($alertY - (Pd 4)) (Pd 200) 'Group' 'Group')
$alertY += Pd 28
foreach ($key in $alertDefs.Keys) {
    $def = $alertDefs[$key]
    [void](Add-Caption $alertsPage $def.Caption 0 $alertY (Pd 230))
    $number = Add-Number $alertsPage (Pd 240) $alertY (Pd 80) $def.Min $def.Max {
        if ($state.Syncing) { return }
        $settings.Thresholds[$this.Tag] = [int]$this.Value
    }
    $number.Tag = $key
    [void](Add-Caption $alertsPage $def.Unit (Pd 328) $alertY (Pd 60) 'Muted')
    $thresholdBoxes[$key] = $number
    $alertY += Pd 32
}

# Puts current settings into the controls without firing their handlers.
function Sync-SettingsControls {
    $state.Syncing = $true
    try {
        $darkRadio.Checked = $settings.Theme -eq 'Dark'
        $lightRadio.Checked = $settings.Theme -eq 'Light'
        $scaleCombo.SelectedIndex = [array]::IndexOf($scaleChoices, $settings.Scale)
        $opacityBar.Value = $settings.Opacity
        $opacityValue.Text = "$($settings.Opacity) %"
        $sparkBox.Checked = $settings.Sparklines
        $topMostBox.Checked = $settings.TopMost
        $trayBox.Checked = $settings.TrayOnClose
        $snapBox.Checked = $settings.Snap
        $gapCombo.SelectedIndex = [array]::IndexOf(@($gapChoices.Keys), $settings.SnapGap)
        $gapCombo.Enabled = $settings.Snap
        $clickThroughBox.Checked = $settings.ClickThrough
        $screenCombo.Items.Clear()
        $screens = [Windows.Forms.Screen]::AllScreens
        for ($i = 0; $i -lt $screens.Count; $i++) {
            $b = $screens[$i].Bounds
            $text = '{0}: {1}×{2}' -f ($i + 1), $b.Width, $b.Height
            if ($screens[$i].Primary) { $text += ' (основной)' }
            [void]$screenCombo.Items.Add($text)
        }
        $screenCombo.SelectedIndex = [array]::IndexOf($screens, [Windows.Forms.Screen]::FromControl($form))
        $trayCombo.SelectedIndex = [array]::IndexOf(@($trayChoices.Keys), $settings.TrayMetric)
        $pingBox.Text = $settings.PingHost
        $alertsBox.Checked = $settings.Alerts
        $alertMinutes.Value = $settings.AlertMinutes
        foreach ($key in $thresholdBoxes.Keys) { $thresholdBoxes[$key].Value = $settings.Thresholds[$key] }
    } finally { $state.Syncing = $false }
    Sync-Hotkey
    Update-MetricList
}

function Show-Settings([string]$page = 'Metrics') {
    Sync-SettingsControls
    Select-SettingsPage $page
    $settingsForm.TopMost = $true
    $settingsForm.Show()
    $settingsForm.Activate()
}

# ---------- Theme ----------
function Set-Theme([string]$name) {
    if (-not $themes.ContainsKey($name)) { $name = 'Dark' }
    $settings.Theme = $name
    foreach ($key in $themes[$name].Keys) { $colors[$key] = $themes[$name][$key] }
    foreach ($entry in $themed) { Set-ControlTheme $entry }
    foreach ($entry in $listThemed) { Set-ControlTheme $entry }
    foreach ($item in $metrics.Values) {
        foreach ($pair in $item.Pairs) { $pair.Value.ForeColor = $colors[$item.ValueRole] }
    }
    foreach ($button in $gearButton, $closeButton, $sfClose) { $button.ForeColor = $colors.Muted }
    if ($state.Page) { Select-SettingsPage $state.Page }
    Set-WindowBorder $form
    Set-WindowBorder $settingsForm
    $form.Invalidate($true)
    $settingsForm.Invalidate($true)
}

# ---------- Start ----------
Set-Theme $settings.Theme
Update-Layout
$area = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$startGap = Get-EdgeGap
$form.Location = New-Object Drawing.Point(($area.Right - $form.Width - $startGap), ($area.Bottom - $form.Height - $startGap))
if ($null -ne $settings.X) {
    $saved = New-Object Drawing.Rectangle($settings.X, $settings.Y, $form.Width, $form.Height)
    foreach ($screen in [Windows.Forms.Screen]::AllScreens) {
        if ($screen.WorkingArea.IntersectsWith($saved)) { $form.Location = $saved.Location; break }
    }
}
Set-WindowStyle
[void](Register-WidgetHotkey)
$tray.Visible = -not $Check

function Save-Snapshot($window, $path) {
    $bitmap = New-Object Drawing.Bitmap($window.Width, $window.Height)
    $window.DrawToBitmap($bitmap, (New-Object Drawing.Rectangle(0, 0, $window.Width, $window.Height)))
    $bitmap.Save($path, [Drawing.Imaging.ImageFormat]::Png)
    $bitmap.Dispose()
}

try {
    Update-Widget
    if ($Check) {
        # Two worker rounds: process CPU % needs a previous sample.
        for ($round = 0; $round -lt 3; $round++) {
            if ($state.Pending) { [void]$state.Pending.AsyncWaitHandle.WaitOne(10000) }
            Start-Sleep -Milliseconds 1500
            Update-Widget
        }
        foreach ($key in 'CpuLoad', 'Ram', 'DiskFree', 'Clock', 'Uptime') {
            if ($metrics[$key].Pairs[0].Value.Text -eq '—') { throw "Показатель $key не обновился." }
        }
        if ($Snapshot) {
            [void](New-Item -ItemType Directory -Force -Path $Snapshot)
            $form.Location = New-Object Drawing.Point(-10000, -10000)
            $form.Show()
            $settingsForm.StartPosition = 'Manual'
            $settingsForm.Location = New-Object Drawing.Point(-10000, -12000)
            foreach ($theme in 'Dark', 'Light') {
                Set-Theme $theme
                Update-Layout
                [Windows.Forms.Application]::DoEvents()
                Save-Snapshot $form (Join-Path $Snapshot "view-$theme.png")
            }
            Set-Theme 'Dark'
            Sync-SettingsControls
            $settingsForm.Show()
            foreach ($page in $pages.Keys) {
                Select-SettingsPage $page
                [Windows.Forms.Application]::DoEvents()
                Save-Snapshot $settingsForm (Join-Path $Snapshot "settings-$page.png")
            }
            Set-Theme 'Light'
            Select-SettingsPage 'Behavior'
            [Windows.Forms.Application]::DoEvents()
            Save-Snapshot $settingsForm (Join-Path $Snapshot 'settings-Behavior-Light.png')
            $settingsForm.Hide()
            $form.Hide()
        }
        foreach ($item in $metrics.Values | Sort-Object { $_.Key }) {
            Write-Output ('{0}: {1}' -f $item.Key, (($item.Pairs | ForEach-Object { ($_.Caption.Text + ' ' + $_.Value.Text).Trim() }) -join ' | '))
        }
    } else {
        $timer.Add_Tick({
            $state.Ticks++
            if ($state.Ticks % 30 -eq 0) { Save-Traffic }
            # Hidden in the tray, the widget only keeps the tray number and alerts alive.
            if ($form.Visible -or $settings.TrayMetric -ne 'Logo' -or $settings.Alerts) { Update-Widget }
        })
        $timer.Start()
        # Application.Run, not ShowDialog: hiding a modal dialog would end it.
        [Windows.Forms.Application]::Run($form)
    }
} finally {
    $tray.Visible = $false
    $tray.Dispose()
    if ($state.TrayHandle -ne [IntPtr]::Zero) { [void][WidgetNative]::DestroyIcon($state.TrayHandle) }
    if ($hotkey) { $hotkey.Dispose() }
    $diskCounters.Dispose()
    $timer.Dispose()
    $worker.Dispose()
    $runspace.Dispose()
    $settingsForm.Dispose()
    $form.Dispose()
}
