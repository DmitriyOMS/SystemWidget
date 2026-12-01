using System;
using System.Threading;
using System.Windows.Forms;

namespace SystemWidget
{
    internal static class Program
    {
        private const string MutexName = @"Local\SystemWidget.Single";
        private const string ShowEventName = @"Local\SystemWidget.Show";

        /// <summary>
        /// SystemWidget.exe                       — the widget (one copy; a second start shows the running one).
        /// SystemWidget.exe --check [--snapshot DIR] [--report FILE] — self-check: collect metrics, save pictures, exit.
        /// </summary>
        [STAThread]
        private static int Main(string[] args)
        {
            bool check = false;
            string snapshot = null, report = null;
            for (int i = 0; i < args.Length; i++)
            {
                switch (args[i].ToLowerInvariant())
                {
                    case "--check": check = true; break;
                    case "--snapshot" when i + 1 < args.Length: snapshot = args[++i]; break;
                    case "--report" when i + 1 < args.Length: report = args[++i]; break;
                }
            }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            if (check)
            {
                using (var widget = new WidgetForm(true))
                    return widget.RunCheck(snapshot, report);
            }

            using (var mutex = new Mutex(true, MutexName, out bool first))
            using (var showEvent = new EventWaitHandle(false, EventResetMode.AutoReset, ShowEventName))
            {
                if (!first)
                {
                    showEvent.Set();
                    return 0;
                }
                using (var widget = new WidgetForm(false))
                {
                    // A second start of the exe asks this copy to show itself.
                    var listener = new Thread(() =>
                    {
                        try
                        {
                            while (showEvent.WaitOne())
                            {
                                if (widget.IsDisposed) return;
                                widget.BeginInvoke(new Action(widget.ShowWidget));
                            }
                        }
                        catch { }
                    }) { IsBackground = true };
                    listener.Start();
                    Application.Run(widget);
                }
                GC.KeepAlive(mutex);
            }
            return 0;
        }
    }
}
