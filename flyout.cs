// Teleprompter flyout for tray.ps1: a borderless, always-on-top panel above the tray icon that
// shows the round live (state, mic level, silence countdown, transcript, phrase chips).
// It draws everything itself (custom-painted, double-buffered), and has no state of its own
// beyond what SetState hands it. tray.ps1 compiles this file once to vendor\ and reuses the DLL.
// C# 5 only: Windows PowerShell 5.1's Add-Type can't compile newer syntax.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class VoiceFlyout : Form
{
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

    // Call once, before any window or icon is created.
    public static float MakeDpiAware()
    {
        try { SetProcessDPIAware(); } catch { }
        using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) { return g.DpiX / 96f; }
    }

    readonly float s;
    string kind = "idle", text = "", last = "", phrase = "";
    double left = -1, max = 0;
    readonly List<float> levels = new List<float>();
    public bool AutoShown;
    public DateTime HiddenAt = DateTime.MinValue;   // so the click that hides it (focus moves to the tray) does not reopen it

    public VoiceFlyout(float scale)
    {
        s = scale;
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.FromArgb(43, 43, 43);
        DoubleBuffered = true;
        KeyPreview = true;
        Text = "Voice loop";
        ClientSize = new Size(S(400), S(332));
        for (int i = 0; i < 40; i++) levels.Add(0f);
        KeyDown += delegate(object o, KeyEventArgs e) { if (e.KeyCode == Keys.Escape) Hide(); };
        Deactivate += delegate { if (!AutoShown) Hide(); };
        MouseUp += delegate(object o, MouseEventArgs e) { if (e.Button == MouseButtons.Left) Hide(); };
        VisibleChanged += delegate { if (!Visible) HiddenAt = DateTime.Now; };
    }

    int S(float v) { return (int)Math.Round(v * s); }
    float F(float v) { return v * s; }

    // Never steal focus when it pops up by itself mid-round.
    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams
    {
        get
        {
            CreateParams cp = base.CreateParams;
            cp.ClassStyle |= 0x20000;   // CS_DROPSHADOW
            cp.ExStyle |= 0x80;         // WS_EX_TOOLWINDOW: no taskbar button, no Alt+Tab entry
            return cp;
        }
    }
    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        int round = 2;   // DWMWA_WINDOW_CORNER_PREFERENCE = DWMWCP_ROUND (Windows 11; ignored elsewhere)
        try { DwmSetWindowAttribute(Handle, 33, ref round, 4); } catch { }
    }

    void PlaceNearTray()
    {
        Rectangle wa = Screen.PrimaryScreen.WorkingArea;
        Location = new Point(wa.Right - Width - S(12), wa.Bottom - Height - S(12));
    }
    public void ShowAuto() { AutoShown = true; PlaceNearTray(); Show(); }
    public void ShowManual() { AutoShown = false; PlaceNearTray(); Show(); Activate(); }

    public void SetState(string k, double lvl, double lft, double mx, string txt, string lst, string phr)
    {
        kind = k ?? "idle"; left = lft; max = mx;
        text = txt ?? ""; last = lst ?? ""; phrase = (phr ?? "").ToLowerInvariant();
        bool live = kind == "listening" || kind == "holding";
        levels.Add(live ? (float)Math.Min(1, Math.Max(0, lvl)) : 0f);
        if (levels.Count > 40) levels.RemoveAt(0);
        if (Visible) Invalidate();
    }

    static Color Hex(string h) { return ColorTranslator.FromHtml(h); }
    Color Accent()
    {
        switch (kind)
        {
            case "listening": case "transcribing": return Hex("#4CC2FF");
            case "holding": return Hex("#FFB02E");
            case "sent": return Hex("#6CCB5F");
            case "off": return Hex("#FF8A80");
            case "speaking": case "closing": return Hex("#F3F3F3");
            default: return Hex("#9A9A9A");
        }
    }
    string Status()
    {
        switch (kind)
        {
            case "listening": return "Listening";
            case "holding": return "Holding \u00b7 take your time";
            case "transcribing": return "Mic closed \u00b7 transcribing";
            case "sent": return "Sent to Claude";
            case "discarded": return "Nothing sent";
            case "speaking": return "Reading Claude's reply";
            case "closing": return "Reading reply \u00b7 mic stays shut";
            case "off": return "Mic off";
            default: return "Ready";
        }
    }

    static GraphicsPath Rounded(RectangleF r, float rad)
    {
        GraphicsPath p = new GraphicsPath();
        float d = rad * 2;
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
        Color accent = Accent();
        Color dim = Hex("#B8B8B8"), white = Hex("#F3F3F3"), grey = Hex("#8F8F8F"), track = Hex("#3D3D3D");
        float pad = F(16), w = ClientSize.Width - 2 * pad;

        using (Pen border = new Pen(Hex("#3D3D3D"))) g.DrawRectangle(border, 0, 0, ClientSize.Width - 1, ClientSize.Height - 1);

        // Header: state disc with a mic, title, status line.
        using (SolidBrush b = new SolidBrush(accent)) g.FillEllipse(b, pad, F(16), F(28), F(28));
        using (Pen mp = new Pen(Hex("#10202A"), F(1.6f)))
        using (SolidBrush mb = new SolidBrush(Hex("#10202A")))
        {
            float cx = pad + F(14), cy = F(30);
            g.FillPath(mb, Rounded(new RectangleF(cx - F(3), cy - F(8), F(6), F(10)), F(3)));
            g.DrawArc(mp, cx - F(6), cy - F(3), F(12), F(9), 0, 180);
            g.DrawLine(mp, cx, cy + F(6), cx, cy + F(9));
        }
        using (Font title = new Font("Segoe UI Semibold", 11f))
        using (Font small = new Font("Segoe UI", 9f))
        using (SolidBrush wb = new SolidBrush(white))
        using (SolidBrush db = new SolidBrush(dim))
        {
            g.DrawString("Voice loop", title, wb, pad + F(38), F(12));
            g.DrawString(Status(), small, db, pad + F(38), F(32));
            using (SolidBrush hb = new SolidBrush(grey))
            using (StringFormat right = new StringFormat { Alignment = StringAlignment.Far })
                g.DrawString("Esc to close", small, hb, new RectangleF(pad, F(22), w, F(20)), right);
        }

        // Level meter: the last ~6 s, newest on the right.
        float barTop = F(60), barH = F(32), gap = F(3);
        float bw = (w - gap * (levels.Count - 1)) / levels.Count;
        for (int i = 0; i < levels.Count; i++)
        {
            float h = Math.Max(F(3), levels[i] * barH);
            using (SolidBrush b = new SolidBrush(levels[i] > 0.02f ? accent : Hex("#4A4A4A")))
                g.FillPath(b, Rounded(new RectangleF(pad + i * (bw + gap), barTop + barH - h, bw, h), Math.Min(bw, h) / 2.5f));
        }

        // Silence countdown.
        string countLabel, countRight = "";
        float pct = 0;
        if ((kind == "listening" || kind == "holding") && left >= 0 && max > 0)
        {
            countLabel = kind == "holding" ? "Holding: closes after " + max.ToString("0") + " s of quiet" : "Mic closes after " + max.ToString("0") + " s of quiet";
            countRight = left.ToString("0.0") + " s";
            pct = (float)Math.Min(1, left / max);
        }
        else if (kind == "transcribing") { countLabel = "Turning the recording into text"; pct = 1; }
        else if (kind == "sent" || kind == "discarded") countLabel = "Round finished";
        else countLabel = "The mic opens after Claude's spoken reply";
        using (Font small = new Font("Segoe UI", 9f))
        using (SolidBrush cb = new SolidBrush(Hex("#C8C8C8")))
        using (StringFormat right = new StringFormat { Alignment = StringAlignment.Far })
        {
            g.DrawString(countLabel, small, cb, pad - F(2), F(100));
            g.DrawString(countRight, small, cb, new RectangleF(pad, F(100), w, F(18)), right);
        }
        using (SolidBrush tb = new SolidBrush(track)) g.FillPath(tb, Rounded(new RectangleF(pad, F(122), w, F(4)), F(2)));
        if (pct > 0) using (SolidBrush ab = new SolidBrush(accent)) g.FillPath(ab, Rounded(new RectangleF(pad, F(122), Math.Max(F(4), w * pct), F(4)), F(2)));

        // Teleprompter: newest words at the bottom, older text scrolls off the top.
        RectangleF box = new RectangleF(pad, F(138), w, F(142));
        using (SolidBrush bb = new SolidBrush(Hex("#1C1C1C"))) g.FillPath(bb, Rounded(box, F(6)));
        using (Pen bp = new Pen(Hex("#383838"))) g.DrawPath(bp, Rounded(box, F(6)));
        string label, earlier = text, current = last;
        switch (kind)
        {
            case "transcribing": label = "FINISHING"; break;
            case "sent": label = "SENT TO CLAUDE"; earlier = ""; current = text; break;
            case "discarded": label = "DISCARDED"; earlier = ""; current = text; break;
            case "listening": case "holding": label = "LIVE TRANSCRIPT"; break;
            default: label = "TRANSCRIPT"; earlier = ""; current = ""; break;
        }
        bool empty = string.IsNullOrEmpty(earlier) && string.IsNullOrEmpty(current);
        if (empty && (kind == "listening" || kind == "holding")) current = "Your words appear here at each pause\u2026";
        else if (empty && kind != "sent" && kind != "discarded") { earlier = "Your words appear here while you talk."; }
        using (Font lf = new Font("Segoe UI Semibold", 7.5f))
        using (SolidBrush lb = new SolidBrush(Hex("#9A9A9A")))
            g.DrawString(label, lf, lb, box.X + F(12), box.Y + F(8));
        RectangleF textArea = new RectangleF(box.X + F(12), box.Y + F(28), box.Width - F(24), box.Height - F(38));
        Region oldClip = g.Clip;
        g.SetClip(textArea);
        bool strike = kind == "discarded";
        using (Font cf = new Font("Segoe UI Semibold", 12.5f, strike ? FontStyle.Strikeout : FontStyle.Regular))
        using (Font ef = new Font("Segoe UI", 10.5f))
        using (SolidBrush cb = new SolidBrush(strike || empty ? grey : white))
        using (SolidBrush eb = new SolidBrush(grey))
        using (StringFormat bottom = new StringFormat { LineAlignment = StringAlignment.Far })
        {
            float curH = string.IsNullOrEmpty(current) ? 0 : g.MeasureString(current, cf, (int)textArea.Width).Height;
            float curTop = textArea.Bottom - curH;
            if (curH > 0) g.DrawString(current, cf, cb, new RectangleF(textArea.X, Math.Max(textArea.Y - 2000, curTop), textArea.Width, curH), bottom);
            if (!string.IsNullOrEmpty(earlier))
            {
                float eBottom = curH > 0 ? curTop - F(2) : textArea.Bottom;
                g.DrawString(earlier, ef, eb, new RectangleF(textArea.X, eBottom - 2000, textArea.Width, 2000), bottom);
            }
        }
        g.Clip = oldClip;

        // Phrase chips: the one heard (or holding) lights up.
        string[] chips = { "send it", "hold on", "never mind", "all done" };
        string lit = kind == "holding" ? "hold on" : phrase;
        if (lit == "nevermind") lit = "never mind";
        if (lit == "i'm done" || lit == "we're done" || lit == "done for now" || lit == "that's all" || lit == "that is all") lit = "all done";
        float x = pad, y = F(292);
        using (Font chipFont = new Font("Segoe UI", 8.5f))
        {
            foreach (string c in chips)
            {
                string t = "\u201c" + c + "\u201d";
                SizeF sz = g.MeasureString(t, chipFont);
                RectangleF r = new RectangleF(x, y, sz.Width + F(14), F(24));
                bool on = c == lit;
                using (GraphicsPath p = Rounded(r, F(12)))
                {
                    if (on) using (SolidBrush fb = new SolidBrush(accent)) g.FillPath(fb, p);
                    else using (Pen op = new Pen(Hex("#444444"))) g.DrawPath(op, p);
                }
                using (SolidBrush tb2 = new SolidBrush(on ? Hex("#10202A") : Hex("#C8C8C8")))
                using (StringFormat center = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
                    g.DrawString(t, chipFont, tb2, r, center);
                x += r.Width + F(6);
            }
        }
    }

    // For checking the drawing without a live round: paints the current state into a PNG.
    public void SavePng(string path)
    {
        using (Bitmap bmp = new Bitmap(ClientSize.Width, ClientSize.Height))
        {
            using (Graphics g = Graphics.FromImage(bmp)) { g.Clear(BackColor); OnPaint(new PaintEventArgs(g, ClientRectangle)); }
            bmp.Save(path, System.Drawing.Imaging.ImageFormat.Png);
        }
    }
}
