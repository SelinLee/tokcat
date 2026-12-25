using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;

// Only the average colors of nine small patches leave the worker. The
// moving launcher never carries a screen image or waits for capture.
public sealed class TokcatRadialBackdropCapture : IDisposable
{
    public sealed class Request
    {
        public Rectangle Bounds, VirtualScreen;
        public Color Fallback;
        public IntPtr[] Exclusions;
        public int Session;
    }
    public sealed class Frame : IDisposable
    {
        public readonly Color Color;
        public readonly Rectangle Bounds;
        public readonly long CapturedAt;
        internal readonly Color[] Cells;
        public Frame(Color color, Rectangle bounds) : this(color, bounds, new Color[Grid * Grid])
        {
            for (int i = 0; i < Cells.Length; i++) Cells[i] = color;
        }
        internal Frame(Color color, Rectangle bounds, Color[] cells)
        {
            Color = color; Bounds = bounds; Cells = cells; CapturedAt = Stopwatch.GetTimestamp();
        }

        // Ignore slight desktop noise until it adds up to a visible change.
        internal bool Matches(Frame other)
        {
            if (other == null) return false;
            for (int i = 0; i < Cells.Length; i++)
            {
                Color a = Cells[i], b = other.Cells[i];
                if (Math.Abs(a.R - b.R) > 5 || Math.Abs(a.G - b.G) > 5 || Math.Abs(a.B - b.B) > 5) return false;
            }
            return true;
        }
        public double Luminance { get { return 0.2126 * Linear(Color.R) + 0.7152 * Linear(Color.G) + 0.0722 * Linear(Color.B); } }
        static double Linear(byte channel) { double value = channel / 255.0; return value <= 0.04045 ? value / 12.92 : Math.Pow((value + 0.055) / 1.055, 2.4); }
        public void Dispose() { }
    }
    readonly object gate = new object();
    readonly AutoResetEvent available = new AutoResetEvent(false);
    readonly Func<Request, Frame> capture;
    Thread worker;
    Request pending;
    Frame completed;
    int session;
    bool active, disposed;
    long requestedAt;
    public string LastError { get; private set; }
    public TokcatRadialBackdropCapture() : this(CaptureDesktop) { }
    public TokcatRadialBackdropCapture(Func<Request, Frame> capture) { this.capture = capture; }
    public void Begin()
    {
        lock (gate)
        {
            if (disposed) return;
            session++; active = true; requestedAt = 0; LastError = null;
            pending = null; if (completed != null) { completed.Dispose(); completed = null; }
            if (worker == null) { worker = new Thread(Run) { IsBackground = true, Name = "tokcat desktop blur" }; worker.Start(); }
        }
    }
    public void Enqueue(Rectangle bounds, Rectangle virtualScreen, Color fallback, IntPtr[] exclusions, bool force)
    {
        lock (gate)
        {
            if (!active || disposed) return;
            long now = Stopwatch.GetTimestamp();
            if (!force && requestedAt != 0 && now - requestedAt < Stopwatch.Frequency * 0.120) return;
            requestedAt = now;
            pending = new Request { Bounds = bounds, VirtualScreen = virtualScreen, Fallback = fallback, Exclusions = exclusions, Session = session };
            available.Set();
        }
    }
    public Frame TakeLatest()
    {
        lock (gate) { var result = completed; completed = null; return result; }
    }
    void Run()
    {
        try
        {
            while (true)
            {
                available.WaitOne();
                Request request;
                lock (gate) { if (disposed) return; request = pending; pending = null; }
                if (request == null) continue;
                Frame frame = null;
                try { frame = capture(request); }
                catch (Exception error)
                {
                    if (!(error is System.ComponentModel.Win32Exception) && !(error is ExternalException) && !(error is ArgumentException)) throw;
                    lock (gate) LastError = error.Message;
                }
                lock (gate)
                {
                    if (frame != null && active && !disposed && request.Session == session)
                    { if (completed != null) completed.Dispose(); completed = frame; frame = null; }
                    if (pending != null) available.Set();
                }
                if (frame != null) frame.Dispose();
            }
        }
        finally { available.Dispose(); }
    }
    [DllImport("user32.dll")] static extern bool SetWindowDisplayAffinity(IntPtr handle, uint affinity);
    [DllImport("dwmapi.dll")] static extern int DwmFlush();
    // Use the same reduction for the live sample grid and preview wallpaper.
    internal const int Grid = 3;
    internal static Frame Sample(Bitmap image, Rectangle bounds)
    {
        var cells = new Color[Grid * Grid];
        const int samples = 8, side = Grid * samples, count = samples * samples;
        int width = image.Width, height = image.Height;
        int red = 0, green = 0, blue = 0;
        for (int row = 0; row < Grid; row++)
        for (int col = 0; col < Grid; col++)
        {
            int r = 0, g = 0, b = 0;
            for (int y = 0; y < samples; y++)
            for (int x = 0; x < samples; x++)
            {
                Color c = image.GetPixel(((col * samples + x) * 2 + 1) * width / (2 * side),
                    ((row * samples + y) * 2 + 1) * height / (2 * side));
                r += c.R; g += c.G; b += c.B;
            }
            cells[row * Grid + col] = Color.FromArgb(r / count, g / count, b / count);
            red += r / count; green += g / count; blue += b / count;
        }
        return new Frame(Color.FromArgb(red / cells.Length, green / cells.Length, blue / cells.Length), bounds, cells);
    }
    static Frame CaptureDesktop(Request request)
    {
        var handles = request.Exclusions ?? new IntPtr[0];
        try
        {
            foreach (var handle in handles)
                if (!SetWindowDisplayAffinity(handle, 0x11)) throw new System.ComponentModel.Win32Exception();
            if (handles.Length > 0) DwmFlush();
            const int patch = 32;
            using (var source = new Bitmap(patch * Grid, patch * Grid, PixelFormat.Format32bppArgb))
            {
                using (var g = Graphics.FromImage(source))
                {
                    g.Clear(request.Fallback);
                    var bounds = request.Bounds;
                    for (int row = 0; row < Grid; row++)
                    for (int col = 0; col < Grid; col++)
                    {
                        int cx = bounds.Left + (2 * col + 1) * bounds.Width / (2 * Grid);
                        int cy = bounds.Top + (2 * row + 1) * bounds.Height / (2 * Grid);
                        var rectangle = new Rectangle(cx - patch / 2, cy - patch / 2, patch, patch);
                        var visible = Rectangle.Intersect(rectangle, request.VirtualScreen);
                        if (visible.Width > 0 && visible.Height > 0)
                            g.CopyFromScreen(visible.Location, new Point(col * patch + visible.X - rectangle.X,
                                row * patch + visible.Y - rectangle.Y), visible.Size);
                    }
                }
                return Sample(source, request.Bounds);
            }
        }
        finally { foreach (var handle in handles) SetWindowDisplayAffinity(handle, 0); }
    }
    public void Stop()
    {
        lock (gate) { active = false; session++; pending = null; if (completed != null) { completed.Dispose(); completed = null; } }
    }
    public void Dispose()
    {
        lock (gate)
        {
            if (disposed) return;
            active = false; disposed = true; session++; pending = null;
            if (completed != null) { completed.Dispose(); completed = null; }
            if (worker != null) available.Set(); else available.Dispose();
        }
    }
}
