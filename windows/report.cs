// "Report a Bug" for Windows: the page of PublikReport.swift as one window (C# 5, no package).
// The report goes to https://publikhq.com/api/report. The window shows each thing that it sends. It never reads
// the store, the clipboard, a log or another window: such a text can hold a key, or the name of a key.
//
//   claw report [signin|agent|done]      the word is the step of "keycondom onboard" that was open
//   claw step menu|command               the card "Found a bug? Have an idea?", one time, at the end of "keycondom onboard"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

namespace KeyCondom
{
    static class Report
    {
        const string APP_NAME = "Key Condom", APP_SLUG = "key-condom";
        public const string Title = "Report a Bug";
        public const int Least = 10, Most = 4000, MostPictures = 3;

        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);

        /// The name that the open report window holds, or null: another program has the window open, and it comes to the front.
        static Mutex Alone()
        {
            bool first;
            Mutex one = new Mutex(true, "KeyCondomReport", out first);
            if (first) return one;
            one.Dispose();
            foreach (Process p in Process.GetProcessesByName(Process.GetCurrentProcess().ProcessName))
                if (p.MainWindowTitle == Title) SetForegroundWindow(p.MainWindowHandle);
            return null;
        }

        public static int Run(string step)
        {
            using (Mutex one = Alone())
            {
                if (one == null) return 0;
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new ReportForm(step));
            }
            return 0;
        }

        /// The card shows one time. The file says that a person closed it.
        static string StepMark { get { return Path.Combine(Ax.Home(), "feedback-step"); } }
        public static int RunStep(string place)
        {
            bool first;
            using (Mutex one = new Mutex(true, "KeyCondomStep", out first))
            {
                if (!first || File.Exists(StepMark)) return 0;
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                StepForm card = new StepForm(place);
                ApplicationContext app = new ApplicationContext(card);
                Mutex report = null;
                card.FormClosing += delegate
                {
                    try { Directory.CreateDirectory(Ax.Home()); File.WriteAllText(StepMark, ""); } catch (Exception) { }
                    // The report window opens while the card is still in front. After that, Windows opens it behind the other windows.
                    if (!card.Send || (report = Alone()) == null) return;
                    app.MainForm = new ReportForm("done");
                    app.MainForm.Show();
                };
                Application.Run(app);
                if (report != null) report.Dispose();
            }
            return 0;
        }

        static string Version { get { return Assembly.GetExecutingAssembly().GetName().Version.ToString(3); } }

        static string Reg(string path, string name)
        {
            try { return (Registry.GetValue(@"HKEY_LOCAL_MACHINE\" + path, name, null) ?? "").ToString().Trim(); } catch (Exception) { return ""; }
        }

        /// The lines "Also sent". The window shows them, and they go with the report.
        public static string Details(string step)
        {
            const string nt = @"SOFTWARE\Microsoft\Windows NT\CurrentVersion";
            string build = Reg(nt, "CurrentBuildNumber"), model = Reg(@"HARDWARE\DESCRIPTION\System\BIOS", "SystemProductName");
            int n;
            string system = int.TryParse(build, out n) && n >= 22000 ? "Windows 11" : "Windows 10";
            Size screen = Screen.PrimaryScreen.Bounds.Size;
            string s = APP_NAME + " " + Version + " on " + (system + " " + Reg(nt, "DisplayVersion")).Trim() + " (" + build + "), "
                + (model.Length > 0 ? model : "PC") + ", screen " + screen.Width + " x " + screen.Height;
            string page = step == "signin" ? "Sign in" : step == "agent" ? "Choose the agent" : step == "done" ? "Done" : null;
            if (page != null) s += "\nPages: " + page;
            return s.Length > 950 ? s.Substring(0, 950) : s;
        }

        /// The publik install key of this computer (publik.py writes the file), or null.
        public static string InstallKey()
        {
            try
            {
                string f = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "publik", "apps", APP_SLUG + ".json");
                Dictionary<string, object> c = new JavaScriptSerializer().DeserializeObject(File.ReadAllText(f)) as Dictionary<string, object>;
                string key = c["key"] as string;
                return key != null && key.StartsWith("pk_", StringComparison.Ordinal) ? key : null;
            }
            catch (Exception) { return null; }
        }

        /// Sends one report. The answer is null, or a sentence that says what went wrong.
        public static string Post(string words, string details, string mail, List<byte[]> pictures, string key)
        {
            const string down = "publik is not reachable. Check your connection.";
            try
            {
                // Without this line, a program of the .NET Framework 4 can offer TLS 1.0 only, and the server refuses it.
                ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072;      // TLS 1.2
                ServicePointManager.Expect100Continue = false;
                string origin = Environment.GetEnvironmentVariable("PUBLIK_ORIGIN");    // tests only, as in publik.py
                if (string.IsNullOrEmpty(origin)) origin = "https://publikhq.com";
                string edge = "publik-" + Guid.NewGuid().ToString("N");
                MemoryStream body = new MemoryStream();
                Action<string> put = t => { byte[] b = Encoding.UTF8.GetBytes(t); body.Write(b, 0, b.Length); };
                Action<string, string> field = (name, value) =>
                    put("--" + edge + "\r\nContent-Disposition: form-data; name=\"" + name + "\"\r\n\r\n" + value + "\r\n");
                field("appSlug", APP_SLUG);
                field("surface", "in_app");
                field("appVersion", Version);
                field("platform", "windows");
                field("description", words + "\n\n" + details);
                if (mail.Length > 0) field("email", mail);
                for (int i = 0; i < pictures.Count; i++)
                {
                    put("--" + edge + "\r\nContent-Disposition: form-data; name=\"screenshots\"; filename=\"screenshot-" + (i + 1) + ".jpg\"\r\nContent-Type: image/jpeg\r\n\r\n");
                    body.Write(pictures[i], 0, pictures[i].Length);
                    put("\r\n");
                }
                put("--" + edge + "--\r\n");

                HttpWebRequest q = (HttpWebRequest)WebRequest.Create(origin + "/api/report");
                q.Method = "POST";
                q.ContentType = "multipart/form-data; boundary=" + edge;
                q.UserAgent = "KeyCondom/" + Version;
                q.ContentLength = body.Length;
                q.Timeout = q.ReadWriteTimeout = 60000;
                if (key != null) q.Headers["Authorization"] = "Bearer " + key;
                WebResponse a;
                try
                {
                    using (Stream s = q.GetRequestStream()) body.WriteTo(s);
                    a = q.GetResponse();
                }
                catch (WebException e) { a = e.Response; }
                if (a == null) return down;
                using (a)
                using (StreamReader r = new StreamReader(a.GetResponseStream(), Encoding.UTF8))
                {
                    Dictionary<string, object> c = new JavaScriptSerializer().DeserializeObject(r.ReadToEnd()) as Dictionary<string, object>;
                    object ok, error;
                    if (c != null && c.TryGetValue("ok", out ok) && true.Equals(ok)) return null;
                    string text = c != null && c.TryGetValue("error", out error) ? error as string : null;
                    return text != null && text.Contains(" ") ? text : down;
                }
            }
            catch (Exception) { return down; }
        }

        /// A JPEG, at most 1600 px long, on white, with no place, date or name of the picture. null: it does not open.
        public static byte[] Shrink(string file)
        {
            try
            {
                using (Image src = Image.FromFile(file))
                {
                    if (Array.IndexOf(src.PropertyIdList, 0x0112) >= 0)     // a phone photo says here how to turn it
                    {
                        int turn = src.GetPropertyItem(0x0112).Value[0];
                        if (turn == 3) src.RotateFlip(RotateFlipType.Rotate180FlipNone);
                        if (turn == 6) src.RotateFlip(RotateFlipType.Rotate90FlipNone);
                        if (turn == 8) src.RotateFlip(RotateFlipType.Rotate270FlipNone);
                    }
                    double k = Math.Min(1, 1600.0 / Math.Max(src.Width, src.Height));
                    using (Bitmap flat = new Bitmap(Math.Max(1, (int)(src.Width * k)), Math.Max(1, (int)(src.Height * k)), PixelFormat.Format24bppRgb))
                    using (Graphics g = Graphics.FromImage(flat))
                    using (EncoderParameters how = new EncoderParameters(1))
                    using (MemoryStream o = new MemoryStream())
                    {
                        g.Clear(Color.White);
                        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                        g.DrawImage(src, new Rectangle(0, 0, flat.Width, flat.Height));
                        how.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 80L);
                        flat.Save(o, Array.Find(ImageCodecInfo.GetImageEncoders(), c => c.FormatID == ImageFormat.Jpeg.Guid), how);
                        return o.ToArray();
                    }
                }
            }
            catch (Exception) { return null; }
        }

        // The text stays when the window closes, until it is sent. Windows encrypts it for this account, as it does with a key.
        static string DraftFile { get { return Path.Combine(Ax.Home(), "report.bin"); } }
        public static string Draft
        {
            get
            {
                try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(File.ReadAllBytes(DraftFile), null, DataProtectionScope.CurrentUser)); }
                catch (Exception) { return ""; }
            }
            set
            {
                try
                {
                    if (value.Trim().Length == 0) { File.Delete(DraftFile); return; }
                    Directory.CreateDirectory(Ax.Home());
                    File.WriteAllBytes(DraftFile, ProtectedData.Protect(Encoding.UTF8.GetBytes(value), null, DataProtectionScope.CurrentUser));
                }
                catch (Exception) { }
            }
        }
    }

    // ------------------------------------------------------------ the look: the colors of app.html

    static class Look
    {
        public static readonly Color Paper = Color.FromArgb(246, 245, 242), Ink = Color.FromArgb(26, 26, 29), Mute = Color.FromArgb(99, 99, 107), Edge = Color.FromArgb(178, 178, 186);
        static readonly double D = Native.PrimaryDpi() / 96.0;
        public static int U(double v) { return (int)Math.Round(v * D); }
        public static Font Type(double size, bool bold) { return new Font(bold ? "Segoe UI Semibold" : "Segoe UI", (float)(size * D), FontStyle.Regular, GraphicsUnit.Pixel); }
        public static GraphicsPath Round(Control c, int r)
        {
            int w = c.Width - 1, h = c.Height - 1, d = Math.Min(2 * r, Math.Min(w, h));
            GraphicsPath p = new GraphicsPath();
            p.AddArc(0, 0, d, d, 180, 90); p.AddArc(w - d, 0, d, d, 270, 90); p.AddArc(w - d, h - d, d, d, 0, 90); p.AddArc(0, h - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }
    }

    /// A white field with round corners around a text box.
    class Entry : Panel
    {
        readonly TextBox box;
        public Entry(TextBox box, string name, string hint, int height)
        {
            this.box = box;
            DoubleBuffered = true;
            BackColor = Look.Paper;
            Size = new Size(Look.U(448), Look.U(height));
            box.BorderStyle = BorderStyle.None;
            box.BackColor = Color.White;
            box.ForeColor = Look.Ink;
            box.Font = Look.Type(14, false);
            box.AccessibleName = name;
            box.Width = Width - Look.U(28);
            if (box.Multiline) box.Height = Height - Look.U(24);
            box.Location = new Point(Look.U(14), (Height - box.Height) / 2);
            Label text = new Label { Text = hint, Font = box.Font, ForeColor = Look.Mute, BackColor = Color.White, Location = box.Location, Size = new Size(box.Width, box.Font.Height + 2), Cursor = Cursors.IBeam, UseMnemonic = false };
            text.Visible = box.TextLength == 0;
            box.TextChanged += delegate { text.Visible = box.TextLength == 0; };
            text.Click += delegate { box.Focus(); };
            Click += delegate { box.Focus(); };
            box.Enter += delegate { Invalidate(); };
            box.Leave += delegate { Invalidate(); };
            Controls.Add(text);
            Controls.Add(box);
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using (GraphicsPath p = Look.Round(this, Look.U(12)))
            using (Pen line = new Pen(box.Focused ? Look.Ink : Look.Edge, Look.U(1)))
            {
                e.Graphics.FillPath(Brushes.White, p);
                e.Graphics.DrawPath(line, p);
            }
        }
    }

    /// The button at the bottom, the tile that adds a picture, and the small one that removes a picture.
    class Push : Button
    {
        readonly int radius;
        readonly bool full, dash;
        public Push(string text, string name, int w, int h, int radius, bool full, bool dash)
        {
            this.radius = Look.U(radius); this.full = full; this.dash = dash;
            Text = text;
            AccessibleName = name;
            Size = new Size(Look.U(w), Look.U(h));
            BackColor = Look.Paper;
            Font = Look.Type(dash ? 22 : 15, !dash);
            Cursor = Cursors.Hand;
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Parent.BackColor);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (GraphicsPath p = Look.Round(this, radius))
            using (SolidBrush fill = new SolidBrush(!full ? Look.Paper : Enabled ? Look.Ink : Color.FromArgb(150, 150, 155)))
            using (Pen line = new Pen(Focused ? Look.Ink : Look.Edge, Look.U(Focused ? 2 : 1)))
            {
                if (dash) line.DashStyle = DashStyle.Dash;
                g.FillPath(fill, p);
                if (!full) g.DrawPath(line, p);
            }
            if (full && Focused && ShowFocusCues)
                using (GraphicsPath p = Look.Round(this, radius))
                using (Pen ring = new Pen(Color.White, Look.U(2)))
                {
                    g.TranslateTransform(Look.U(4), Look.U(4));
                    g.ScaleTransform((Width - Look.U(8)) / (float)Width, (Height - Look.U(8)) / (float)Height);
                    g.DrawPath(ring, p);
                    g.ResetTransform();
                }
            TextRenderer.DrawText(g, Text, Font, ClientRectangle, full ? Color.White : dash ? Look.Mute : Look.Ink,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
        }
    }

    class ReportForm : Form
    {
        readonly TextBox text = new TextBox { Multiline = true, AcceptsReturn = true, MaxLength = Report.Most, TabIndex = 0 }, mail = new TextBox { MaxLength = 200 };
        readonly Panel body = new Panel { Dock = DockStyle.Fill, AutoScroll = true }, footer = new Panel { Dock = DockStyle.Bottom };
        readonly Panel shots = new Panel();
        readonly Label error = new Label { Visible = false };
        readonly Push send = new Push("Send Report", "Send Report", 448, 46, 23, true, false);
        readonly List<byte[]> pictures = new List<byte[]>();
        readonly string details, key = Report.InstallKey();
        bool sending, sent, closing;
        int y = Look.U(16);

        public ReportForm(string step)
        {
            details = Report.Details(step);
            Text = Report.Title;
            BackColor = Look.Paper;
            ForeColor = Look.Ink;
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            ShowIcon = false;
            StartPosition = FormStartPosition.CenterScreen;
            KeyPreview = true;
            AcceptButton = send;
            AllowDrop = true;
            text.Text = Report.Draft;
            text.Select(text.TextLength, 0);

            Words("What went wrong, or what is your idea?", 15, true, Look.Ink, 0);
            Put(new Entry(text, "What went wrong, or what is your idea?", "What did you do? What happened? What do you want to see?", 156), 8);
            Words("Screenshots (optional)", 15, true, Look.Ink, 20);
            shots.Size = new Size(Look.U(448), Look.U(96));
            Put(shots, 8);
            Words("Email (optional)", 15, true, Look.Ink, 20);
            Put(new Entry(mail, "Email (optional)", "We will respond to you within 24 hours", 44), 8);
            Words("Also sent:\n" + details + (key == null ? "" : "\nThe publik sign-in key of this app. With it we can answer to your publik account. It is not one of your API keys.")
                + "\nNothing else is sent: no API key, no name of a key, no clipboard text and no log. Do not put a key in the text or in a picture.", 12.5, false, Look.Mute, 20);
            y += Look.U(16);
            ShowPictures();

            error.Font = Look.Type(13, false);
            error.UseMnemonic = false;
            footer.Controls.Add(error);
            footer.Controls.Add(send);
            footer.Paint += (s, e) => { using (Pen line = new Pen(Color.FromArgb(222, 221, 217))) e.Graphics.DrawLine(line, 0, 0, footer.Width, 0); };
            Controls.Add(body);
            Controls.Add(footer);
            Fit();

            text.TextChanged += delegate { Ready(); };
            send.Click += delegate { if (sent) Close(); else Send(); };
            DragEnter += (s, e) => { if (e.Data.GetDataPresent(DataFormats.FileDrop) && !sending && !sent) e.Effect = DragDropEffects.Copy; };
            DragDrop += (s, e) => Take((string[])e.Data.GetData(DataFormats.FileDrop));
            KeyDown += (s, e) =>
            {
                if (e.KeyCode == Keys.Escape) { e.SuppressKeyPress = true; Close(); }
                if (e.KeyCode == Keys.A && e.Control && text.Focused) { e.SuppressKeyPress = true; text.SelectAll(); }
                if (e.KeyCode == Keys.Enter && e.Control) { e.SuppressKeyPress = true; if (send.Enabled && !sent) Send(); }
            };
            FormClosing += (s, e) =>
            {
                if (!sent) Report.Draft = text.Text;
                if (sending) { e.Cancel = closing = true; Hide(); }      // the report still goes out; then the program ends
            };
            Shown += delegate { Activate(); text.Focus(); };
            Ready();
        }

        void Put(Control c, int gap)
        {
            y += Look.U(gap);
            c.Location = new Point(Look.U(16), y);
            body.Controls.Add(c);
            y = c.Bottom;
        }
        void Words(string words, double size, bool bold, Color color, int gap)
        {
            Label l = new Label { Text = words, Font = Look.Type(size, bold), ForeColor = color, UseMnemonic = false };
            l.Size = new Size(Look.U(448), l.GetPreferredSize(new Size(Look.U(448), 0)).Height);
            Put(l, gap);
        }

        /// The window is as high as its content, but not higher than the screen: then the content scrolls.
        void Fit()
        {
            int top = Look.U(12);
            if (error.Visible)
            {
                error.Location = new Point(Look.U(16), top);
                error.Size = error.GetPreferredSize(new Size(Look.U(448), 0));
                top = error.Bottom + Look.U(10);
            }
            send.Location = new Point(Look.U(16), top);
            footer.Height = send.Bottom + Look.U(12);
            int full = y + footer.Height, most = Screen.PrimaryScreen.WorkingArea.Height - Look.U(48);
            ClientSize = new Size(Look.U(480) + (full > most ? SystemInformation.VerticalScrollBarWidth : 0), Math.Min(full, most));
        }
        void Ready()
        {
            send.Enabled = sent || !sending && text.Text.Trim().Length >= Report.Least;
            send.Text = send.AccessibleName = sent ? "Done" : sending ? "Sending..." : "Send Report";
            send.Invalidate();
        }
        void Say(string words)
        {
            error.Text = words ?? "";
            error.Visible = words != null;
            Fit();
        }

        // ---- pictures

        void ShowPictures()
        {
            bool focus = shots.ContainsFocus;
            while (shots.Controls.Count > 0) shots.Controls[0].Dispose();
            for (int i = 0; i < pictures.Count; i++)
            {
                byte[] jpeg = pictures[i];
                PictureBox p = new PictureBox { SizeMode = PictureBoxSizeMode.Zoom, BackColor = Color.White, BorderStyle = BorderStyle.FixedSingle, Size = new Size(Look.U(72), Look.U(96)), Left = Look.U(84) * i, Image = Image.FromStream(new MemoryStream(jpeg)), AccessibleName = "Screenshot " + (i + 1) };
                Push x = new Push("\u00D7", "Remove Screenshot " + (i + 1), 26, 26, 13, false, false);
                x.Location = new Point(p.Width - x.Width - Look.U(2), Look.U(1));
                x.Click += delegate { pictures.Remove(jpeg); BeginInvoke((MethodInvoker)ShowPictures); };     // later: this button goes away too
                p.Controls.Add(x);
                shots.Controls.Add(p);
            }
            if (pictures.Count >= Report.MostPictures) return;
            Push add = new Push("+", "Add Screenshot", 72, 96, 10, false, true) { Left = Look.U(84) * pictures.Count };
            add.Click += delegate
            {
                using (OpenFileDialog d = new OpenFileDialog { Filter = "Pictures|*.png;*.jpg;*.jpeg;*.bmp;*.gif", Multiselect = true, Title = "Add Screenshot", AutoUpgradeEnabled = true })
                    if (d.ShowDialog(this) == DialogResult.OK) Take(d.FileNames);
            };
            Label hint = new Label { Text = "Or drag a picture here.", Font = Look.Type(13, false), ForeColor = Look.Mute, AutoSize = true };
            hint.Location = new Point(add.Right + Look.U(16), (shots.Height - hint.Font.Height) / 2);
            shots.Controls.Add(add);
            shots.Controls.Add(hint);
            if (focus) add.Focus();
        }
        void Take(string[] files)
        {
            Say(null);
            foreach (string f in files)
            {
                if (pictures.Count >= Report.MostPictures) break;
                byte[] jpeg = Report.Shrink(f);
                if (jpeg == null) Say("This picture does not open."); else pictures.Add(jpeg);
            }
            BeginInvoke((MethodInvoker)ShowPictures);
        }

        // ---- the report

        void Send()
        {
            string words = text.Text.Replace("\r\n", "\n").Trim(), to = mail.Text.Trim();
            if (to.Length > 0 && !Regex.IsMatch(to, @"^[^\s@]+@[^\s@]+\.[^\s@]+$")) { Say("Check the email address."); mail.Focus(); return; }
            sending = true;
            body.Enabled = false;
            Say(null);
            Ready();
            ThreadPool.QueueUserWorkItem(delegate
            {
                string wrong = Report.Post(words, details, to, pictures, key);
                BeginInvoke((MethodInvoker)delegate { Answer(wrong); });
            });
        }
        void Answer(string wrong)
        {
            sending = false;
            sent = wrong == null;
            if (sent) { Report.Draft = ""; Thanks(); }
            else { body.Enabled = true; Say(wrong + " Your text stays here."); }
            Ready();
            if (closing) { Close(); return; }
            if (sent) send.Focus(); else text.Focus();
        }
        void Thanks()
        {
            int h = body.Height;
            body.Controls.Clear();
            body.Enabled = true;
            Label done = new Label { Text = "Report sent", Font = Look.Type(20, true) };
            Label thanks = new Label { Text = "Thank you. It is now with the people who build Key Condom.", Font = Look.Type(14, false), ForeColor = Look.Mute };
            Label reply = new Label { Text = mail.Text.Trim().Length == 0 ? "" : "We will respond to you within 24 hours.", Font = thanks.Font, ForeColor = Look.Mute };
            foreach (Label l in new[] { done, thanks, reply }) { l.TextAlign = ContentAlignment.MiddleCenter; l.Size = new Size(body.Width, l.Font.Height + Look.U(6)); body.Controls.Add(l); }
            done.Top = h / 2 - done.Height;
            thanks.Top = done.Bottom + Look.U(6);
            reply.Top = thanks.Bottom;
        }
    }

    // ------------------------------------------------------------ the card "Found a bug? Have an idea?"

    /// The bug of app.html in its circle.
    class BugPicture : Control
    {
        public BugPicture() { DoubleBuffered = true; Size = new Size(Look.U(56), Look.U(56)); TabStop = false; }
        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (GraphicsPath p = Look.Round(this, Width / 2))
            using (Pen line = new Pen(Look.Edge, Look.U(1))) { g.FillPath(Brushes.White, p); g.DrawPath(line, p); }
            float k = Look.U(32) / 24f, at = (Width - Look.U(32)) / 2f;
            g.TranslateTransform(at, at);
            g.ScaleTransform(k, k);
            using (Pen pen = new Pen(Look.Ink, 1.6f) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round })
            using (GraphicsPath body = new GraphicsPath())
            {
                body.AddArc(8, 8, 8, 8, 180, 180); body.AddArc(8, 12, 8, 8, 0, 180); body.CloseFigure();
                g.DrawPath(pen, body);
                g.DrawArc(pen, 9.5f, 5.8f, 5, 5, 180, 180);
                foreach (float[] l in new[] { new[] { 12f, 12, 12, 20 }, new[] { 8f, 14, 3.5f, 14 }, new[] { 20.5f, 14, 16, 14 }, new[] { 8.3f, 10.8f, 5, 8.5f },
                                              new[] { 15.7f, 10.8f, 19, 8.5f }, new[] { 8.5f, 17.8f, 5.5f, 20 }, new[] { 15.5f, 17.8f, 18.5f, 20 } })
                    g.DrawLine(pen, l[0], l[1], l[2], l[3]);
            }
        }
    }

    class StepForm : Form
    {
        public bool Send;
        int y = Look.U(24);

        public StepForm(string place)
        {
            Text = "Key Condom";
            BackColor = Look.Paper;
            ForeColor = Look.Ink;
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = MinimizeBox = false;
            ShowIcon = false;
            StartPosition = FormStartPosition.CenterScreen;
            KeyPreview = true;
            const string title = "Found a bug? Have an idea?";
            AccessibleName = title;
            Put(new BugPicture(), 0);
            Words(title, 20, true, 14);
            Words((place == "menu" ? "Open \"Key Condom - Report a Bug\" in the Start menu at any time." : "Run \"keycondom report\" at any time.")
                + " Tell us what is broken, what you miss, or what you think of Key Condom.", 14, false, 12);
            Words("Leave your email, and we will respond to you within 24 hours.", 14, true, 12);
            Push send = new Push("Send Feedback", "Send Feedback", 190, 46, 23, false, false), ok = new Push("Got It", "Got It", 190, 46, 23, true, false);
            ok.TabIndex = 0;
            send.TabIndex = 1;
            Put(send, 24);
            ok.Location = new Point(Look.U(226), send.Top);
            send.Left = Look.U(24);
            Controls.Add(ok);
            ClientSize = new Size(Look.U(440), send.Bottom + Look.U(24));
            AcceptButton = ok;
            send.Click += delegate { Send = true; Close(); };
            ok.Click += delegate { Close(); };
            KeyDown += (s, e) => { if (e.KeyCode == Keys.Escape) { e.SuppressKeyPress = true; Close(); } };
            Shown += delegate { Activate(); ok.Focus(); };
        }
        void Put(Control c, int gap)
        {
            y += Look.U(gap);
            c.Location = new Point((Look.U(440) - c.Width) / 2, y);
            Controls.Add(c);
            y = c.Bottom;
        }
        void Words(string words, double size, bool bold, int gap)
        {
            Label l = new Label { Text = words, Font = Look.Type(size, bold), TextAlign = ContentAlignment.TopCenter, UseMnemonic = false };
            l.Size = new Size(Look.U(392), l.GetPreferredSize(new Size(Look.U(392), 0)).Height);
            Put(l, gap);
        }
    }
}
