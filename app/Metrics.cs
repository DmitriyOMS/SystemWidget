using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Windows.Forms;

namespace SystemWidget
{
    internal enum SparkKind { None, Percent, Temp, Auto }

    internal sealed class MetricGroup
    {
        public string Id, Title;
        public List<MetricItem> Items = new List<MetricItem>();
        public Label Label;
    }

    /// <summary>One line (or several, for process lists) of the widget.</summary>
    internal sealed class MetricItem
    {
        public string Key, Caption;
        public bool Sensor;
        public SparkKind Spark;
        public int Rows = 1;
        public MetricGroup Group;

        // Runtime state.
        public string Role = "Muted";
        public double? Last;
        public readonly List<double> History = new List<double>();
        public Label[] Captions, Values;
        public RectangleF? SparkRect;
    }

    /// <summary>Alert threshold: red colour and a notification; yellow starts <see cref="Warn"/> units earlier.</summary>
    internal sealed class AlertDef
    {
        public string Key, Caption, Unit;
        public int Default, Min, Max, Warn;
        public bool Below;
    }

    internal static class Catalog
    {
        public static readonly string SystemDrive = Path.GetPathRoot(Environment.GetFolderPath(Environment.SpecialFolder.Windows)).TrimEnd('\\');
        public const int HistorySize = 30;

        public static readonly List<MetricGroup> Groups = Build();
        public static readonly Dictionary<string, MetricItem> Items = Groups.SelectMany(g => g.Items).ToDictionary(i => i.Key);

        public static readonly List<AlertDef> Alerts = new List<AlertDef>
        {
            new AlertDef { Key = "CpuLoad", Caption = "Загрузка ЦП", Unit = "%", Default = 95, Min = 50, Max = 100, Warn = 15 },
            new AlertDef { Key = "CpuTemp", Caption = "Температура ЦП", Unit = "°C", Default = 90, Min = 50, Max = 110, Warn = 15 },
            new AlertDef { Key = "Ram", Caption = "Занято ОЗУ", Unit = "%", Default = 92, Min = 50, Max = 100, Warn = 12 },
            new AlertDef { Key = "DiskFree", Caption = "Свободно на " + SystemDrive + " меньше", Unit = "%", Default = 5, Min = 1, Max = 50, Below = true },
            new AlertDef { Key = "GpuLoad", Caption = "Загрузка ГП", Unit = "%", Default = 97, Min = 50, Max = 100, Warn = 12 },
            new AlertDef { Key = "GpuTemp", Caption = "Температура ГП", Unit = "°C", Default = 88, Min = 50, Max = 110, Warn = 13 },
            new AlertDef { Key = "SsdTemp", Caption = "Температура SSD", Unit = "°C", Default = 70, Min = 40, Max = 100, Warn = 10 },
            new AlertDef { Key = "Ping", Caption = "Пинг", Unit = "мс", Default = 250, Min = 20, Max = 2000, Warn = 150 },
        };
        public static readonly Dictionary<string, AlertDef> AlertByKey = Alerts.ToDictionary(a => a.Key);

        public static readonly List<KeyValuePair<string, string>> TrayChoices = new List<KeyValuePair<string, string>>
        {
            new KeyValuePair<string, string>("Logo", "Логотип"),
            new KeyValuePair<string, string>("CpuLoad", "Загрузка ЦП"),
            new KeyValuePair<string, string>("CpuTemp", "Температура ЦП"),
            new KeyValuePair<string, string>("Ram", "Занято ОЗУ"),
            new KeyValuePair<string, string>("GpuLoad", "Загрузка ГП"),
            new KeyValuePair<string, string>("GpuTemp", "Температура ГП"),
        };

        public static readonly int[] ScaleChoices = { 50, 60, 70, 80, 90, 100, 115, 130, 150 };

        public static readonly List<KeyValuePair<int, string>> GapChoices = new List<KeyValuePair<int, string>>
        {
            new KeyValuePair<int, string>(0, "вплотную"),
            new KeyValuePair<int, string>(8, "8 пикселей"),
            new KeyValuePair<int, string>(16, "16 пикселей"),
        };

        private static List<MetricGroup> Build()
        {
            var groups = new List<MetricGroup>();
            MetricGroup group = null;
            void Group(string id, string title) => groups.Add(group = new MetricGroup { Id = id, Title = title });
            void Item(string key, string caption, SparkKind spark = SparkKind.None, bool sensor = false, int rows = 1) =>
                group.Items.Add(new MetricItem { Key = key, Caption = caption, Spark = spark, Sensor = sensor, Rows = rows, Group = group });

            Group("System", "Система");
            Item("Clock", "Время");
            Item("Uptime", "Без перезагрузки");
            Group("Cpu", "Процессор");
            Item("CpuLoad", "Загрузка", SparkKind.Percent);
            Item("CpuTemp", "Температура", SparkKind.Temp, sensor: true);
            Group("Memory", "Память и диск");
            Item("Ram", "Оперативная память", SparkKind.Percent);
            Item("DiskFree", "Свободно на " + SystemDrive);
            Item("DiskIo", "Чтение / запись", SparkKind.Auto);
            Item("SsdTemp", "Температура SSD", SparkKind.Temp, sensor: true);
            Item("DiskHealth", "Здоровье дисков");
            Group("Gpu", "Видеокарта");
            Item("GpuLoad", "Загрузка", SparkKind.Percent, sensor: true);
            Item("GpuTemp", "Температура", SparkKind.Temp, sensor: true);
            Item("Vram", "Видеопамять", SparkKind.Auto, sensor: true);
            Group("Net", "Сеть");
            Item("Net", "Приём / отправка", SparkKind.Auto);
            Item("Ping", "Пинг", SparkKind.Auto);
            Item("Wifi", "Wi‑Fi");
            Item("TrafficDay", "Трафик за сегодня");
            Item("TrafficMonth", "Трафик за месяц");
            Group("TopCpu", "Процессы · нагрузка ЦП");
            Item("TopCpu", "Больше всех грузят ЦП", rows: 3);
            Group("TopRam", "Процессы · память");
            Item("TopRam", "Больше всех занимают памяти", rows: 3);
            Group("Power", "Питание и охлаждение");
            Item("Fan", "Вентиляторы, макс.", SparkKind.Auto, sensor: true);
            Item("Battery", "Батарея");
            return groups;
        }
    }

    internal static class Format
    {
        public static string Rates(double first, double second) =>
            Math.Max(first, second) >= 1 << 20
                ? string.Format("{0:N1} / {1:N1} МиБ/с", first / (1 << 20), second / (1 << 20))
                : string.Format("{0:N0} / {1:N0} КиБ/с", first / 1024, second / 1024);

        public static string Bytes(double bytes) =>
            bytes >= 1 << 30 ? string.Format("{0:N2} ГиБ", bytes / (1 << 30))
            : bytes >= 1 << 20 ? string.Format("{0:N0} МиБ", bytes / (1 << 20))
            : string.Format("{0:N0} КиБ", bytes / 1024);

        public static string Duration(TimeSpan span) =>
            span.TotalDays >= 1 ? string.Format("{0} д {1} ч {2} мин", (int)Math.Floor(span.TotalDays), span.Hours, span.Minutes)
            : span.TotalHours >= 1 ? string.Format("{0} ч {1} мин", span.Hours, span.Minutes)
            : string.Format("{0} мин", span.Minutes);
    }
}
