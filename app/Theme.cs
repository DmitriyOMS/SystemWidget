using System;
using System.Collections.Generic;
using System.Drawing;
using System.Windows.Forms;

namespace SystemWidget
{
    /// <summary>Colour roles of the two themes; <see cref="Current"/> is the active one.</summary>
    internal static class Palette
    {
        public static readonly Dictionary<string, Dictionary<string, Color>> Themes = new Dictionary<string, Dictionary<string, Color>>
        {
            ["Dark"] = new Dictionary<string, Color>
            {
                ["Back"] = Color.FromArgb(24, 29, 40),
                ["Header"] = Color.FromArgb(18, 22, 31),
                ["Field"] = Color.FromArgb(33, 40, 54),
                ["Hover"] = Color.FromArgb(38, 46, 62),
                ["Line"] = Color.FromArgb(44, 52, 68),
                ["Text"] = Color.FromArgb(231, 237, 246),
                ["Muted"] = Color.FromArgb(140, 154, 176),
                ["Group"] = Color.FromArgb(110, 180, 255),
                ["Accent"] = Color.FromArgb(96, 170, 255),
                ["Warn"] = Color.FromArgb(240, 184, 76),
                ["Danger"] = Color.FromArgb(242, 104, 92),
            },
            ["Light"] = new Dictionary<string, Color>
            {
                ["Back"] = Color.FromArgb(248, 249, 251),
                ["Header"] = Color.FromArgb(234, 237, 243),
                ["Field"] = Color.FromArgb(255, 255, 255),
                ["Hover"] = Color.FromArgb(219, 225, 234),
                ["Line"] = Color.FromArgb(208, 214, 224),
                ["Text"] = Color.FromArgb(27, 32, 42),
                ["Muted"] = Color.FromArgb(88, 100, 120),
                ["Group"] = Color.FromArgb(16, 96, 200),
                ["Accent"] = Color.FromArgb(18, 104, 214),
                ["Warn"] = Color.FromArgb(168, 104, 0),
                ["Danger"] = Color.FromArgb(196, 46, 36),
            },
        };

        public static readonly Color CloseHover = Color.FromArgb(196, 43, 28);
        public static string Name { get; private set; } = "Dark";
        public static Dictionary<string, Color> Current { get; private set; } = Themes["Dark"];

        public static Color Get(string role) => Current[role];

        public static void Use(string name)
        {
            if (!Themes.ContainsKey(name)) name = "Dark";
            Name = name;
            Current = Themes[name];
        }
    }

    /// <summary>The fonts of one scale; widget fonts follow the user scale, settings fonts stay at 100 %.</summary>
    internal sealed class FontSet : IDisposable
    {
        private readonly Dictionary<string, Font> fonts;

        public FontSet(float factor)
        {
            fonts = new Dictionary<string, Font>
            {
                ["Row"] = new Font("Segoe UI", 9.75f * factor),
                ["Title"] = new Font("Segoe UI Semibold", 10f * factor),
                ["Group"] = new Font("Segoe UI Semibold", 9f * factor),
                ["Small"] = new Font("Segoe UI", 8.25f * factor),
                ["Icon"] = new Font("Segoe MDL2 Assets", 10f * factor),
                ["Page"] = new Font("Segoe UI Semibold", 13f * factor),
            };
        }

        public Font this[string key] => fonts[key];

        public void Dispose()
        {
            foreach (var font in fonts.Values) font.Dispose();
        }
    }

    /// <summary>
    /// Every control registers the colour roles and font it uses,
    /// so theme and scale switches repaint everything.
    /// </summary>
    internal sealed class ThemeBinder
    {
        private sealed class Entry
        {
            public Control Control;
            public string Fore, Back, Font;
        }

        private readonly List<Entry> entries = new List<Entry>();

        public T Add<T>(T control, string fore, string back, string font = null) where T : Control
        {
            var entry = new Entry { Control = control, Fore = fore, Back = back, Font = font };
            entries.Add(entry);
            Apply(entry);
            return control;
        }

        public void Clear() => entries.Clear();

        public void ApplyAll()
        {
            foreach (var entry in entries) Apply(entry);
        }

        public void SetFonts(FontSet fonts)
        {
            foreach (var entry in entries)
                if (entry.Font != null) entry.Control.Font = fonts[entry.Font];
        }

        private static void Apply(Entry entry)
        {
            var control = entry.Control;
            if (entry.Fore != null) control.ForeColor = Palette.Get(entry.Fore);
            if (entry.Back != null) control.BackColor = Palette.Get(entry.Back);
            if (control is ButtonBase button && button.FlatStyle == FlatStyle.Flat)
            {
                button.FlatAppearance.MouseOverBackColor = Palette.Get("Hover");
                if (control is Button)
                {
                    button.FlatAppearance.BorderColor = Palette.Get("Accent");
                }
                else
                {
                    button.FlatAppearance.BorderColor = Palette.Get("Muted");
                    button.FlatAppearance.CheckedBackColor = Palette.Get("Back");
                }
            }
        }
    }

    /// <summary>
    /// Label that can switch to greyscale anti-aliasing: ClearType looks right on a screen,
    /// but in saved pictures (self-check snapshots) its sub-pixel edges show up as coloured glyphs.
    /// </summary>
    internal sealed class WidgetLabel : Label
    {
        public static bool Greyscale;

        protected override void OnPaint(PaintEventArgs e)
        {
            if (Greyscale) e.Graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
            base.OnPaint(e);
        }
    }

    internal static class Ui
    {
        public static Label Text(Control parent, string text, Font font, ContentAlignment align = ContentAlignment.MiddleLeft)
        {
            var label = new WidgetLabel
            {
                Text = text,
                Font = font,
                BackColor = Color.Transparent,
                TextAlign = align,
                AutoSize = false,
                AutoEllipsis = true,
                UseMnemonic = false,
            };
            parent.Controls.Add(label);
            return label;
        }

        /// <summary>A flat icon button in a window header (settings, close).</summary>
        public static Label HeaderButton(Control parent, char glyph, bool isClose, Font font, ToolTip tip, string hint)
        {
            var button = Text(parent, glyph.ToString(), font, ContentAlignment.MiddleCenter);
            button.AutoEllipsis = false;
            button.Cursor = Cursors.Hand;
            button.ForeColor = Palette.Get("Muted");
            button.MouseEnter += (s, e) =>
            {
                button.BackColor = isClose ? Palette.CloseHover : Palette.Get("Hover");
                button.ForeColor = isClose ? Color.White : Palette.Get("Text");
            };
            button.MouseLeave += (s, e) =>
            {
                button.BackColor = Color.Transparent;
                button.ForeColor = Palette.Get("Muted");
            };
            tip.SetToolTip(button, hint);
            return button;
        }

        public static void SetDoubleBuffered(Control control)
        {
            typeof(Control).GetProperty("DoubleBuffered", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)
                ?.SetValue(control, true, null);
        }

        public static System.Drawing.Drawing2D.GraphicsPath RoundedRect(float x, float y, float w, float h, float r)
        {
            var path = new System.Drawing.Drawing2D.GraphicsPath();
            float d = 2 * r;
            path.AddArc(x, y, d, d, 180, 90);
            path.AddArc(x + w - d, y, d, d, 270, 90);
            path.AddArc(x + w - d, y + h - d, d, d, 0, 90);
            path.AddArc(x, y + h - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        public static void PaintBorder(Control window, PaintEventArgs e)
        {
            using (var pen = new Pen(Palette.Get("Line")))
                e.Graphics.DrawRectangle(pen, 0, 0, window.ClientSize.Width - 1, window.ClientSize.Height - 1);
        }
    }
}
