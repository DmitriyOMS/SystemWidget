using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Web.Script.Serialization;
using Microsoft.Win32;

namespace SystemWidget
{
    /// <summary>
    /// User settings in %LOCALAPPDATA%\SystemWidget\settings.json — the same file and keys
    /// the PowerShell version used, so nothing has to be set up again.
    /// </summary>
    internal sealed class AppSettings
    {
        /// <summary>Data folder; SYSTEMWIDGET_DATA points a test copy to its own folder (screenshots, checks).</summary>
        public static readonly string DataDir =
            Environment.GetEnvironmentVariable("SYSTEMWIDGET_DATA") is string custom && custom.Length > 0
                ? custom
                : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "SystemWidget");
        private static string FilePath => Path.Combine(DataDir, "settings.json");

        public HashSet<string> Hidden = new HashSet<string>();
        public List<string> GroupOrder = new List<string>();
        public List<string> MetricOrder = new List<string>();
        public bool TopMost = true, TrayOnClose, Sparklines = true, ClickThrough, Snap = true, Alerts = true;
        public string Theme = "Dark", Hotkey = "", TrayMetric = "Logo", PingHost = "8.8.8.8";
        public int Scale = 100, Opacity = 100, SnapGap, AlertMinutes = 5;
        public Dictionary<string, int> Thresholds = Catalog.Alerts.ToDictionary(a => a.Key, a => a.Default);
        public int? X, Y;

        public bool IsShown(string key) => !Hidden.Contains(key);

        public IEnumerable<MetricGroup> OrderedGroups() => Catalog.Groups.OrderBy(g => GroupOrder.IndexOf(g.Id));
        public IEnumerable<MetricItem> OrderedItems(MetricGroup group) => group.Items.OrderBy(i => MetricOrder.IndexOf(i.Key));

        public static AppSettings Load()
        {
            var s = new AppSettings();
            try
            {
                if (File.Exists(FilePath))
                {
                    var data = new JavaScriptSerializer().DeserializeObject(File.ReadAllText(FilePath, Encoding.UTF8)) as Dictionary<string, object>;
                    if (data != null) s.Read(data);
                }
            }
            catch { }
            // New groups and metrics go to the end of the saved order.
            foreach (var group in Catalog.Groups)
            {
                if (!s.GroupOrder.Contains(group.Id)) s.GroupOrder.Add(group.Id);
                foreach (var item in group.Items)
                    if (!s.MetricOrder.Contains(item.Key)) s.MetricOrder.Add(item.Key);
            }
            return s;
        }

        private void Read(Dictionary<string, object> d)
        {
            foreach (var key in Strings(d, "Hidden")) if (Catalog.Items.ContainsKey(key)) Hidden.Add(key);
            foreach (var id in Strings(d, "GroupOrder"))
                if (Catalog.Groups.Any(g => g.Id == id) && !GroupOrder.Contains(id)) GroupOrder.Add(id);
            foreach (var key in Strings(d, "MetricOrder"))
                if (Catalog.Items.ContainsKey(key) && !MetricOrder.Contains(key)) MetricOrder.Add(key);

            TopMost = Bool(d, "TopMost", TopMost);
            TrayOnClose = Bool(d, "TrayOnClose", TrayOnClose);
            Sparklines = Bool(d, "Sparklines", Sparklines);
            ClickThrough = Bool(d, "ClickThrough", ClickThrough);
            Snap = Bool(d, "Snap", Snap);
            Alerts = Bool(d, "Alerts", Alerts);

            string theme = Str(d, "Theme");
            if (theme != null && Palette.Themes.ContainsKey(theme)) Theme = theme;
            int? scale = Int(d, "Scale");
            if (scale.HasValue && Catalog.ScaleChoices.Contains(scale.Value)) Scale = scale.Value;
            int? opacity = Int(d, "Opacity");
            if (opacity.HasValue) Opacity = Math.Max(30, Math.Min(100, opacity.Value));
            int? gap = Int(d, "SnapGap");
            if (gap.HasValue && Catalog.GapChoices.Any(c => c.Key == gap.Value)) SnapGap = gap.Value;
            Hotkey = Str(d, "Hotkey") ?? Hotkey;
            string tray = Str(d, "TrayMetric");
            if (tray != null && Catalog.TrayChoices.Any(c => c.Key == tray)) TrayMetric = tray;
            if (!string.IsNullOrWhiteSpace(Str(d, "PingHost"))) PingHost = Str(d, "PingHost");
            int? minutes = Int(d, "AlertMinutes");
            if (minutes.HasValue) AlertMinutes = Math.Max(1, Math.Min(120, minutes.Value));
            if (d.TryGetValue("Thresholds", out object t) && t is Dictionary<string, object> thresholds)
            {
                foreach (var def in Catalog.Alerts)
                {
                    int? value = Int(thresholds, def.Key);
                    if (value.HasValue) Thresholds[def.Key] = Math.Max(def.Min, Math.Min(def.Max, value.Value));
                }
            }
            X = Int(d, "X");
            Y = Int(d, "Y");
            if (!X.HasValue || !Y.HasValue) { X = null; Y = null; }
        }

        public void Save(int left, int top)
        {
            X = left;
            Y = top;
            try
            {
                Directory.CreateDirectory(DataDir);
                var data = new Dictionary<string, object>
                {
                    ["Hidden"] = Hidden.OrderBy(k => k).ToArray(),
                    ["GroupOrder"] = GroupOrder.ToArray(),
                    ["MetricOrder"] = MetricOrder.ToArray(),
                    ["TopMost"] = TopMost,
                    ["Theme"] = Theme,
                    ["TrayOnClose"] = TrayOnClose,
                    ["Scale"] = Scale,
                    ["Opacity"] = Opacity,
                    ["Sparklines"] = Sparklines,
                    ["ClickThrough"] = ClickThrough,
                    ["Snap"] = Snap,
                    ["SnapGap"] = SnapGap,
                    ["Hotkey"] = Hotkey,
                    ["TrayMetric"] = TrayMetric,
                    ["PingHost"] = PingHost,
                    ["Alerts"] = Alerts,
                    ["AlertMinutes"] = AlertMinutes,
                    ["Thresholds"] = Thresholds,
                    ["X"] = left,
                    ["Y"] = top,
                };
                File.WriteAllText(FilePath, new JavaScriptSerializer().Serialize(data), new UTF8Encoding(false));
            }
            catch { }
        }

        private static IEnumerable<string> Strings(Dictionary<string, object> d, string key) =>
            d.TryGetValue(key, out object value) && value is IEnumerable list && !(value is string)
                ? list.OfType<object>().Select(o => o?.ToString()).Where(s => !string.IsNullOrEmpty(s))
                : Enumerable.Empty<string>();

        private static bool Bool(Dictionary<string, object> d, string key, bool fallback) =>
            d.TryGetValue(key, out object value) && value is bool b ? b : fallback;

        private static string Str(Dictionary<string, object> d, string key) =>
            d.TryGetValue(key, out object value) && value != null ? value.ToString() : null;

        private static int? Int(Dictionary<string, object> d, string key)
        {
            if (!d.TryGetValue(key, out object value) || value == null) return null;
            try { return Convert.ToInt32(value); } catch { return null; }
        }
    }

    /// <summary>Traffic received and sent today and this month; counted while the widget runs.</summary>
    internal sealed class TrafficStore
    {
        private static string FilePath => Path.Combine(AppSettings.DataDir, "traffic.json");

        public string Day = "", Month = "";
        public double DayIn, DayOut, MonthIn, MonthOut;

        public static TrafficStore Load()
        {
            var t = new TrafficStore();
            try
            {
                if (File.Exists(FilePath) &&
                    new JavaScriptSerializer().DeserializeObject(File.ReadAllText(FilePath, Encoding.UTF8)) is Dictionary<string, object> d)
                {
                    t.Day = d.TryGetValue("Day", out object day) ? day?.ToString() ?? "" : "";
                    t.Month = d.TryGetValue("Month", out object month) ? month?.ToString() ?? "" : "";
                    t.DayIn = Num(d, "DayIn"); t.DayOut = Num(d, "DayOut");
                    t.MonthIn = Num(d, "MonthIn"); t.MonthOut = Num(d, "MonthOut");
                }
            }
            catch { }
            return t;
        }

        private static double Num(Dictionary<string, object> d, string key)
        {
            try { return d.TryGetValue(key, out object value) && value != null ? Convert.ToDouble(value) : 0; }
            catch { return 0; }
        }

        public void Add(double received, double sent)
        {
            var now = DateTime.Now;
            string day = now.ToString("yyyy-MM-dd"), month = now.ToString("yyyy-MM");
            if (Day != day) { Day = day; DayIn = 0; DayOut = 0; }
            if (Month != month) { Month = month; MonthIn = 0; MonthOut = 0; }
            DayIn += received; DayOut += sent;
            MonthIn += received; MonthOut += sent;
        }

        public void Save()
        {
            try
            {
                Directory.CreateDirectory(AppSettings.DataDir);
                var data = new Dictionary<string, object>
                {
                    ["Day"] = Day, ["DayIn"] = DayIn, ["DayOut"] = DayOut,
                    ["Month"] = Month, ["MonthIn"] = MonthIn, ["MonthOut"] = MonthOut,
                };
                File.WriteAllText(FilePath, new JavaScriptSerializer().Serialize(data), new UTF8Encoding(false));
            }
            catch { }
        }
    }

    /// <summary>"Start with Windows": a value in HKCU\…\Run, the same one the installer sets.</summary>
    internal static class Autostart
    {
        private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string ValueName = "SystemWidget";

        private static string Command => "\"" + System.Windows.Forms.Application.ExecutablePath + "\"";

        public static bool IsEnabled
        {
            get
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RunKey))
                    return key?.GetValue(ValueName) is string value && value.Length > 0;
            }
        }

        public static void Set(bool enabled)
        {
            using (var key = Registry.CurrentUser.CreateSubKey(RunKey))
            {
                if (enabled) key.SetValue(ValueName, Command);
                else if (key.GetValue(ValueName) != null) key.DeleteValue(ValueName);
            }
        }
    }
}
