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

    // ---- Words on screen, and what changed ----
    // Each status gives committed text (final, white) and a tentative preview of what you're
    // saying now (blue-grey). Whisper revises both as it hears more, so each new set of words is
    // aligned with the last one (longest common subsequence on lower-case words without
    // punctuation). Words that replaced or were slipped in between existing ones are corrections:
    // they flash in the accent colour and fade back. Words added at the end are just new.
    class Word { public string W; public string N; public bool Tentative; public DateTime Changed = DateTime.MinValue; }
    List<Word> words = new List<Word>();
    string wordsKey = "";
    const double FadeSeconds = 1.6;

    static string Norm(string w)
    {
        System.Text.StringBuilder b = new System.Text.StringBuilder();
        foreach (char c in w.ToLowerInvariant()) if (char.IsLetterOrDigit(c)) b.Append(c);
        return b.ToString();
    }
    static void AddWords(List<Word> into, string s, bool tentative)
    {
        foreach (string p in (s ?? "").Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries))
            into.Add(new Word { W = p, N = Norm(p), Tentative = tentative });
    }
    void UpdateWords(string committed, string tentative)
    {
        string key = committed + "\u0001" + tentative;
        if (key == wordsKey) return;
        wordsKey = key;
        List<Word> nw = new List<Word>();
        AddWords(nw, committed, false); AddWords(nw, tentative, true);
        List<Word> ow = words;
        // Align only the last 200 words: older text can't change any more in practice.
        int oFrom = Math.Max(0, ow.Count - 200), nFrom = Math.Max(0, nw.Count - 200);
        for (int i = 0; i < Math.Min(oFrom, nFrom); i++) nw[i].Changed = ow[i].Changed;
        int n = ow.Count - oFrom, m = nw.Count - nFrom;
        int[,] L = new int[n + 1, m + 1];
        for (int i = n - 1; i >= 0; i--)
            for (int j = m - 1; j >= 0; j--)
                L[i, j] = ow[oFrom + i].N == nw[nFrom + j].N ? L[i + 1, j + 1] + 1 : Math.Max(L[i + 1, j], L[i, j + 1]);
        int[] match = new int[m];
        for (int j = 0; j < m; j++) match[j] = -1;
        { int i = 0, j = 0; while (i < n && j < m) { if (ow[oFrom + i].N == nw[nFrom + j].N) { match[j] = i; i++; j++; } else if (L[i + 1, j] >= L[i, j + 1]) i++; else j++; } }
        DateTime now = DateTime.Now;
        int prevOld = -1, jj = 0;
        while (jj < m)
        {
            if (match[jj] >= 0) { nw[nFrom + jj].Changed = ow[oFrom + match[jj]].Changed; prevOld = match[jj]; jj++; continue; }
            int gapEnd = jj; while (gapEnd < m && match[gapEnd] < 0) gapEnd++;
            int nextOld = gapEnd < m ? match[gapEnd] : n;
            bool replaced = nextOld - prevOld - 1 > 0;      // old words were dropped here
            bool inside = gapEnd < m;                        // slipped in before a kept word
            for (int k = jj; k < gapEnd; k++) if (replaced || inside) nw[nFrom + k].Changed = now;
            jj = gapEnd;
        }
        words = nw;
    }

    public void SetState(string k, double lvl, double lft, double mx, string txt, string lst, string phr)
    {
        kind = k ?? "idle"; left = lft; max = mx;
        text = txt ?? ""; last = lst ?? ""; phrase = (phr ?? "").ToLowerInvariant();
        bool shows = kind == "listening" || kind == "holding" || kind == "transcribing" || kind == "sent" || kind == "discarded";
        if (shows) UpdateWords(text, kind == "sent" || kind == "discarded" ? "" : last);
        else if (words.Count > 0) { words = new List<Word>(); wordsKey = ""; }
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
        string label;
        switch (kind)
        {
            case "transcribing": label = "FINISHING"; break;
            case "sent": label = "SENT TO CLAUDE"; break;
            case "discarded": label = "DISCARDED"; break;
            case "listening": case "holding": label = "LIVE TRANSCRIPT"; break;
            default: label = "TRANSCRIPT"; break;
        }
        using (Font lf = new Font("Segoe UI Semibold", 7.5f))
        using (SolidBrush lb = new SolidBrush(Hex("#9A9A9A")))
        {
            g.DrawString(label, lf, lb, box.X + F(12), box.Y + F(8));
            if (kind == "listening" || kind == "holding")
                using (StringFormat right = new StringFormat { Alignment = StringAlignment.Far })
                using (SolidBrush kb = new SolidBrush(Hex("#7FA6BD")))
                    g.DrawString("blue-grey = still settling", lf, kb, new RectangleF(box.X, box.Y + F(8), box.Width - F(12), F(16)), right);
        }
        RectangleF textArea = new RectangleF(box.X + F(12), box.Y + F(28), box.Width - F(24), box.Height - F(38));
        Region oldClip = g.Clip;
        g.SetClip(textArea);
        DrawWords(g, textArea, accent);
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

    static Color Mix(Color a, Color b, double t)
    {
        t = Math.Max(0, Math.Min(1, t));
        return Color.FromArgb((int)(a.R + (b.R - a.R) * t), (int)(a.G + (b.G - a.G) * t), (int)(a.B + (b.B - a.B) * t));
    }

    // Word-wrapped, bottom-aligned: the newest line sits at the bottom, older lines scroll off the top.
    void DrawWords(Graphics g, RectangleF area, Color accent)
    {
        bool strike = kind == "discarded";
        using (Font f = new Font("Segoe UI", 12f, strike ? FontStyle.Strikeout : FontStyle.Regular))
        using (StringFormat tf = (StringFormat)StringFormat.GenericTypographic.Clone())
        {
            tf.FormatFlags |= StringFormatFlags.MeasureTrailingSpaces;
            if (words.Count == 0)
            {
                string hint = kind == "listening" || kind == "holding" ? "Start talking: your words appear as you speak…"
                            : kind == "sent" || kind == "discarded" ? "" : "Your words appear here while you talk.";
                using (SolidBrush hb = new SolidBrush(Hex("#8F8F8F")))
                using (StringFormat bottom = new StringFormat { LineAlignment = StringAlignment.Far })
                    g.DrawString(hint, f, hb, area, bottom);
                return;
            }
            float space = g.MeasureString(" ", f, 1000, tf).Width;
            float lh = f.GetHeight(g) * 1.08f;
            // Lay out lines of word indices.
            List<List<int>> lines = new List<List<int>>();
            List<float> widths = new List<float>();
            List<int> cur = new List<int>(); float x = 0;
            float[] ww = new float[words.Count];
            for (int i = 0; i < words.Count; i++)
            {
                ww[i] = g.MeasureString(words[i].W, f, 1000, tf).Width;
                if (cur.Count > 0 && x + ww[i] > area.Width) { lines.Add(cur); cur = new List<int>(); x = 0; }
                cur.Add(i); x += ww[i] + space;
            }
            if (cur.Count > 0) lines.Add(cur);
            int visible = Math.Max(1, (int)(area.Height / lh));
            int first = Math.Max(0, lines.Count - visible);
            float y = area.Bottom - (lines.Count - first) * lh;
            DateTime now = DateTime.Now;
            Color done = Hex("#F3F3F3"), settling = Hex("#8FB4C9"), struck = Hex("#8F8F8F");
            for (int li = first; li < lines.Count; li++)
            {
                x = area.X;
                foreach (int i in lines[li])
                {
                    Word wd = words[i];
                    Color baseC = strike ? struck : wd.Tentative ? settling : done;
                    double age = (now - wd.Changed).TotalSeconds;
                    double hot = age < FadeSeconds ? 1 - age / FadeSeconds : 0;
                    if (hot > 0 && !strike)
                    {
                        using (SolidBrush hl = new SolidBrush(Color.FromArgb((int)(70 * hot), accent)))
                        using (GraphicsPath p = Rounded(new RectangleF(x - F(2), y + F(1), ww[i] + F(4), lh - F(2)), F(3)))
                            g.FillPath(hl, p);
                    }
                    using (SolidBrush b = new SolidBrush(hot > 0 && !strike ? Mix(baseC, accent, hot) : baseC))
                        g.DrawString(wd.W, f, b, x, y + (lh - f.GetHeight(g)) / 2, tf);
                    x += ww[i] + space;
                }
                y += lh;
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
