using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Windows.Forms;

namespace SystemWidget
{
    /// <summary>Settings window: metrics, look, behaviour, alerts. Changes apply at once and are saved on close.</summary>
    internal sealed class SettingsForm : Form
    {
        private readonly WidgetForm widget;
        private readonly AppSettings settings;
        private readonly ThemeBinder binder = new ThemeBinder();
        private readonly ThemeBinder listBinder = new ThemeBinder();
        private readonly FontSet fonts = new FontSet(1f);
        private readonly ToolTip toolTip = new ToolTip();
        private readonly Dictionary<string, Panel> pages = new Dictionary<string, Panel>();
        private readonly Dictionary<string, Label> navItems = new Dictionary<string, Label>();
        private readonly Label closeButton;
        private readonly int pageWidth, pageHeight;
        private string currentPage = "Metrics";
        private bool syncing;

        private readonly Panel metricList;
        private RadioButton darkRadio, lightRadio;
        private ComboBox scaleCombo, gapCombo, screenCombo, trayCombo;
        private TrackBar opacityBar;
        private Label opacityValue, hotkeyStatus;
        private CheckBox sparkBox, topMostBox, trayBox, autostartBox, snapBox, clickThroughBox, alertsBox;
        private TextBox hotkeyBox, pingBox;
        private NumericUpDown alertMinutes;
        private readonly Dictionary<string, NumericUpDown> thresholdBoxes = new Dictionary<string, NumericUpDown>();

        private static readonly (string Id, string Title)[] PageTitles =
        {
            ("Metrics", "Показатели"), ("Look", "Оформление"), ("Behavior", "Поведение"), ("Alerts", "Уведомления"),
        };

        public SettingsForm(WidgetForm widget)
        {
            this.widget = widget;
            settings = widget.Settings;
            Text = "Настройки — Системный виджет";
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.CenterScreen;
            AutoScaleMode = AutoScaleMode.None;
            KeyPreview = true;
            Font = fonts["Row"];
            ClientSize = new Size(Pd(640), Pd(600));
            Icon = widget.AppIcon;
            DoubleBuffered = true;
            binder.Add(this, "Text", "Back");

            int width = ClientSize.Width, height = ClientSize.Height;
            var header = binder.Add(new Panel(), null, "Header");
            header.SetBounds(0, 0, width, Pd(40));
            Controls.Add(header);
            var title = binder.Add(Ui.Text(header, "Настройки", fonts["Title"]), "Text", null);
            title.SetBounds(Pd(16), 0, Pd(300), Pd(40));
            closeButton = Ui.HeaderButton(header, '', true, fonts["Icon"], toolTip, "Закрыть");
            closeButton.SetBounds(width - Pd(40), 0, Pd(40), Pd(40));
            closeButton.Click += (s, e) => Close();
            MouseEventHandler drag = (s, e) => { if (e.Button == MouseButtons.Left) Native.DragWindow(Handle); };
            header.MouseDown += drag;
            title.MouseDown += drag;

            var nav = binder.Add(new Panel(), null, "Header");
            nav.SetBounds(0, Pd(40), Pd(170), height - Pd(40));
            Controls.Add(nav);
            var version = binder.Add(Ui.Text(nav, "Версия " + Application.ProductVersion, fonts["Small"]), "Muted", null);
            version.SetBounds(Pd(20), nav.Height - Pd(40), Pd(140), Pd(24));

            int pageX = Pd(190);
            pageWidth = width - pageX - Pd(20);
            pageHeight = height - Pd(56) - Pd(64);
            int navY = Pd(12);
            foreach (var (id, pageTitle) in PageTitles)
            {
                var page = binder.Add(new Panel { Visible = false }, "Text", "Back");
                page.SetBounds(pageX, Pd(56), pageWidth, pageHeight);
                Controls.Add(page);
                pages[id] = page;

                var item = binder.Add(Ui.Text(nav, "   " + pageTitle, fonts["Row"]), "Text", null);
                item.SetBounds(Pd(8), navY, Pd(154), Pd(36));
                item.Cursor = Cursors.Hand;
                item.Click += (s, e) => SelectPage(id);
                item.MouseEnter += (s, e) => { if (id != currentPage) item.BackColor = Palette.Get("Hover"); };
                item.MouseLeave += (s, e) => { if (id != currentPage) item.BackColor = Color.Transparent; };
                navItems[id] = item;
                navY += Pd(40);
            }

            var done = binder.Add(new Button { Text = "Готово", FlatStyle = FlatStyle.Flat, Cursor = Cursors.Hand }, "Accent", "Back");
            done.SetBounds(width - Pd(130), height - Pd(50), Pd(110), Pd(32));
            done.Click += (s, e) => Close();
            Controls.Add(done);

            metricList = BuildMetricsPage(pages["Metrics"]);
            BuildLookPage(pages["Look"]);
            BuildBehaviorPage(pages["Behavior"]);
            BuildAlertsPage(pages["Alerts"]);
        }

        private int Pd(float value) => widget.Pd(value);

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            Native.StyleWindow(Handle, Palette.Get("Line"));
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            Ui.PaintBorder(this, e);
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            if (e.KeyCode == Keys.Escape && !(ActiveControl is TextBox)) Close();
            base.OnKeyDown(e);
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                Hide();
                widget.SaveSettings();
            }
            base.OnFormClosing(e);
        }

        public void ShowPage(string id)
        {
            SyncControls();
            SelectPage(id);
            TopMost = true;
            Show();
            Activate();
        }

        private void SelectPage(string id)
        {
            if (!pages.ContainsKey(id)) id = "Metrics";
            currentPage = id;
            foreach (var pair in pages)
            {
                bool selected = pair.Key == id;
                pair.Value.Visible = selected;
                var item = navItems[pair.Key];
                item.BackColor = selected ? Palette.Get("Hover") : Color.Transparent;
                item.ForeColor = selected ? Palette.Get("Accent") : Palette.Get("Text");
                item.Font = selected ? fonts["Group"] : fonts["Row"];
            }
        }

        public void ApplyTheme()
        {
            binder.ApplyAll();
            listBinder.ApplyAll();
            closeButton.ForeColor = Palette.Get("Muted");
            SelectPage(currentPage);
            if (IsHandleCreated) Native.StyleWindow(Handle, Palette.Get("Line"));
            Invalidate(true);
        }

        public void SyncClickThrough(bool on)
        {
            if (clickThroughBox.Checked == on) return;
            syncing = true;
            clickThroughBox.Checked = on;
            syncing = false;
        }

        // ---------- Control helpers ----------
        private void AddPageTitle(Panel page, string text, string hint = null)
        {
            binder.Add(Ui.Text(page, text, fonts["Page"]), "Text", null).SetBounds(0, 0, pageWidth, Pd(30));
            if (hint == null) return;
            var label = binder.Add(Ui.Text(page, hint, fonts["Small"], ContentAlignment.TopLeft), "Muted", null);
            label.AutoEllipsis = false;
            label.SetBounds(0, Pd(32), pageWidth, Pd(34));
        }

        private Label AddCaption(Panel page, string text, int x, int y, int width, string role = "Text", string font = "Row")
        {
            var label = binder.Add(Ui.Text(page, text, fonts[font]), role, null);
            label.SetBounds(x, y, width, Pd(28));
            return label;
        }

        private CheckBox AddCheck(Panel page, string text, int y, Action<bool> onChange, int x = 2)
        {
            var box = new CheckBox { Text = text, FlatStyle = FlatStyle.Flat, Cursor = Cursors.Hand };
            box.SetBounds(Pd(x), y, pageWidth - Pd(x + 2), Pd(28));
            box.CheckedChanged += (s, e) => { if (!syncing) onChange(box.Checked); };
            page.Controls.Add(box);
            return binder.Add(box, "Text", "Back");
        }

        private ComboBox AddCombo(Panel page, int x, int y, int width, IEnumerable<string> items, Action<int> onChange)
        {
            var combo = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, FlatStyle = FlatStyle.Flat };
            combo.SetBounds(x, y, width, Pd(28));
            foreach (string text in items) combo.Items.Add(text);
            combo.SelectedIndexChanged += (s, e) => { if (!syncing && combo.SelectedIndex >= 0) onChange(combo.SelectedIndex); };
            page.Controls.Add(combo);
            return binder.Add(combo, "Text", "Field");
        }

        private NumericUpDown AddNumber(Panel page, int x, int y, int width, int min, int max, Action<int> onChange)
        {
            var number = new NumericUpDown { Minimum = min, Maximum = max, BorderStyle = BorderStyle.FixedSingle };
            number.SetBounds(x, y, width, Pd(28));
            number.ValueChanged += (s, e) => { if (!syncing) onChange((int)number.Value); };
            page.Controls.Add(number);
            return binder.Add(number, "Text", "Field");
        }

        private TextBox AddTextBox(Panel page, int x, int y, int width)
        {
            var box = new TextBox { BorderStyle = BorderStyle.FixedSingle };
            box.SetBounds(x, y, width, Pd(28));
            page.Controls.Add(box);
            return binder.Add(box, "Text", "Field");
        }

        // ---------- Page: metrics (checkboxes and order arrows, rebuilt after every move) ----------
        private Panel BuildMetricsPage(Panel page)
        {
            AddPageTitle(page, "Показатели", "Отметьте, что показывать в виджете. Стрелки меняют порядок групп и строк внутри группы.");
            var list = binder.Add(new Panel { AutoScroll = true }, "Text", "Back");
            list.SetBounds(0, Pd(70), pageWidth, pageHeight - Pd(70));
            page.Controls.Add(list);
            return list;
        }

        private void AddArrow(int x, int y, char glyph, Action onClick)
        {
            var button = listBinder.Add(Ui.Text(metricList, glyph.ToString(), new Font("Segoe MDL2 Assets", 8f), ContentAlignment.MiddleCenter), "Muted", null);
            button.AutoEllipsis = false;
            button.SetBounds(x, y, Pd(28), Pd(26));
            button.Cursor = Cursors.Hand;
            button.MouseEnter += (s, e) => { button.BackColor = Palette.Get("Hover"); button.ForeColor = Palette.Get("Text"); };
            button.MouseLeave += (s, e) => { button.BackColor = Color.Transparent; button.ForeColor = Palette.Get("Muted"); };
            button.Click += (s, e) => onClick();
        }

        private void RebuildMetricList()
        {
            int scroll = metricList.VerticalScroll.Value;
            metricList.SuspendLayout();
            foreach (Control control in metricList.Controls.Cast<Control>().ToList()) control.Dispose();
            metricList.Controls.Clear();
            listBinder.Clear();
            int listWidth = pageWidth - Pd(24);
            int y = 0;
            foreach (var group in settings.OrderedGroups().ToList())
            {
                var title = listBinder.Add(Ui.Text(metricList, group.Title, fonts["Group"], ContentAlignment.BottomLeft), "Group", null);
                title.SetBounds(0, y, listWidth - Pd(60), Pd(26));
                AddArrow(listWidth - Pd(58), y, '', () => MoveGroup(group, -1));
                AddArrow(listWidth - Pd(28), y, '', () => MoveGroup(group, 1));
                y += Pd(30);
                foreach (var item in settings.OrderedItems(group).ToList())
                {
                    var box = new CheckBox
                    {
                        Text = item.Caption + (item.Sensor ? "  ·  LHM" : ""),
                        Checked = settings.IsShown(item.Key),
                        FlatStyle = FlatStyle.Flat,
                        Cursor = Cursors.Hand,
                    };
                    box.SetBounds(Pd(4), y, listWidth - Pd(66), Pd(26));
                    box.CheckedChanged += (s, e) =>
                    {
                        if (box.Checked) settings.Hidden.Remove(item.Key); else settings.Hidden.Add(item.Key);
                        widget.UpdateWidgetLayout();
                        widget.StartSampler();
                    };
                    metricList.Controls.Add(box);
                    listBinder.Add(box, "Text", "Back");
                    if (group.Items.Count > 1)
                    {
                        AddArrow(listWidth - Pd(58), y, '', () => MoveItem(item, -1));
                        AddArrow(listWidth - Pd(28), y, '', () => MoveItem(item, 1));
                    }
                    y += Pd(28);
                }
                y += Pd(8);
            }
            metricList.ResumeLayout();
            metricList.AutoScrollPosition = new Point(0, scroll);
        }

        private void MoveGroup(MetricGroup group, int direction) =>
            Swap(settings.GroupOrder, settings.OrderedGroups().Select(g => g.Id).ToList(), group.Id, direction);

        private void MoveItem(MetricItem item, int direction) =>
            Swap(settings.MetricOrder, settings.OrderedItems(item.Group).Select(i => i.Key).ToList(), item.Key, direction);

        private void Swap(List<string> order, List<string> visibleOrder, string id, int direction)
        {
            int i = visibleOrder.IndexOf(id), j = i + direction;
            if (j < 0 || j >= visibleOrder.Count) return;
            int a = order.IndexOf(id), b = order.IndexOf(visibleOrder[j]);
            order[a] = visibleOrder[j];
            order[b] = id;
            RebuildMetricList();
            widget.UpdateWidgetLayout();
        }

        // ---------- Page: look ----------
        private void BuildLookPage(Panel page)
        {
            AddPageTitle(page, "Оформление");
            AddCaption(page, "Тема", 0, Pd(50), Pd(150));
            darkRadio = AddRadio(page, "Тёмная", "Dark", Pd(160));
            lightRadio = AddRadio(page, "Светлая", "Light", Pd(270));

            AddCaption(page, "Масштаб виджета", 0, Pd(92), Pd(150));
            scaleCombo = AddCombo(page, Pd(160), Pd(92), Pd(110), Catalog.ScaleChoices.Select(c => c + " %"),
                index => widget.SetScale(Catalog.ScaleChoices[index]));

            AddCaption(page, "Прозрачность", 0, Pd(134), Pd(150));
            opacityBar = new TrackBar { Minimum = 30, Maximum = 100, SmallChange = 5, LargeChange = 10, TickFrequency = 10 };
            opacityBar.SetBounds(Pd(154), Pd(130), Pd(220), Pd(40));
            page.Controls.Add(opacityBar);
            binder.Add(opacityBar, "Text", "Back");
            opacityValue = AddCaption(page, "", Pd(380), Pd(134), Pd(60), "Muted");
            opacityBar.ValueChanged += (s, e) =>
            {
                opacityValue.Text = opacityBar.Value + " %";
                if (syncing) return;
                settings.Opacity = opacityBar.Value;
                widget.ApplyWindowStyle();
            };

            sparkBox = AddCheck(page, "Мини-графики за последнюю минуту", Pd(182), on =>
            {
                settings.Sparklines = on;
                widget.UpdateWidgetLayout();
            });
        }

        private RadioButton AddRadio(Panel page, string text, string theme, int x)
        {
            var radio = new RadioButton { Text = text, FlatStyle = FlatStyle.Flat, Cursor = Cursors.Hand };
            radio.SetBounds(x, Pd(50), Pd(105), Pd(28));
            radio.CheckedChanged += (s, e) => { if (radio.Checked && !syncing) widget.ApplyTheme(theme); };
            page.Controls.Add(radio);
            return binder.Add(radio, "Text", "Back");
        }

        // ---------- Page: behaviour ----------
        private void BuildBehaviorPage(Panel page)
        {
            AddPageTitle(page, "Поведение");
            topMostBox = AddCheck(page, "Поверх всех окон", Pd(46), on => widget.SetTopMost(on));
            trayBox = AddCheck(page, "Сворачивать в трей при закрытии", Pd(76), on => settings.TrayOnClose = on);
            autostartBox = AddCheck(page, "Запускать вместе с Windows", Pd(106), on =>
            {
                try { Autostart.Set(on); }
                catch (Exception ex) { MessageBox.Show(this, "Не удалось изменить автозапуск: " + ex.Message, Text); }
            });
            snapBox = AddCheck(page, "Прилипать к краям экрана при перетаскивании", Pd(136), on =>
            {
                settings.Snap = on;
                gapCombo.Enabled = on;
                widget.UpdateSnapper();
            });
            AddCaption(page, "Отступ от края", Pd(22), Pd(166), Pd(150));
            gapCombo = AddCombo(page, Pd(176), Pd(166), Pd(170), Catalog.GapChoices.Select(c => c.Value), index =>
            {
                settings.SnapGap = Catalog.GapChoices[index].Key;
                widget.UpdateSnapper();
            });
            clickThroughBox = AddCheck(page, "Сквозные щелчки: мышь проходит сквозь виджет", Pd(206), on => widget.SetClickThrough(on));
            AddCaption(page, "Выключаются из меню значка в трее или горячей клавишей.", Pd(22), Pd(232), pageWidth - Pd(22), "Muted", "Small");

            AddCaption(page, "Монитор", 0, Pd(270), Pd(170));
            screenCombo = AddCombo(page, Pd(176), Pd(270), Pd(240), new string[0], index => widget.MoveToScreen(index));

            AddCaption(page, "Горячая клавиша", 0, Pd(308), Pd(170));
            hotkeyBox = AddTextBox(page, Pd(176), Pd(308), Pd(170));
            hotkeyBox.ReadOnly = true;
            hotkeyBox.Cursor = Cursors.Hand;
            hotkeyStatus = AddCaption(page, "", Pd(354), Pd(308), pageWidth - Pd(354), "Muted", "Small");
            var hint = AddCaption(page, "Показать или скрыть виджет. Щёлкните в поле и нажмите сочетание; Backspace — убрать.", 0, Pd(336), pageWidth, "Muted", "Small");
            hint.AutoEllipsis = false;
            hint.Height = Pd(34);
            hotkeyBox.KeyDown += OnHotkeyKeyDown;

            AddCaption(page, "В значке трея", 0, Pd(376), Pd(170));
            trayCombo = AddCombo(page, Pd(176), Pd(376), Pd(200), Catalog.TrayChoices.Select(c => c.Value), index =>
            {
                settings.TrayMetric = Catalog.TrayChoices[index].Key;
                widget.UpdateTrayIcon();
                widget.StartSampler();
            });
            AddCaption(page, "Адрес для пинга", 0, Pd(414), Pd(170));
            pingBox = AddTextBox(page, Pd(176), Pd(414), Pd(200));
            pingBox.TextChanged += (s, e) =>
            {
                if (syncing) return;
                string value = pingBox.Text.Trim();
                if (value.Length == 0) return;
                settings.PingHost = value;
                widget.SetPingCaption(value);
            };
        }

        private void OnHotkeyKeyDown(object sender, KeyEventArgs e)
        {
            e.SuppressKeyPress = true;
            e.Handled = true;
            Keys code = e.KeyCode;
            if (e.Modifiers == Keys.None && (code == Keys.Back || code == Keys.Delete || code == Keys.Escape)) settings.Hotkey = "";
            else if (code == Keys.ControlKey || code == Keys.ShiftKey || code == Keys.Menu || code == Keys.LWin || code == Keys.RWin || code == Keys.None) return;
            else if (e.Modifiers == Keys.None) return;
            else
            {
                var parts = new List<string>();
                if (e.Control) parts.Add("Ctrl");
                if (e.Alt) parts.Add("Alt");
                if (e.Shift) parts.Add("Shift");
                parts.Add(code.ToString());
                settings.Hotkey = string.Join("+", parts);
            }
            SyncHotkey();
        }

        private void SyncHotkey()
        {
            hotkeyBox.Text = string.IsNullOrEmpty(settings.Hotkey) ? "не задана" : settings.Hotkey;
            string status = widget.RegisterHotkey();
            hotkeyStatus.Text = status == "ok" ? "работает" : status == "busy" ? "занята другой программой" : status == "bad" ? "нужна клавиша с Ctrl, Alt или Shift" : "";
            hotkeyStatus.ForeColor = status == "busy" || status == "bad" ? Palette.Get("Danger") : Palette.Get("Muted");
        }

        // ---------- Page: alerts ----------
        private void BuildAlertsPage(Panel page)
        {
            AddPageTitle(page, "Уведомления", "Выше порога значение краснеет, немного ниже — желтеет. Уведомление приходит из значка в трее, если значение держится выше порога.");
            alertsBox = AddCheck(page, "Предупреждать уведомлением", Pd(72), on => settings.Alerts = on);
            AddCaption(page, "Повторять не чаще, мин", 0, Pd(106), Pd(230));
            alertMinutes = AddNumber(page, Pd(240), Pd(106), Pd(80), 1, 120, value => settings.AlertMinutes = value);
            int y = Pd(152);
            AddCaption(page, "Пороги", 0, y - Pd(4), Pd(200), "Group", "Group");
            y += Pd(28);
            foreach (var def in Catalog.Alerts)
            {
                AddCaption(page, def.Caption, 0, y, Pd(230));
                string key = def.Key;
                thresholdBoxes[key] = AddNumber(page, Pd(240), y, Pd(80), def.Min, def.Max, value => settings.Thresholds[key] = value);
                AddCaption(page, def.Unit, Pd(328), y, Pd(60), "Muted");
                y += Pd(32);
            }
        }

        /// <summary>Puts the current settings into the controls without firing their handlers.</summary>
        private void SyncControls()
        {
            syncing = true;
            try
            {
                darkRadio.Checked = settings.Theme == "Dark";
                lightRadio.Checked = settings.Theme == "Light";
                scaleCombo.SelectedIndex = Array.IndexOf(Catalog.ScaleChoices, settings.Scale);
                opacityBar.Value = settings.Opacity;
                opacityValue.Text = settings.Opacity + " %";
                sparkBox.Checked = settings.Sparklines;
                topMostBox.Checked = settings.TopMost;
                trayBox.Checked = settings.TrayOnClose;
                try { autostartBox.Checked = Autostart.IsEnabled; } catch { }
                snapBox.Checked = settings.Snap;
                gapCombo.SelectedIndex = Catalog.GapChoices.FindIndex(c => c.Key == settings.SnapGap);
                gapCombo.Enabled = settings.Snap;
                clickThroughBox.Checked = settings.ClickThrough;
                screenCombo.Items.Clear();
                var screens = Screen.AllScreens;
                for (int i = 0; i < screens.Length; i++)
                {
                    var b = screens[i].Bounds;
                    screenCombo.Items.Add(string.Format("{0}: {1}×{2}{3}", i + 1, b.Width, b.Height, screens[i].Primary ? " (основной)" : ""));
                }
                screenCombo.SelectedIndex = Array.IndexOf(screens, Screen.FromControl(widget));
                trayCombo.SelectedIndex = Catalog.TrayChoices.FindIndex(c => c.Key == settings.TrayMetric);
                pingBox.Text = settings.PingHost;
                alertsBox.Checked = settings.Alerts;
                alertMinutes.Value = settings.AlertMinutes;
                foreach (var pair in thresholdBoxes) pair.Value.Value = settings.Thresholds[pair.Key];
            }
            finally { syncing = false; }
            SyncHotkey();
            RebuildMetricList();
        }

        /// <summary>Self-check: saves every page (dark) and the behaviour page (light) as pictures.</summary>
        public void SaveSnapshots(string dir)
        {
            StartPosition = FormStartPosition.Manual;
            Location = new Point(-10000, -12000);
            SyncControls();
            Show();
            foreach (var (id, _) in PageTitles)
            {
                SelectPage(id);
                Application.DoEvents();
                WidgetForm.Snapshot(this, Path.Combine(dir, "settings-" + id + ".png"));
            }
            widget.ApplyTheme("Light");
            SelectPage("Behavior");
            Application.DoEvents();
            WidgetForm.Snapshot(this, Path.Combine(dir, "settings-Behavior-Light.png"));
            widget.ApplyTheme("Dark");
            Hide();
        }
    }
}
