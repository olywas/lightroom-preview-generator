using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;

// The same title bar and accessible window commands are used by setup and the updater.
internal partial class UpdateWindow
{
    private const int WmNcHitTest = 0x84;
    private const int HtCaption = 2;
    private const int DwmCornerPreference = 33;
    private const int DwmRound = 2;
    private Button titleClose;
    private Button titleMinimize;
    private readonly Color surface = SystemInformation.HighContrast ? SystemColors.Window : Color.FromArgb(249,249,249);
    private readonly Color line = SystemInformation.HighContrast ? SystemColors.WindowText : Color.FromArgb(224,224,224);
    private readonly Color fieldColor = SystemInformation.HighContrast ? SystemColors.Window : Color.White;

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr handle, int attribute, ref int value, int size);

    protected override CreateParams CreateParams
    {
        get
        {
            var parameters = base.CreateParams;
            // Request WS_SYSMENU and WS_MINIMIZEBOX for the native window commands.
            parameters.Style |= 0x00080000 | 0x00020000;
            return parameters;
        }
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        int preference = DwmRound;
        // A Windows version without support for this attribute will keep its normal corners.
        try { DwmSetWindowAttribute(Handle, DwmCornerPreference, ref preference, sizeof(int)); }
        catch (DllNotFoundException) { }
        catch (EntryPointNotFoundException) { }
    }

    protected override void WndProc(ref Message message)
    {
        if (message.Msg == WmNcHitTest && titleMinimize != null && titleMinimize.IsHandleCreated)
        {
            int packed = unchecked((int)message.LParam.ToInt64());
            var pt = PointToClient(new Point(unchecked((short)packed), unchecked((short)(packed >> 16))));
            if (pt.Y >= 0 && pt.Y < titleMinimize.Bottom && pt.X >= 0 && pt.X < titleMinimize.Left)
            {
                message.Result = (IntPtr)HtCaption;
                return;
            }
        }
        base.WndProc(ref message);
    }

    private void AddCaption()
    {
        titleClose = new CaptionButton("titleClose", Local("Zamknij", "Close"), true);
        titleMinimize = new CaptionButton("titleMinimize", Local("Minimalizuj", "Minimize"), false);
        titleClose.Click += delegate { Close(); };
        titleMinimize.Click += delegate { WindowState = FormWindowState.Minimized; };
        Controls.Add(titleClose);
        Controls.Add(titleMinimize);
        AlignCaption();
    }

    private void AlignCaption()
    {
        if (titleClose == null || titleMinimize == null) return;
        titleClose.Location = new Point(ClientSize.Width - titleClose.Width - 1, 1);
        titleMinimize.Location = new Point(titleClose.Left - titleMinimize.Width, 1);
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        AlignCaption();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        if (titleMinimize == null || ClientSize.Width <= 1 || ClientSize.Height <= 1) return;
        float unit = titleMinimize.Height / 36f;
        int inset = (int)Math.Round(16 * unit);
        int iconSize = (int)Math.Round(16 * unit);
        if (executableIcon != null)
        {
            e.Graphics.DrawIcon(executableIcon, new Rectangle(inset, (titleMinimize.Height-iconSize)/2+1, iconSize, iconSize));
            inset += iconSize + (int)(8 * unit);
        }
        TextRenderer.DrawText(e.Graphics, Text, captionFont,
            new Rectangle(inset, 1, Math.Max(1, titleMinimize.Left - inset), titleMinimize.Height), ForeColor,
            TextFormatFlags.NoPadding | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine);
        using (var border = new Pen(SystemInformation.HighContrast ? ForeColor : Color.FromArgb(192,192,192)))
            e.Graphics.DrawRectangle(border, 0, 0, ClientSize.Width-1, ClientSize.Height-1);
    }

    private sealed class CaptionButton : Button
    {
        private readonly bool closeAction;
        private bool hot;
        internal CaptionButton(string name, string command, bool closes)
        {
            Name = name;
            AccessibleName = command;
            closeAction = closes;
            Size = new Size(46, 36);
            Margin = Padding.Empty;
            TabStop = true;
            DoubleBuffered = true;
        }

        protected override void OnMouseEnter(EventArgs e) { base.OnMouseEnter(e); hot = true; Invalidate(); }
        protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); hot = false; Invalidate(); }
        protected override void OnPaint(PaintEventArgs e)
        {
            var hc = SystemInformation.HighContrast;
            var over = closeAction ? Color.FromArgb(196,43,28) : Color.FromArgb(230,230,230);
            var active = hot && Enabled;
            e.Graphics.Clear(active ? (hc ? SystemColors.Highlight : over) : Parent.BackColor);
            if (Focused && ShowFocusCues)
                ControlPaint.DrawFocusRectangle(e.Graphics, Rectangle.Inflate(ClientRectangle, -3, -3));
            Color ink = !Enabled ? SystemColors.GrayText : active && hc ? SystemColors.HighlightText :
                active && closeAction ? Color.White : Parent.ForeColor;
            float unit = Height / 36f;
            int center = Width/2, mid = Height/2, size = (int)Math.Round(5 * unit);
            using (var pen = new Pen(ink, Math.Max(1,unit)))
            {
                if (closeAction)
                {
                    e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
                    e.Graphics.DrawLine(pen, center-size, mid-size, center+size, mid+size);
                    e.Graphics.DrawLine(pen, center+size, mid-size, center-size, mid+size);
                }
                else e.Graphics.DrawLine(pen, center-size, mid, center+size, mid);
            }
        }
    }

    private sealed class InputFrame : TableLayoutPanel
    {
        private readonly TextBox field;
        internal InputFrame(TextBox input, Color background)
        {
            field = input;
            BackColor = background;
            Margin = Padding.Empty;
            Padding = new Padding(11,7,11,8);
            AutoSize = true;
            AutoSizeMode = AutoSizeMode.GrowAndShrink;
            Dock = DockStyle.Fill;
            ColumnCount = 1;
            ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
            field.BackColor = background;
            field.BorderStyle = BorderStyle.None;
            field.Margin = Padding.Empty;
            field.GotFocus += delegate { Invalidate(); };
            field.LostFocus += delegate { Invalidate(); };
            Controls.Add(input);
            SetStyle(ControlStyles.ResizeRedraw, true);
            DoubleBuffered = true;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            if (Width < 4 || Height < 4) return;
            bool high = SystemInformation.HighContrast;
            Color edge = high ? SystemColors.WindowText : Color.FromArgb(209,209,209);
            var g = e.Graphics;
            float scale = g.DpiX / 96f;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var outline = FluentPaint.RoundedRectangle(new RectangleF(.5f,.5f,Width-1,Height-1),5*scale))
            using (var pen = new Pen(edge))
            {
                g.DrawPath(pen,outline);
                if (!field.ReadOnly || field.Focused)
                {
                    pen.Color = field.Focused ? (high ? SystemColors.Highlight : FluentPaint.Accent)
                        : high ? SystemColors.WindowText : Color.FromArgb(138,138,138);
                    pen.Width = field.Focused ? 2*scale : 1;
                    g.DrawLine(pen,4*scale,Height-pen.Width/2,Width-4*scale,Height-pen.Width/2);
                }
            }
        }
    }

    // Scalable photo symbol for this plug-in. Keep the executable's icon in the taskbar.
    private sealed class PhotoSymbol : Control
    {
        private string state;
        internal void ShowState(string value) { if (state != value) { state = value; Invalidate(); } }
        internal PhotoSymbol()
        {
            Name = "symbol";
            Size = new Size(64,64);
            Anchor = AnchorStyles.Left;
            Margin = new Padding(0,0,17,0);
            DoubleBuffered = true;
            AccessibleRole = AccessibleRole.Graphic;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            float scale = Math.Min(Width, Height)/64f;
            g.ScaleTransform(scale,scale);
            bool hc = SystemInformation.HighContrast;
            Color ink = hc ? SystemColors.WindowText : Color.White;
            var saved = g.Save();
            g.TranslateTransform(28,28);
            g.RotateTransform(-11);
            using (var reel = FluentPaint.RoundedRectangle(new RectangleF(-24,-21,48,39),6))
            using (var brush = new LinearGradientBrush(new Point(0,-21),new Point(0,18),Color.FromArgb(128,204,255),Color.FromArgb(0,97,187)))
            using (var outline = new Pen(ink,1.3f))
            {
                if (!hc) g.FillPath(brush,reel);
                g.DrawPath(outline,reel);
            }
            g.Restore(saved);
            using (var frame = FluentPaint.RoundedRectangle(new RectangleF(7,14,49,39),6))
            using (var sky = new LinearGradientBrush(new Point(7,14),new Point(36,54),Color.FromArgb(34,174,255),Color.FromArgb(0,83,182)))
            using (var outline = new Pen(ink,1.5f))
            {
                if (!hc) g.FillPath(sky,frame); else g.FillPath(SystemBrushes.Window,frame);
                g.DrawPath(outline,frame);
                using (var light = new SolidBrush(ink))
                {
                    g.FillEllipse(light,16,21,7,7);
                    g.FillPolygon(light,new PointF[]{new PointF(13,45),new PointF(24,33),new PointF(30,39),new PointF(40,26),new PointF(51,41),new PointF(51,46),new PointF(13,46)});
                }
            }
            Color badge = state == "done" ? Color.FromArgb(15,123,15) : state == "error" ? Color.FromArgb(190,36,45) :
                state == "waiting" ? Color.FromArgb(155,85,0) : Color.FromArgb(0,68,156);
            using (var disk = new SolidBrush(hc ? SystemColors.Window : badge))
            using (var mark = new Pen(ink,2.1f))
            {
                mark.StartCap = mark.EndCap = LineCap.Round;
                mark.LineJoin = LineJoin.Round;
                g.FillEllipse(disk,37,36,25,25);
                g.DrawEllipse(mark,37,36,25,25);
                if (state == "done") g.DrawLines(mark,new []{new Point(44,49),new Point(48,53),new Point(55,45)});
                else if (state == "waiting") g.DrawLines(mark,new []{new Point(49,42),new Point(49,49),new Point(53,51)});
                else if (state == "error")
                {
                    g.DrawLine(mark,49,42,49,50);
                    g.DrawLine(mark,49,54,49,54.3f);
                }
                else
                {
                    g.DrawLine(mark,49,42,49,54);
                    g.DrawLines(mark,new []{new Point(44,49),new Point(49,54),new Point(54,49)});
                }
            }
        }
    }
}
