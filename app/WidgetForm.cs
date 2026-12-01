using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.IO;
using System.Linq;
using System.Net.NetworkInformation;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace SystemWidget
{
    /// <summary>The widget window: metric rows, mini graphs, tray icon, alerts and the update loop.</summary>
    internal sealed class WidgetForm : Form
    {
        public readonly AppSettings Settings;
        public readonly float DpiScale;
        public readonly bool CheckMode;
        public Icon AppIcon { get; }

        private readonly TrafficStore traffic;
        private readonly Sampler sampler = new Sampler();
        private readonly DiskCounters diskCounters = new DiskCounters();
        private readonly DriveInfo systemDrive = new DriveInfo(Catalog.SystemDrive);
        private readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer { Interval = 2000 };
        private readonly ThemeBinder binder = new ThemeBinder();
        private readonly ToolTip toolTip = new ToolTip();
        private Task<SampleResult> pending;
        private float scale;
        private FontSet fonts;

        private readonly Panel header;
        private readonly Label titleLabel, gearButton, closeButton, footerLabel;
        private readonly NotifyIcon tray;
        private readonly ToolStripMenuItem trayShow, trayClickThrough;
        private IntPtr trayHandle = IntPtr.Zero;
        private string trayKey;
        private GlobalHotkey hotkey;
        private EdgeSnapper snapper;
        private readonly SettingsForm settingsForm;

        private bool? sensorsOk;
        private bool hasWifiAdapter, exiting, trayHintShown;
        private int ticks;
        private readonly Dictionary<string, int> alertCount = new Dictionary<string, int>();
        private readonly Dictionary<string, DateTime> alertTime = new Dictionary<string, DateTime>();
        private Dictionary<string, long[]> network = new Dictionary<string, long[]>();
        private long networkTime;

        public WidgetForm(bool checkMode)
        {
            CheckMode = checkMode;
            Settings = AppSettings.Load();
            traffic = TrafficStore.Load();
            Palette.Use(Settings.Theme);
            using (var g = Graphics.FromHwnd(IntPtr.Zero)) DpiScale = g.DpiX / 96f;
            scale = DpiScale * Settings.Scale / 100f;
            fonts = new FontSet(Settings.Scale / 100f);

            Text = "Системный виджет";
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            TopMost = Settings.TopMost;
            StartPosition = FormStartPosition.Manual;
            AutoScaleMode = AutoScaleMode.None;
            DoubleBuffered = true;
            using (var stream = typeof(WidgetForm).Assembly.GetManifestResourceStream("SystemWidget.logo.ico"))
                AppIcon = stream != null ? new Icon(stream) : SystemIcons.Application;
            Icon = AppIcon;
            binder.Add(this, "Text", "Back");

            // Header: title, settings and close buttons; drag the window by it.
            header = binder.Add(new Panel(), null, "Header");
            Controls.Add(header);
            titleLabel = binder.Add(Ui.Text(header, "Система", fonts["Title"]), "Text", null, "Title");
            gearButton = binder.Add(Ui.HeaderButton(header, '', false, fonts["Icon"], toolTip, "Настройки"), null, null, "Icon");
            closeButton = binder.Add(Ui.HeaderButton(header, '', true, fonts["Icon"], toolTip, "Закрыть"), null, null, "Icon");
            closeButton.Click += (s, e) => Close();
            gearButton.Click += (s, e) => settingsForm.ShowPage("Metrics");
            header.MouseDown += StartDrag;
            titleLabel.MouseDown += StartDrag;

            foreach (var group in Catalog.Groups)
            {
                group.Label = binder.Add(Ui.Text(this, group.Title, fonts["Group"], ContentAlignment.BottomLeft), "Group", null, "Group");
                foreach (var item in group.Items)
                {
                    item.Captions = new Label[item.Rows];
                    item.Values = new Label[item.Rows];
                    for (int row = 0; row < item.Rows; row++)
                    {
                        item.Captions[row] = binder.Add(Ui.Text(this, item.Rows == 1 ? item.Caption : "—", fonts["Row"]), "Muted", null, "Row");
                        item.Values[row] = binder.Add(Ui.Text(this, "—", fonts["Row"], ContentAlignment.MiddleRight), null, null, "Row");
                    }
                }
            }
            SetPingCaption(Settings.PingHost);
            footerLabel = binder.Add(Ui.Text(this, "", fonts["Small"], ContentAlignment.TopLeft), "Muted", null, "Small");
            footerLabel.AutoEllipsis = false;

            // Tray: always present — alerts come from it, and a hidden widget is brought back through it.
            tray = new NotifyIcon { Text = "Системный виджет", Icon = AppIcon };
            var menu = new ContextMenuStrip();
            trayShow = new ToolStripMenuItem("Показать") { Font = new Font(menu.Font, FontStyle.Bold) };
            var traySettings = new ToolStripMenuItem("Настройки");
            trayClickThrough = new ToolStripMenuItem("Сквозные щелчки") { Checked = Settings.ClickThrough };
            var trayExit = new ToolStripMenuItem("Выход");
            menu.Items.AddRange(new ToolStripItem[] { trayShow, traySettings, trayClickThrough, new ToolStripSeparator(), trayExit });
            menu.Opening += (s, e) => trayShow.Text = Visible ? "Скрыть" : "Показать";
            trayShow.Click += (s, e) => ToggleVisible();
            traySettings.Click += (s, e) => { ShowWidget(); settingsForm.ShowPage("Metrics"); };
            trayClickThrough.Click += (s, e) => SetClickThrough(!Settings.ClickThrough);
            trayExit.Click += (s, e) => ExitWidget();
            tray.ContextMenuStrip = menu;
            tray.MouseClick += (s, e) => { if (e.Button == MouseButtons.Left) ToggleVisible(); };

            settingsForm = new SettingsForm(this);
            ApplyTheme(Settings.Theme);
            UpdateWidgetLayout();
            PlaceAtStart();
            ApplyWindowStyle();

            if (!CheckMode)
            {
                hotkey = new GlobalHotkey();
                hotkey.Pressed += (s, e) => ToggleVisible();
                RegisterHotkey();
                tray.Visible = true;
                timer.Tick += OnTick;
            }
        }

        // ---------- Scaling helpers ----------
        public int Px(float value) => (int)Math.Round(value * scale);
        public int Pd(float value) => (int)Math.Round(value * DpiScale);

        // ---------- Window ----------
        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            Native.StyleWindow(Handle, Palette.Get("Line"));
            ApplyWindowStyle();
            snapper = new EdgeSnapper(Handle);
            UpdateSnapper();
        }

        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            if (!CheckMode)
            {
                UpdateWidget();
                timer.Start();
            }
        }

        private void PlaceAtStart()
        {
            Rectangle area = Screen.PrimaryScreen.WorkingArea;
            int gap = EdgeGap();
            Location = new Point(area.Right - Width - gap, area.Bottom - Height - gap);
            if (Settings.X.HasValue && Settings.Y.HasValue)
            {
                var saved = new Rectangle(Settings.X.Value, Settings.Y.Value, Width, Height);
                if (Screen.AllScreens.Any(s => s.WorkingArea.IntersectsWith(saved))) Location = saved.Location;
            }
        }

        private void StartDrag(object sender, MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left) return;
            Native.DragWindow(Handle);
            SaveSettings();
        }

        public int EdgeGap() => Settings.Snap ? Pd(Settings.SnapGap) : Px(20);

        public void UpdateSnapper()
        {
            if (snapper == null) return;
            snapper.Enabled = Settings.Snap;
            snapper.Gap = Pd(Settings.SnapGap);
            snapper.Threshold = Pd(28);
        }

        /// <summary>Opacity and click-through. Click-through needs a layered window, which WinForms keeps below 100 % opacity.</summary>
        public void ApplyWindowStyle()
        {
            double opacity = Settings.Opacity / 100.0;
            if (Settings.ClickThrough && opacity > 0.99) opacity = 0.99;
            if (Math.Abs(Opacity - opacity) > 0.001) Opacity = opacity;
            if (!IsHandleCreated) return;
            int style = Native.GetWindowLong(Handle, Native.ExStyle);
            style = Settings.ClickThrough ? style | Native.ExTransparent | Native.ExLayered : style & ~Native.ExTransparent;
            Native.SetWindowLong(Handle, Native.ExStyle, style);
        }

        public void SetClickThrough(bool on)
        {
            Settings.ClickThrough = on;
            ApplyWindowStyle();
            trayClickThrough.Checked = on;
            settingsForm.SyncClickThrough(on);
            UpdateWidgetLayout();
            SaveSettings();
        }

        public void MoveToScreen(int index)
        {
            var screens = Screen.AllScreens;
            if (index < 0 || index >= screens.Length) return;
            Rectangle area = screens[index].WorkingArea;
            int gap = EdgeGap();
            Location = new Point(area.Right - Width - gap, area.Bottom - Height - gap);
            SaveSettings();
        }

        public void SetTopMost(bool on)
        {
            Settings.TopMost = on;
            TopMost = on;
        }

        public void SetScale(int percent)
        {
            Settings.Scale = percent;
            scale = DpiScale * percent / 100f;
            var old = fonts;
            fonts = new FontSet(percent / 100f);
            binder.SetFonts(fonts);
            old.Dispose();
            UpdateWidgetLayout();
        }

        public void SetPingCaption(string host) => Catalog.Items["Ping"].Captions[0].Text = "Пинг " + host;

        public void ApplyTheme(string name)
        {
            Palette.Use(name);
            Settings.Theme = Palette.Name;
            binder.ApplyAll();
            foreach (var item in Catalog.Items.Values)
                foreach (var value in item.Values) value.ForeColor = Palette.Get(item.Role);
            gearButton.ForeColor = Palette.Get("Muted");
            closeButton.ForeColor = Palette.Get("Muted");
            settingsForm.ApplyTheme();
            if (IsHandleCreated) Native.StyleWindow(Handle, Palette.Get("Line"));
            trayKey = null;
            UpdateTrayIcon();
            Invalidate(true);
        }

        // ---------- Layout: only checked rows are shown, the window shrinks to fit ----------
        public void UpdateWidgetLayout()
        {
            SuspendLayout();
            int width = Px(380), pad = Px(14), rowHeight = Px(24), headerHeight = Px(36);
            header.SetBounds(0, 0, width, headerHeight);
            titleLabel.SetBounds(pad, 0, Px(200), headerHeight);
            closeButton.SetBounds(width - Px(36), 0, Px(36), headerHeight);
            gearButton.SetBounds(width - Px(72), 0, Px(36), headerHeight);

            int captionWidth = Px(146), sparkX = Px(162), sparkWidth = Px(46), plainValueX = Px(162), sparkValueX = Px(214);
            int y = headerHeight + Px(4);
            int shownCount = 0;

            foreach (var group in Settings.OrderedGroups())
            {
                bool anyShown = group.Items.Any(i => Settings.IsShown(i.Key));
                group.Label.Visible = anyShown;
                if (anyShown) { group.Label.SetBounds(pad, y, width - 2 * pad, Px(24)); y += Px(24); }
                foreach (var item in Settings.OrderedItems(group))
                {
                    bool on = Settings.IsShown(item.Key);
                    item.SparkRect = null;
                    // Rows with a mini graph keep room for it; the rest give the value more width.
                    int rowCaptionWidth = item.Rows > 1 ? Px(200) : captionWidth;
                    int rowValueX = item.Rows > 1 ? pad + rowCaptionWidth
                        : item.Spark != SparkKind.None && Settings.Sparklines ? sparkValueX : plainValueX;
                    for (int row = 0; row < item.Rows; row++)
                    {
                        item.Captions[row].Visible = on;
                        item.Values[row].Visible = on;
                        if (!on) continue;
                        item.Captions[row].SetBounds(pad, y, rowCaptionWidth, rowHeight);
                        item.Values[row].SetBounds(rowValueX, y, width - pad - rowValueX, rowHeight);
                        if (row == 0 && item.Spark != SparkKind.None && Settings.Sparklines)
                            item.SparkRect = new RectangleF(sparkX, y + Px(6), sparkWidth, rowHeight - Px(12));
                        y += rowHeight;
                    }
                    if (on) shownCount++;
                }
            }

            string footer = null;
            if (shownCount == 0) footer = "Все показатели скрыты. Нажмите на шестерёнку вверху, чтобы выбрать.";
            else if (Settings.ClickThrough) footer = "Сквозные щелчки включены: управление — из значка в трее.";
            else if (SensorsWanted() && sensorsOk == null) footer = "Поиск датчиков…";
            else if (SensorsWanted() && sensorsOk == false) footer = "Нет данных Libre Hardware Monitor: температуры, видеокарта и вентиляторы недоступны.";
            footerLabel.Visible = footer != null;
            if (footer != null)
            {
                footerLabel.Text = footer;
                int footerHeight = footerLabel.GetPreferredSize(new Size(width - 2 * pad, 0)).Height;
                footerLabel.SetBounds(pad, y + Px(8), width - 2 * pad, footerHeight);
                y += Px(8) + footerHeight;
            }
            y += Px(12);

            if (ClientSize.Width != width || ClientSize.Height != y)
            {
                // A widget in the lower (right) half of the screen keeps its bottom (right) edge, so it shrinks towards it.
                Rectangle area = Screen.FromControl(this).WorkingArea;
                bool live = Visible && !CheckMode;
                bool keepBottom = live && Top + Height / 2 > area.Top + area.Height / 2;
                bool keepRight = live && Left + Width / 2 > area.Left + area.Width / 2;
                int bottom = Bottom, right = Right;
                ClientSize = new Size(width, y);
                if (keepBottom) Top = bottom - Height;
                if (keepRight) Left = right - Width;
                if (live)
                {
                    Top = Math.Max(area.Top, Math.Min(Top, area.Bottom - Height));
                    Left = Math.Max(area.Left, Math.Min(Left, area.Right - Width));
                }
            }
            ResumeLayout();
            Invalidate();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            Ui.PaintBorder(this, e);
            if (!Settings.Sparklines) return;
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            foreach (var item in Catalog.Items.Values)
            {
                if (item.SparkRect == null || item.History.Count < 2 || !Settings.IsShown(item.Key)) continue;
                RectangleF rect = item.SparkRect.Value;
                var values = item.History;
                double low = 0, high;
                switch (item.Spark)
                {
                    case SparkKind.Percent: high = 100; break;
                    case SparkKind.Temp: low = 20; high = Math.Max(100.0, values.Max()); break;
                    default: high = Math.Max(1e-9, values.Max() * 1.15); break;
                }
                var points = new PointF[values.Count];
                float step = rect.Width / Math.Max(1, Catalog.HistorySize - 1);
                float start = rect.Right - step * (values.Count - 1);
                for (int i = 0; i < values.Count; i++)
                {
                    double share = (Math.Min(high, Math.Max(low, values[i])) - low) / (high - low);
                    points[i] = new PointF(start + step * i, (float)(rect.Bottom - share * rect.Height));
                }
                Color color = item.Role == "Warn" || item.Role == "Danger" ? Palette.Get(item.Role) : Palette.Get("Accent");
                using (var pen = new Pen(color, Math.Max(1f, 1.5f * scale)))
                    g.DrawLines(pen, points);
            }
        }

        // ---------- Tray ----------
        private void ToggleVisible()
        {
            if (Visible) HideToTray(); else ShowWidget();
        }

        public void ShowWidget()
        {
            Show();
            Activate();
            UpdateWidget();
        }

        private void HideToTray()
        {
            SaveSettings();
            Hide();
            if (!trayHintShown)
            {
                trayHintShown = true;
                tray.ShowBalloonTip(3000, "Системный виджет", "Виджет работает в трее. Щёлкните по значку, чтобы открыть его снова.", ToolTipIcon.Info);
            }
        }

        private void ExitWidget()
        {
            exiting = true;
            Close();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            // The close button and Alt+F4 hide the widget when the option is on; tray "Exit" and Windows shutdown really close it.
            if (Settings.TrayOnClose && !exiting && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                HideToTray();
                return;
            }
            SaveSettings();
            if (!CheckMode) traffic.Save();
            tray.Visible = false;
            base.OnFormClosing(e);
        }

        /// <summary>The tray icon can show a number instead of the logo.</summary>
        public void UpdateTrayIcon()
        {
            if (CheckMode || tray == null) return;
            if (Settings.TrayMetric == "Logo")
            {
                if (trayKey != null)
                {
                    tray.Icon = AppIcon;
                    ReleaseTrayHandle();
                    trayKey = null;
                }
                return;
            }
            var item = Catalog.Items[Settings.TrayMetric];
            string text = item.Last == null ? "–" : ((int)Math.Min(99, Math.Round(item.Last.Value))).ToString();
            string role = item.Last == null ? "Muted" : item.Role == "Warn" || item.Role == "Danger" ? item.Role : "Accent";
            string key = text + "|" + role;
            if (trayKey == key) return;

            int size = SystemInformation.SmallIconSize.Width;
            using (var bitmap = new Bitmap(size, size))
            {
                using (var g = Graphics.FromImage(bitmap))
                using (var path = Ui.RoundedRect(0, 0, size - 1, size - 1, Math.Max(2, size / 5f)))
                using (var brush = new SolidBrush(role == "Accent" ? Palette.Themes["Light"]["Accent"] : Palette.Themes["Dark"][role]))
                using (var font = new Font("Segoe UI Semibold", size * 0.6f, FontStyle.Bold, GraphicsUnit.Pixel))
                using (var format = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
                {
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                    g.FillPath(brush, path);
                    g.DrawString(text, font, Brushes.White, new RectangleF(0, 0, size, size + 1), format);
                }
                IntPtr handle = bitmap.GetHicon();
                tray.Icon = Icon.FromHandle(handle);
                ReleaseTrayHandle();
                trayHandle = handle;
            }
            trayKey = key;
        }

        private void ReleaseTrayHandle()
        {
            if (trayHandle != IntPtr.Zero) Native.DestroyIcon(trayHandle);
            trayHandle = IntPtr.Zero;
        }

        private void UpdateTrayText()
        {
            var parts = new List<string>();
            foreach (var pair in new[] { ("CpuLoad", "ЦП"), ("Ram", "ОЗУ"), ("CpuTemp", "ЦП"), ("GpuTemp", "ГП") })
            {
                var item = Catalog.Items[pair.Item1];
                if (item.Last == null) continue;
                string unit = pair.Item1.EndsWith("Temp") ? " °C" : "%";
                parts.Add(string.Format("{0} {1:N0}{2}", pair.Item2, item.Last, unit));
            }
            string text = "Системный виджет";
            if (parts.Count > 0) text += "\n" + string.Join(" · ", parts);
            tray.Text = text.Length > 63 ? text.Substring(0, 63) : text;
        }

        // ---------- Hotkey ----------
        /// <summary>Registers the hotkey from the settings: "ok", "busy" (taken by another program), "bad" or "off".</summary>
        public string RegisterHotkey()
        {
            if (hotkey == null) return "off";
            hotkey.Unregister();
            if (string.IsNullOrEmpty(Settings.Hotkey)) return "off";
            uint modifiers = 0;
            uint? key = null;
            foreach (string part in Settings.Hotkey.Split('+'))
            {
                switch (part)
                {
                    case "Alt": modifiers |= 1; break;
                    case "Ctrl": modifiers |= 2; break;
                    case "Shift": modifiers |= 4; break;
                    default:
                        if (Enum.TryParse(part, out Keys parsed)) key = (uint)parsed;
                        break;
                }
            }
            if (key == null || modifiers == 0) return "bad";
            return hotkey.Register(modifiers, key.Value) ? "ok" : "busy";
        }

        // ---------- Values ----------
        private string GetRole(string key, double? level)
        {
            if (level == null || !Catalog.AlertByKey.TryGetValue(key, out AlertDef def)) return "Text";
            int limit = Settings.Thresholds[key];
            if (def.Below) return level <= limit ? "Danger" : level <= 2 * limit ? "Warn" : "Text";
            return level >= limit ? "Danger" : level >= limit - def.Warn ? "Warn" : "Text";
        }

        /// <summary><paramref name="level"/> decides the colour (and alerts); <paramref name="sample"/> feeds the mini graph and the tray number.</summary>
        private void SetValue(string key, string text, double? level = null, double? sample = null, string role = null)
        {
            var item = Catalog.Items[key];
            if (text == null)
            {
                item.Values[0].Text = "—";
                item.Role = "Muted";
                item.Last = null;
            }
            else
            {
                item.Values[0].Text = text;
                item.Role = role ?? GetRole(key, level);
                item.Last = sample ?? level;
                if (item.Spark != SparkKind.None && item.Last != null)
                {
                    item.History.Add(item.Last.Value);
                    while (item.History.Count > Catalog.HistorySize) item.History.RemoveAt(0);
                }
                TestAlert(key, text);
            }
            // The role, not the colour, is remembered, so a theme switch recolours values too.
            item.Values[0].ForeColor = Palette.Get(item.Role);
        }

        private void SetRows(string key, List<NamedValue> rows, Func<double, string> format)
        {
            var item = Catalog.Items[key];
            for (int i = 0; i < item.Rows; i++)
            {
                if (rows != null && i < rows.Count)
                {
                    item.Captions[i].Text = rows[i].Name;
                    item.Values[i].Text = format(rows[i].Value);
                }
                else
                {
                    item.Captions[i].Text = i == 0 ? "—" : "";
                    item.Values[i].Text = "";
                }
                item.Values[i].ForeColor = Palette.Get("Text");
            }
            item.Role = "Text";
        }

        /// <summary>Notification once the value stays critical for two samples; then not more often than the set interval.</summary>
        private void TestAlert(string key, string text)
        {
            if (!Catalog.AlertByKey.TryGetValue(key, out AlertDef def)) return;
            if (Catalog.Items[key].Role != "Danger") { alertCount[key] = 0; return; }
            alertCount[key] = (alertCount.TryGetValue(key, out int count) ? count : 0) + 1;
            if (!Settings.Alerts || CheckMode || alertCount[key] < 2) return;
            if (alertTime.TryGetValue(key, out DateTime last) && (DateTime.Now - last).TotalMinutes < Settings.AlertMinutes) return;
            alertTime[key] = DateTime.Now;
            string limit = Settings.Thresholds[key] + " " + def.Unit;
            string message = def.Below ? def.Caption + " " + limit + ": сейчас " + text : def.Caption + ": " + text + " (порог " + limit + ")";
            tray.ShowBalloonTip(5000, "Системный виджет", message, ToolTipIcon.Warning);
        }

        public bool SensorsWanted() =>
            Catalog.Items.Values.Any(i => i.Sensor && Settings.IsShown(i.Key)) ||
            Settings.TrayMetric == "CpuTemp" || Settings.TrayMetric == "GpuLoad" || Settings.TrayMetric == "GpuTemp";

        public void StartSampler()
        {
            if (pending != null) return;
            var want = new SampleRequest
            {
                Sensors = SensorsWanted(),
                Processes = Settings.IsShown("TopCpu") || Settings.IsShown("TopRam"),
                PingHost = Settings.IsShown("Ping") ? Settings.PingHost : null,
                Wifi = Settings.IsShown("Wifi") && hasWifiAdapter,
                Health = Settings.IsShown("DiskHealth"),
            };
            if (!want.Any) return;
            pending = Task.Run(() => sampler.Collect(want));
        }

        private void ReadSamplerResult()
        {
            if (pending == null || !pending.IsCompleted) return;
            SampleResult r = pending.Status == TaskStatus.RanToCompletion ? pending.Result : null;
            pending = null;
            if (r == null) return;

            if (r.SensorsAsked)
            {
                SetValue("CpuTemp", r.CpuTemp == null ? null : string.Format("{0:N0} °C", r.CpuTemp), r.CpuTemp);
                SetValue("GpuLoad", r.GpuLoad == null ? null : string.Format("{0:N0}%", r.GpuLoad), r.GpuLoad);
                SetValue("GpuTemp", r.GpuTemp == null ? null : string.Format("{0:N0} °C", r.GpuTemp), r.GpuTemp);
                SetValue("Vram", r.Vram == null ? null : string.Format("{0:N2} ГиБ", r.Vram), null, r.Vram);
                SetValue("SsdTemp", r.SsdTemp == null ? null : string.Format("{0:N0} °C", r.SsdTemp), r.SsdTemp);
                SetValue("Fan", r.Fan == null ? null : string.Format("{0:N0} об/мин", r.Fan), null, r.Fan);
                bool? had = sensorsOk;
                sensorsOk = r.HasSensors;
                if (had != sensorsOk) UpdateWidgetLayout();
            }
            if (r.TopCpu != null) SetRows("TopCpu", r.TopCpu, v => string.Format("{0:N1}%", v));
            if (r.TopRam != null) SetRows("TopRam", r.TopRam, v => Format.Bytes(v));
            if (r.PingAsked)
            {
                if (r.Ping == null || r.Ping < 0) SetValue("Ping", "нет ответа", role: "Danger");
                else SetValue("Ping", string.Format("{0:N0} мс", r.Ping), r.Ping);
            }
            if (r.WifiAsked)
            {
                if (r.Ssid != null)
                {
                    string text = r.Signal != null ? r.Ssid + " · " + r.Signal + "%" : r.Ssid;
                    SetValue("Wifi", text, role: r.Signal != null && r.Signal < 30 ? "Warn" : "Text");
                }
                else SetValue("Wifi", "не подключено", role: "Muted");
            }
            if (r.Health != null)
            {
                var h = r.Health;
                switch (h.Status)
                {
                    case "Healthy":
                        string text = h.Count > 1 ? "исправны (" + h.Count + ")" : "исправен";
                        if (h.Wear != null) text += string.Format(" · износ {0:N0}%", h.Wear);
                        SetValue("DiskHealth", text, role: "Text");
                        break;
                    case "Warning": SetValue("DiskHealth", "есть предупреждения", role: "Warn"); break;
                    case "Unhealthy": SetValue("DiskHealth", "неисправен", role: "Danger"); break;
                    default: SetValue("DiskHealth", "нет данных", role: "Muted"); break;
                }
            }
        }

        private void UpdateNetwork()
        {
            long now = System.Diagnostics.Stopwatch.GetTimestamp();
            var samples = new Dictionary<string, long[]>();
            long received = 0, sent = 0;
            bool hasRate = false, hasWifi = false;
            foreach (var adapter in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (adapter.NetworkInterfaceType == NetworkInterfaceType.Wireless80211) hasWifi = true;
                if (adapter.OperationalStatus != OperationalStatus.Up ||
                    adapter.NetworkInterfaceType == NetworkInterfaceType.Loopback ||
                    adapter.NetworkInterfaceType == NetworkInterfaceType.Tunnel) continue;
                IPInterfaceStatistics stats;
                try { stats = adapter.GetIPStatistics(); } catch { continue; }
                var sample = new[] { stats.BytesReceived, stats.BytesSent };
                samples[adapter.Id] = sample;
                if (network.TryGetValue(adapter.Id, out long[] previous))
                {
                    received += Math.Max(0, sample[0] - previous[0]);
                    sent += Math.Max(0, sample[1] - previous[1]);
                    hasRate = true;
                }
            }
            hasWifiAdapter = hasWifi;
            if (!hasWifi) SetValue("Wifi", "нет адаптера", role: "Muted");

            if (hasRate && now > networkTime)
            {
                double seconds = (now - networkTime) / (double)System.Diagnostics.Stopwatch.Frequency;
                SetValue("Net", Format.Rates(received / seconds, sent / seconds), null, (received + sent) / seconds);
                traffic.Add(received, sent);
            }
            else SetValue("Net", null);
            traffic.Add(0, 0);
            SetValue("TrafficDay", Format.Bytes(traffic.DayIn) + " / " + Format.Bytes(traffic.DayOut));
            SetValue("TrafficMonth", Format.Bytes(traffic.MonthIn) + " / " + Format.Bytes(traffic.MonthOut));
            network = samples;
            networkTime = now;
        }

        public void UpdateWidget()
        {
            SetValue("Clock", DateTime.Now.ToString("HH:mm · ddd, d MMM"));
            SetValue("Uptime", Format.Duration(TimeSpan.FromMilliseconds(Native.GetTickCount64())));

            if (Native.TryGetMemory(out ulong total, out ulong available) && total > 0)
            {
                double used = total - available;
                double percent = 100 * used / total;
                SetValue("Ram", string.Format("{0:N1} / {1:N1} ГиБ · {2:N0}%", used / (1 << 30), total / (double)(1 << 30), percent), percent);
            }
            try
            {
                double freePercent = 100.0 * systemDrive.AvailableFreeSpace / systemDrive.TotalSize;
                SetValue("DiskFree", string.Format("{0:N1} ГиБ · {1:N0}%", systemDrive.AvailableFreeSpace / (double)(1 << 30), freePercent), freePercent);
            }
            catch { SetValue("DiskFree", null); }
            double cpu = Native.ReadCpu();
            if (!double.IsNaN(cpu)) SetValue("CpuLoad", string.Format("{0:N0}%", cpu), cpu);

            double[] diskRates = diskCounters.Read();
            if (diskRates != null) SetValue("DiskIo", Format.Rates(diskRates[0], diskRates[1]), null, diskRates[0] + diskRates[1]);
            else SetValue("DiskIo", null);
            UpdateNetwork();

            var power = SystemInformation.PowerStatus;
            string battery = null;
            if (power.BatteryChargeStatus != BatteryChargeStatus.Unknown && !power.BatteryChargeStatus.HasFlag(BatteryChargeStatus.NoSystemBattery))
            {
                string mode = power.PowerLineStatus == PowerLineStatus.Online
                    ? power.BatteryChargeStatus.HasFlag(BatteryChargeStatus.Charging) ? "заряжается" : "от сети"
                    : power.PowerLineStatus == PowerLineStatus.Offline ? "от батареи" : "";
                battery = string.Format("{0:P0} {1}", power.BatteryLifePercent, mode).TrimEnd();
            }
            SetValue("Battery", battery);

            ReadSamplerResult();
            StartSampler();
            UpdateTrayIcon();
            if (!CheckMode) UpdateTrayText();
            Invalidate();
        }

        private void OnTick(object sender, EventArgs e)
        {
            ticks++;
            if (ticks % 30 == 0) traffic.Save();
            // Hidden in the tray, the widget only keeps the tray number and alerts alive.
            if (Visible || Settings.TrayMetric != "Logo" || Settings.Alerts) UpdateWidget();
        }

        public void SaveSettings()
        {
            if (!CheckMode) Settings.Save(Left, Top);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                timer.Dispose();
                tray.Visible = false;
                tray.Dispose();
                ReleaseTrayHandle();
                hotkey?.Dispose();
                diskCounters.Dispose();
                settingsForm.Dispose();
                fonts.Dispose();
            }
            base.Dispose(disposing);
        }

        // ---------- Self-check (--check) ----------
        /// <summary>Collects every metric a few times, optionally saves window snapshots, and reports the values.</summary>
        public int RunCheck(string snapshotDir, string reportPath)
        {
            var report = new StringBuilder();
            int code = 0;
            try
            {
                UpdateWidget();
                // Several sampler rounds: process CPU % needs a previous sample.
                for (int round = 0; round < 3; round++)
                {
                    try { pending?.Wait(10000); } catch { }
                    Thread.Sleep(1500);
                    UpdateWidget();
                }
                foreach (string key in new[] { "CpuLoad", "Ram", "DiskFree", "Clock", "Uptime" })
                    if (Catalog.Items[key].Values[0].Text == "—") throw new Exception("Показатель " + key + " не обновился.");

                if (!string.IsNullOrEmpty(snapshotDir))
                {
                    Directory.CreateDirectory(snapshotDir);
                    WidgetLabel.Greyscale = true;
                    Location = new Point(-10000, -10000);
                    Show();
                    foreach (string theme in new[] { "Dark", "Light" })
                    {
                        ApplyTheme(theme);
                        UpdateWidgetLayout();
                        Application.DoEvents();
                        Snapshot(this, Path.Combine(snapshotDir, "view-" + theme + ".png"));
                    }
                    ApplyTheme("Dark");
                    settingsForm.SaveSnapshots(snapshotDir);
                    Hide();
                }
                foreach (var item in Catalog.Items.Values.OrderBy(i => i.Key))
                {
                    var rows = Enumerable.Range(0, item.Rows).Select(i => (item.Captions[i].Text + " " + item.Values[i].Text).Trim());
                    report.AppendLine(item.Key + ": " + string.Join(" | ", rows));
                }
            }
            catch (Exception ex)
            {
                report.AppendLine("ОШИБКА: " + ex);
                code = 1;
            }
            if (!string.IsNullOrEmpty(reportPath)) File.WriteAllText(reportPath, report.ToString(), new UTF8Encoding(true));
            Console.Out.Write(report.ToString());
            return code;
        }

        public static void Snapshot(Control window, string path)
        {
            // 24-bit, no alpha: ClearType text drawn into an alpha bitmap comes out with coloured glyphs.
            using (var bitmap = new Bitmap(window.Width, window.Height, System.Drawing.Imaging.PixelFormat.Format24bppRgb))
            {
                window.DrawToBitmap(bitmap, new Rectangle(0, 0, window.Width, window.Height));
                bitmap.Save(path, System.Drawing.Imaging.ImageFormat.Png);
            }
        }
    }
}
