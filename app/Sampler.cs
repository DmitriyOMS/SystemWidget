using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Linq;
using System.Management;
using System.Net.NetworkInformation;
using System.Text;
using System.Text.RegularExpressions;

namespace SystemWidget
{
    internal sealed class SampleRequest
    {
        public bool Sensors, Processes, Wifi, Health;
        public string PingHost;
        public bool Any => Sensors || Processes || Wifi || Health || PingHost != null;
    }

    internal sealed class NamedValue
    {
        public string Name;
        public double Value;
    }

    internal sealed class HealthInfo
    {
        public string Status = "Unknown";
        public int Count;
        public double? Wear;
    }

    internal sealed class SampleResult
    {
        public bool SensorsAsked, HasSensors, PingAsked, WifiAsked;
        public double? CpuTemp, GpuLoad, GpuTemp, Vram, SsdTemp, Fan, Ping;
        public List<NamedValue> TopCpu, TopRam;
        public string Ssid;
        public int? Signal;
        public HealthInfo Health;
    }

    /// <summary>
    /// Everything slow runs here, on a background task, not in the window thread:
    /// Libre Hardware Monitor sensors, processes, ping, Wi-Fi and disk health.
    /// One collection runs at a time, so the state kept between runs needs no locking.
    /// </summary>
    internal sealed class Sampler
    {
        private Dictionary<uint, double[]> processPrevious;
        private DateTime healthTime = DateTime.MinValue;
        private HealthInfo health;

        public SampleResult Collect(SampleRequest want)
        {
            var result = new SampleResult();
            if (want.Sensors) ReadSensors(result);
            if (want.Processes) ReadProcesses(result);
            if (want.PingHost != null) ReadPing(result, want.PingHost);
            if (want.Wifi) ReadWifi(result);
            if (want.Health) result.Health = ReadHealth();
            return result;
        }

        private sealed class Sensor
        {
            public string Identifier, Name, Type;
            public double Value;
        }

        private static ManagementObjectSearcher Query(string scope, string query, int seconds) =>
            new ManagementObjectSearcher(new ManagementScope(scope), new ObjectQuery(query),
                new EnumerationOptions { Timeout = TimeSpan.FromSeconds(seconds), ReturnImmediately = true, Rewindable = false });

        private static void ReadSensors(SampleResult result)
        {
            result.SensorsAsked = true;
            try
            {
                var sensors = new List<Sensor>();
                using (var searcher = Query(@"root\LibreHardwareMonitor", "SELECT Identifier, Name, SensorType, Value FROM Sensor", 3))
                {
                    foreach (ManagementObject o in searcher.Get())
                    {
                        using (o)
                        {
                            if (o["Value"] == null) continue;
                            double value = Convert.ToDouble(o["Value"]);
                            if (double.IsNaN(value)) continue;
                            sensors.Add(new Sensor { Identifier = (string)o["Identifier"] ?? "", Name = (string)o["Name"] ?? "", Type = (string)o["SensorType"] ?? "", Value = value });
                        }
                    }
                }
                result.HasSensors = sensors.Count > 0;

                var cpu = sensors.Where(s => s.Type == "Temperature" && Regex.IsMatch(s.Identifier, "^/(intelcpu|amdcpu)/")).ToList();
                var package = cpu.Where(s => Regex.IsMatch(s.Name, @"CPU Package|\(Tctl/Tdie\)")).ToList();
                if (package.Count > 0) cpu = package;
                if (cpu.Count > 0) result.CpuTemp = cpu.Max(s => s.Value);

                // Several GPUs: take the one that is loaded most right now.
                var gpu = sensors.Where(s => Regex.IsMatch(s.Identifier, "^/gpu-[^/]+/[^/]+/"))
                    .GroupBy(s => string.Join("/", s.Identifier.Split('/').Skip(1).Take(2)))
                    .OrderByDescending(g => g.FirstOrDefault(s => s.Type == "Load" && s.Name == "GPU Core")?.Value ?? -1)
                    .FirstOrDefault();
                if (gpu != null)
                {
                    result.GpuLoad = gpu.FirstOrDefault(s => s.Type == "Load" && s.Name == "GPU Core")?.Value;
                    result.GpuTemp = gpu.FirstOrDefault(s => s.Type == "Temperature" && s.Name == "GPU Core")?.Value;
                    var vram = gpu.FirstOrDefault(s => (s.Type == "SmallData" || s.Type == "Data") && s.Name == "GPU Memory Used");
                    if (vram != null) result.Vram = vram.Type == "SmallData" ? vram.Value / 1024 : vram.Value;
                }

                var ssd = sensors.Where(s => s.Type == "Temperature" && Regex.IsMatch(s.Identifier, "^/(nvme|ssd)/")).ToList();
                if (ssd.Count > 0) result.SsdTemp = ssd.Max(s => s.Value);
                var fans = sensors.Where(s => s.Type == "Fan").ToList();
                if (fans.Count > 0) result.Fan = fans.Max(s => s.Value);
            }
            catch { result.HasSensors = false; }
        }

        /// <summary>Raw counters: CPU % is computed from the difference with the previous run.</summary>
        private void ReadProcesses(SampleResult result)
        {
            try
            {
                int cores = Environment.ProcessorCount;
                var current = new Dictionary<uint, double[]>();
                var cpu = new Dictionary<string, double>();
                var ram = new Dictionary<string, double>();
                using (var searcher = Query(@"root\cimv2", "SELECT Name, IDProcess, PercentProcessorTime, WorkingSetPrivate, Timestamp_Sys100NS FROM Win32_PerfRawData_PerfProc_Process", 5))
                {
                    foreach (ManagementObject o in searcher.Get())
                    {
                        using (o)
                        {
                            string name = (string)o["Name"];
                            if (name == null || name == "_Total" || name == "Idle") continue;
                            name = Regex.Replace(name, @"#\d+$", "");
                            uint id = Convert.ToUInt32(o["IDProcess"]);
                            double time = Convert.ToDouble(o["PercentProcessorTime"]);
                            double stamp = Convert.ToDouble(o["Timestamp_Sys100NS"]);
                            current[id] = new[] { time, stamp };
                            ram[name] = (ram.TryGetValue(name, out double r) ? r : 0) + Convert.ToDouble(o["WorkingSetPrivate"]);
                            if (processPrevious != null && processPrevious.TryGetValue(id, out double[] before))
                            {
                                double elapsed = stamp - before[1];
                                if (elapsed > 0)
                                    cpu[name] = (cpu.TryGetValue(name, out double c) ? c : 0) + 100 * (time - before[0]) / elapsed / cores;
                            }
                        }
                    }
                }
                if (processPrevious != null)
                    result.TopCpu = cpu.OrderByDescending(p => p.Value).Take(3).Select(p => new NamedValue { Name = p.Key, Value = Math.Max(0.0, p.Value) }).ToList();
                result.TopRam = ram.OrderByDescending(p => p.Value).Take(3).Select(p => new NamedValue { Name = p.Key, Value = p.Value }).ToList();
                processPrevious = current;
            }
            catch { }
        }

        private static void ReadPing(SampleResult result, string host)
        {
            result.PingAsked = true;
            try
            {
                using (var ping = new Ping())
                {
                    var reply = ping.Send(host, 1000);
                    result.Ping = reply.Status == IPStatus.Success ? reply.RoundtripTime : -1;
                }
            }
            catch { result.Ping = -1; }
        }

        private static void ReadWifi(SampleResult result)
        {
            result.WifiAsked = true;
            try
            {
                var info = new ProcessStartInfo("netsh", "wlan show interfaces")
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardOutput = true,
                    StandardOutputEncoding = Encoding.GetEncoding(CultureInfo.CurrentCulture.TextInfo.OEMCodePage),
                };
                string output;
                using (var process = Process.Start(info))
                {
                    output = process.StandardOutput.ReadToEnd();
                    process.WaitForExit(3000);
                }
                foreach (string line in output.Split('\n'))
                {
                    Match m;
                    if (result.Ssid == null && (m = Regex.Match(line, @"^\s*SSID\s*:\s*(.+?)\s*$")).Success) result.Ssid = m.Groups[1].Value;
                    else if (result.Signal == null && (m = Regex.Match(line, @":\s*(\d{1,3})\s*%\s*$")).Success) result.Signal = int.Parse(m.Groups[1].Value);
                }
            }
            catch { }
        }

        /// <summary>SMART status changes rarely: Windows is asked once in five minutes.</summary>
        private HealthInfo ReadHealth()
        {
            if (health != null && (DateTime.Now - healthTime).TotalMinutes < 5) return health;
            healthTime = DateTime.Now;
            var info = new HealthInfo();
            try
            {
                var states = new List<int>();
                using (var searcher = Query(@"root\Microsoft\Windows\Storage", "SELECT * FROM MSFT_PhysicalDisk", 10))
                {
                    foreach (ManagementObject disk in searcher.Get())
                    {
                        using (disk)
                        {
                            states.Add(Convert.ToInt32(disk["HealthStatus"]));
                            try
                            {
                                foreach (ManagementObject counter in disk.GetRelated("MSFT_StorageReliabilityCounter"))
                                {
                                    using (counter)
                                    {
                                        if (counter["Wear"] != null)
                                            info.Wear = Math.Max(info.Wear ?? 0, Convert.ToDouble(counter["Wear"]));
                                    }
                                }
                            }
                            catch { }
                        }
                    }
                }
                // HealthStatus: 0 healthy, 1 warning, 2 unhealthy.
                info.Count = states.Count;
                info.Status = states.Count == 0 ? "Unknown" : states.Contains(2) ? "Unhealthy" : states.Contains(1) ? "Warning" : "Healthy";
            }
            catch { info.Status = "Unknown"; }
            health = info;
            return info;
        }
    }
}
