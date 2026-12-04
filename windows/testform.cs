// The test window of the Windows CI (.github/workflows/windows.yml). FAKE values only.
//   testform.exe <lenfile> <readyfile>   two labelled text fields; the window comes to the front.
//                                        Each change of the target field writes its length to <lenfile>.
//   testform.exe shot <png>              save a screenshot of all screens (with the layered windows)
using System;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

class TestForm : Form
{
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int i);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleBitmap(IntPtr dc, int w, int h);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);
    [DllImport("gdi32.dll")] static extern bool BitBlt(IntPtr dst, int x, int y, int w, int h, IntPtr src, int sx, int sy, uint rop);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr obj);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);

    const string Fake = "fake-KEY-0000-not-real-1234";
    readonly string lenFile, readyFile;
    readonly TextBox target;
    readonly Timer timer = new Timer();
    int tries;

    TestForm(string lenFile, string readyFile)
    {
        this.lenFile = lenFile;
        this.readyFile = readyFile;
        Text = "Key Condom test";
        StartPosition = FormStartPosition.Manual;
        Location = new Point(120, 320);
        ClientSize = new Size(620, 150);
        Font = new Font("Segoe UI", 11f);
        TopMost = true;

        Label l1 = new Label();
        l1.Text = "Source key"; l1.Location = new Point(20, 30); l1.AutoSize = true;
        TextBox source = new TextBox();
        source.Name = "source"; source.AccessibleName = "Source key"; source.Text = Fake;
        source.Location = new Point(150, 26); source.Width = 440; source.TabIndex = 0;
        Label l2 = new Label();
        l2.Text = "Target key"; l2.Location = new Point(20, 90); l2.AutoSize = true;
        target = new TextBox();
        target.Name = "target"; target.AccessibleName = "Target key";
        target.Location = new Point(150, 86); target.Width = 440; target.TabIndex = 1;
        target.TextChanged += delegate { File.WriteAllText(this.lenFile, target.Text.Length.ToString()); };
        Controls.AddRange(new Control[] { l1, source, l2, target });
        File.WriteAllText(lenFile, "0");
        Shown += delegate
        {
            timer.Interval = 200;
            timer.Tick += delegate { Front(); };
            timer.Start();
            Front();
        };
    }

    /// Bring the window to the front: the Alt key and AttachThreadInput open the foreground lock.
    void Front()
    {
        tries++;
        IntPtr fg = GetForegroundWindow();
        if (fg != Handle)
        {
            uint fgThread = GetWindowThreadProcessId(fg, IntPtr.Zero), me = GetCurrentThreadId();
            keybd_event(0x12, 0, 0, UIntPtr.Zero);
            keybd_event(0x12, 0, 2, UIntPtr.Zero);
            bool attached = fgThread != 0 && fgThread != me && AttachThreadInput(me, fgThread, true);
            ShowWindow(Handle, 9);
            SetForegroundWindow(Handle);
            BringWindowToTop(Handle);
            Activate();
            if (attached) AttachThreadInput(me, fgThread, false);
        }
        bool front = GetForegroundWindow() == Handle;
        if (front || tries >= 25)
        {
            timer.Stop();
            File.WriteAllText(readyFile, front ? "front" : "not front");
        }
    }

    static void Shot(string path)
    {
        int x = GetSystemMetrics(76), y = GetSystemMetrics(77), w = GetSystemMetrics(78), h = GetSystemMetrics(79);
        IntPtr screen = GetDC(IntPtr.Zero), mem = CreateCompatibleDC(screen), bmp = CreateCompatibleBitmap(screen, w, h);
        IntPtr old = SelectObject(mem, bmp);
        BitBlt(mem, 0, 0, w, h, screen, x, y, 0x00CC0020 | 0x40000000);    // SRCCOPY | CAPTUREBLT: with the layered windows
        SelectObject(mem, old);
        using (Bitmap b = Image.FromHbitmap(bmp)) b.Save(path, System.Drawing.Imaging.ImageFormat.Png);
        DeleteObject(bmp); DeleteDC(mem); ReleaseDC(IntPtr.Zero, screen);
    }

    [STAThread]
    static int Main(string[] args)
    {
        SetProcessDPIAware();
        if (args.Length >= 2 && args[0] == "shot") { Shot(args[1]); return 0; }
        if (args.Length < 2) return 64;
        Application.EnableVisualStyles();
        Application.Run(new TestForm(args[0], args[1]));
        return 0;
    }
}
