using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

internal sealed class FluentButton : Button
{
    private bool primary;
    private bool pointerInside;
    private bool mouseDown;
    private bool spaceDown;

    public FluentButton()
    {
        SetStyle(ControlStyles.SupportsTransparentBackColor | ControlStyles.ResizeRedraw, true);
        DoubleBuffered = true;
        BackColor = Color.Transparent;
    }

    public bool Primary
    {
        get { return primary; }
        set
        {
            if (primary == value) return;
            primary = value;
            Invalidate();
        }
    }

    protected override void OnPaint(PaintEventArgs args)
    {
        if (Width < 2 || Height < 2) return;

        Graphics graphics = args.Graphics;
        bool highContrast = SystemInformation.HighContrast;
        bool pressed = Enabled && (spaceDown || mouseDown && pointerInside);
        bool hovered = Enabled && pointerInside;
        bool focused = Enabled && Focused && ShowFocusCues;

        Color background;
        Color foreground;
        Color border;
        Color bottomEdge;
        if (highContrast)
        {
            bool highlighted = Enabled && (Primary || pressed || hovered);
            background = highlighted ? SystemColors.Highlight : SystemColors.ButtonFace;
            foreground = !Enabled ? SystemColors.GrayText : highlighted ? SystemColors.HighlightText : SystemColors.ControlText;
            border = highlighted ? SystemColors.HighlightText : foreground;
            bottomEdge = border;
        }
        else if (!Enabled)
        {
            background = Color.FromArgb(239, 239, 239);
            foreground = Color.FromArgb(104, 104, 104);
            border = Color.FromArgb(221, 221, 221);
            bottomEdge = border;
        }
        else if (Primary)
        {
            background = pressed ? Color.FromArgb(0, 83, 155) : hovered ? Color.FromArgb(0, 94, 175) : FluentPaint.Accent;
            foreground = Color.White;
            border = background;
            bottomEdge = Color.FromArgb(0, 75, 140);
        }
        else
        {
            background = pressed ? Color.FromArgb(237, 237, 237) : hovered ? Color.FromArgb(247, 247, 247) : Color.White;
            foreground = Color.FromArgb(26, 26, 26);
            border = IsDefault ? FluentPaint.Accent : Color.FromArgb(212, 212, 212);
            bottomEdge = IsDefault ? border : Color.FromArgb(186, 186, 186);
        }

        float scale = DeviceDpi / 96f;
        float stroke = Math.Min(Math.Min(Width, Height) - 1, Math.Max(1f, (float)Math.Round(scale)));
        float inset = stroke / 2f;
        var face = new RectangleF(inset, inset, Width - stroke, Height - stroke);
        float radius = 5f * scale;
        SmoothingMode smoothing = graphics.SmoothingMode;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;

        using (GraphicsPath path = FluentPaint.RoundedRectangle(face, radius))
        using (var fill = new SolidBrush(background))
        using (var outline = new Pen(border, stroke))
        using (var edge = new Pen(bottomEdge, stroke))
        {
            graphics.FillPath(fill, path);
            graphics.DrawPath(outline, path);
            float corner = Math.Min(radius, Math.Min(face.Width, face.Height) / 2f);
            graphics.DrawLine(edge, face.Left + corner, face.Bottom, face.Right - corner, face.Bottom);
        }

        if (focused && face.Width > 6f * scale && face.Height > 6f * scale)
        {
            face.Inflate(-3f * scale, -3f * scale);
            using (GraphicsPath focusRing = FluentPaint.RoundedRectangle(face, 2f * scale))
            using (var pen = new Pen(Primary || highContrast ? foreground : FluentPaint.Accent, 2f * stroke))
                graphics.DrawPath(pen, focusRing);
        }

        graphics.SmoothingMode = smoothing;
        var textBounds = new Rectangle(Padding.Left, Padding.Top, Width - Padding.Horizontal, Height - Padding.Vertical);
        if (textBounds.Width <= 0 || textBounds.Height <= 0) return;
        TextFormatFlags flags = TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter |
            TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis |
            TextFormatFlags.PreserveGraphicsClipping | TextFormatFlags.PreserveGraphicsTranslateTransform;
        if (!UseMnemonic) flags |= TextFormatFlags.NoPrefix;
        else if (!ShowKeyboardCues) flags |= TextFormatFlags.HidePrefix;
        if (RightToLeft == RightToLeft.Yes) flags |= TextFormatFlags.RightToLeft;
        TextRenderer.DrawText(graphics, Text, Font, textBounds, foreground, flags);
    }

    protected override void OnMouseEnter(EventArgs args)
    {
        base.OnMouseEnter(args);
        SetPointerInside(true);
    }

    protected override void OnMouseMove(MouseEventArgs args)
    {
        base.OnMouseMove(args);
        SetPointerInside(ClientRectangle.Contains(args.Location));
    }

    protected override void OnMouseLeave(EventArgs args)
    {
        base.OnMouseLeave(args);
        SetPointerInside(false);
    }

    private void SetPointerInside(bool inside)
    {
        if (pointerInside == inside) return;
        pointerInside = inside;
        Invalidate();
    }

    protected override void OnMouseDown(MouseEventArgs args)
    {
        base.OnMouseDown(args);
        if (args.Button != MouseButtons.Left) return;
        pointerInside = ClientRectangle.Contains(args.Location);
        mouseDown = true;
        Invalidate();
    }

    protected override void OnMouseUp(MouseEventArgs args)
    {
        base.OnMouseUp(args);
        if (args.Button != MouseButtons.Left) return;
        mouseDown = false;
        Invalidate();
    }

    protected override void OnMouseCaptureChanged(EventArgs args)
    {
        base.OnMouseCaptureChanged(args);
        if (Capture || !mouseDown) return;
        mouseDown = false;
        Invalidate();
    }

    protected override void OnKeyDown(KeyEventArgs args)
    {
        base.OnKeyDown(args);
        if (args.KeyData != Keys.Space || spaceDown) return;
        spaceDown = true;
        Invalidate();
    }

    protected override void OnKeyUp(KeyEventArgs args)
    {
        base.OnKeyUp(args);
        if (args.KeyCode != Keys.Space || !spaceDown) return;
        spaceDown = false;
        Invalidate();
    }

    protected override void OnLostFocus(EventArgs args)
    {
        base.OnLostFocus(args);
        spaceDown = false;
        Invalidate();
    }

    protected override void OnEnabledChanged(EventArgs args)
    {
        base.OnEnabledChanged(args);
        if (!Enabled)
        {
            pointerInside = false;
            mouseDown = false;
            spaceDown = false;
        }
        Invalidate();
    }
}

internal sealed class FluentProgress : ProgressBar
{
    // WinForms sends these messages from the inherited, non-virtual property setters.
    private const int SetPosition = 0x0402;
    private const int SetRange = 0x0406;
    private const int SetMarquee = 0x040a;
    private const int MarqueeSteps = 56;
    private readonly Timer marqueeTimer;
    private int marqueeStep;

    public FluentProgress()
    {
        marqueeTimer = new Timer();
        marqueeTimer.Tick += delegate
        {
            marqueeStep = (marqueeStep + 1) % MarqueeSteps;
            Invalidate();
        };
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
        SetStyle(ControlStyles.Opaque, false);
        BackColor = Color.Transparent;
    }

    protected override void OnHandleCreated(EventArgs args)
    {
        base.OnHandleCreated(args);
        UpdateMarquee();
    }

    protected override void OnHandleDestroyed(EventArgs args)
    {
        marqueeTimer.Stop();
        base.OnHandleDestroyed(args);
    }

    protected override void OnVisibleChanged(EventArgs args)
    {
        base.OnVisibleChanged(args);
        UpdateMarquee();
    }

    protected override void WndProc(ref Message message)
    {
        if (message.Msg == SetMarquee)
        {
            // The native HWND still owns its range and accessibility. Our timer owns the painting.
            message.WParam = IntPtr.Zero;
            base.WndProc(ref message);
            UpdateMarquee();
            Invalidate();
            return;
        }

        base.WndProc(ref message);
        if (message.Msg == SetPosition || message.Msg == SetRange) Invalidate();
    }

    private void UpdateMarquee()
    {
        if (IsHandleCreated && Visible && Style == ProgressBarStyle.Marquee && MarqueeAnimationSpeed > 0)
        {
            marqueeTimer.Interval = MarqueeAnimationSpeed;
            marqueeTimer.Start();
        }
        else
        {
            marqueeTimer.Stop();
            marqueeStep = 0;
        }
    }

    protected override void OnPaint(PaintEventArgs args)
    {
        if (Width <= 0 || Height <= 0) return;

        int height = Math.Min(Height, Math.Max(1, (int)Math.Round(5f * DeviceDpi / 96f)));
        var track = new RectangleF(0, (Height - height) / 2, Width, height);
        float segmentLeft = 0;
        float segmentRight;
        if (Style == ProgressBarStyle.Marquee)
        {
            float segmentWidth = Width * 0.28f;
            segmentLeft = track.Width * marqueeStep / MarqueeSteps;
            segmentRight = Math.Min(Width, segmentLeft + segmentWidth);
        }
        else
        {
            double fraction = Maximum == Minimum ? 1 : (Value - Minimum) / (double)(Maximum - Minimum);
            segmentRight = (float)Math.Round(Width * fraction);
        }

        bool highContrast = SystemInformation.HighContrast;
        Color trackColor = highContrast ? SystemColors.ButtonFace : Color.FromArgb(224, 224, 224);
        Color fillColor = highContrast ? SystemColors.Highlight : FluentPaint.Accent;
        Graphics graphics = args.Graphics;
        SmoothingMode smoothing = graphics.SmoothingMode;
        PixelOffsetMode pixelOffset = graphics.PixelOffsetMode;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.PixelOffsetMode = PixelOffsetMode.Half;
        using (GraphicsPath rail = FluentPaint.RoundedRectangle(track, height / 2f))
        using (var brush = new SolidBrush(trackColor))
        {
            graphics.FillPath(brush, rail);
            if (highContrast)
            {
                using (var pen = new Pen(SystemColors.ControlText)) graphics.DrawPath(pen, rail);
            }
        }

        if (segmentRight > segmentLeft)
        {
            var segment = new RectangleF(segmentLeft, track.Top, segmentRight - segmentLeft, track.Height);
            using (GraphicsPath fill = FluentPaint.RoundedRectangle(segment, height / 2f))
            using (var brush = new SolidBrush(fillColor))
                graphics.FillPath(brush, fill);
        }
        graphics.SmoothingMode = smoothing;
        graphics.PixelOffsetMode = pixelOffset;
        base.OnPaint(args);
    }

    protected override void Dispose(bool disposing)
    {
        base.Dispose(disposing);
        if (disposing) marqueeTimer.Dispose();
    }
}

internal static class FluentPaint
{
    internal static readonly Color Accent = Color.FromArgb(0, 103, 192);

    internal static GraphicsPath RoundedRectangle(RectangleF bounds, float radius)
    {
        float diameter = Math.Min(radius * 2f, Math.Min(bounds.Width, bounds.Height));
        var path = new GraphicsPath();
        path.AddArc(bounds.Left, bounds.Top, diameter, diameter, 180, 90);
        path.AddArc(bounds.Right - diameter, bounds.Top, diameter, diameter, 270, 90);
        path.AddArc(bounds.Right - diameter, bounds.Bottom - diameter, diameter, diameter, 0, 90);
        path.AddArc(bounds.Left, bounds.Bottom - diameter, diameter, diameter, 90, 90);
        path.CloseFigure();
        return path;
    }
}
