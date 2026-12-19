using System;
using System.Collections;
using System.Collections.Generic;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Automation;
using System.Windows.Forms;
using Microsoft.Win32;

// A real WS_CHILD window owned by Explorer's taskbar. No top-level overlay.
public sealed class TokcatTaskbarWidget : NativeWindow, IDisposable {
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; public Rectangle Rect { get { return Rectangle.FromLTRB(Left, Top, Right, Bottom); } } }
    [StructLayout(LayoutKind.Sequential)] struct PAINTSTRUCT { public IntPtr Hdc; public int Erase; public RECT Paint; public int Restore, IncUpdate; [MarshalAs(UnmanagedType.ByValArray, SizeConst=32)] public byte[] Reserved; }
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder text, int count);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool SetWindowText(IntPtr h, string text);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, System.Text.StringBuilder text, int count);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT rect);
    [DllImport("user32.dll")] static extern IntPtr GetParent(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int command);
    [StructLayout(LayoutKind.Sequential)] struct BlendFunction { public byte Operation, Flags, Opacity, Format; }
    [DllImport("user32.dll")] static extern bool UpdateLayeredWindow(IntPtr window, IntPtr destination, IntPtr position,
        ref Size size, IntPtr source, ref Point origin, uint colorKey, ref BlendFunction blend, uint flags);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr value);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr value);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("user32.dll")] static extern bool InvalidateRect(IntPtr h, IntPtr rect, bool erase);
    [DllImport("user32.dll")] static extern IntPtr BeginPaint(IntPtr h, out PAINTSTRUCT paint);
    [DllImport("user32.dll")] static extern bool EndPaint(IntPtr h, ref PAINTSTRUCT paint);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
    const int WS_CHILD = 0x40000000, WS_CLIPSIBLINGS = 0x04000000;
    sealed class Layout { public IntPtr Host; public Rectangle Bounds; public Rectangle[] Occupied; public uint Dpi; public DateTime At; public string Error; }
    readonly object gate = new object();
    readonly ManualResetEvent stop = new ManualResetEvent(false);
    readonly System.Windows.Forms.Timer timer;
    Layout latest;
    volatile bool enabled, disposed;
    bool started;
    sealed class Readout {
        public readonly string Text, Sample;
        public readonly bool Network;
        public Readout(string text, string sample = null, bool network = false) {
            Text = text ?? ""; Sample = sample ?? Text; Network = network;
        }
    }
    sealed class Column {
        public readonly Readout Top, Bottom;
        public Column(Readout top, Readout bottom) { Top = top; Bottom = bottom; }
    }
    readonly Color transparent = Color.FromArgb(1,0,1);
    Column[] columns = { new Column(new Readout("tokcat"), new Readout("")) };
    Bitmap textBitmap;
    readonly Bitmap measureBitmap = new Bitmap(1,1);
    readonly Graphics measureGraphics;
    string textSignature;
    int inkTop, inkBottom;
    string[] states = new string[0];
    bool[] dimmed = new bool[0];
    public ContextMenuStrip Menu { get; set; }
    public event EventHandler Clicked;
    public event EventHandler NetworkDoubleClicked;
    bool skipRelease;
    public string Status { get; private set; }
    public bool Embedded { get { return Handle != IntPtr.Zero && GetParent(Handle) == PrimaryTaskbar && IsWindowVisible(Handle); } }
    public static IntPtr PrimaryTaskbar { get { return FindWindow("Shell_TrayWnd", null); } }
    public static string Caption(IntPtr h) { var text=new System.Text.StringBuilder(1024); GetWindowText(h,text,text.Capacity); return text.ToString(); }
    public static IntPtr FindEmbeddedWidget() { IntPtr h=IntPtr.Zero; var parent=PrimaryTaskbar; while(parent!=IntPtr.Zero && (h=FindWindowEx(parent,h,null,null))!=IntPtr.Zero) if(Caption(h).StartsWith("tokcat: ",StringComparison.Ordinal)) return h; return IntPtr.Zero; }
    public static Rectangle BoundsOf(IntPtr h) { RECT r; return h!=IntPtr.Zero && GetWindowRect(h,out r) ? r.Rect : Rectangle.Empty; }
    public IntPtr ParentHandle { get { return Handle == IntPtr.Zero ? IntPtr.Zero : GetParent(Handle); } }
    public bool Visible { get { return Handle != IntPtr.Zero && IsWindowVisible(Handle); } }
    public bool OverlapsButtons { get { Layout layout; lock(gate) { layout=latest; } var rect=WindowBounds; if(layout==null || layout.Occupied==null) return false; foreach(var button in layout.Occupied) if(rect.IntersectsWith(button)) return true; return false; } }
    public Rectangle WindowBounds { get { RECT r; return Handle != IntPtr.Zero && GetWindowRect(Handle, out r) ? r.Rect : Rectangle.Empty; } }
    public static Rectangle TaskbarBounds { get { RECT r; return GetWindowRect(PrimaryTaskbar, out r) ? r.Rect : Rectangle.Empty; } }
    public static void EnableDpiAwareness() { try { SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch (EntryPointNotFoundException) {} }

    public TokcatTaskbarWidget() {
        measureGraphics=Graphics.FromImage(measureBitmap);
        timer = new System.Windows.Forms.Timer(); timer.Interval = 750;
        timer.Tick += delegate { RefreshAttachment(); };
        Status = "Waiting for taskbar layout";
    }
    public void SetEnabled(bool value) {
        enabled = value;
        if (value && !started) {
            started = true; var thread = new Thread(Observe); thread.IsBackground = true; thread.Name = "tokcat taskbar layout"; thread.SetApartmentState(ApartmentState.MTA); thread.Start();
        }
        if (value) { timer.Start(); RefreshAttachment(); }
        else { timer.Stop(); if (Handle != IntPtr.Zero) ShowWindow(Handle, 0); Status = "Hidden"; }
    }
    public void SetContent(string[] dots, string line1, string line2) {
        states = dots ?? new string[0]; columns = new Column[] { new Column(new Readout(line1), new Readout(line2)) }; ContentChanged();
    }
    public void SetDotDimming(bool[] values) {
        dimmed=values??new bool[0];
        if(Handle!=IntPtr.Zero) InvalidateRect(Handle,IntPtr.Zero,false);
    }
    public void SetMetricColumns(string[] dots, string[] rows, IDictionary values) {
        states = dots ?? new string[0];
        var next = new List<Column>();
        for (int index = 0; index + 1 < rows.Length; index += 2) {
            var top = MetricReadout(rows[index], values);
            var bottom = MetricReadout(rows[index + 1], values);
            if (top.Sample.Length != 0 || bottom.Sample.Length != 0) next.Add(new Column(top, bottom));
        }
        columns = next.ToArray();
        ContentChanged();
    }
    static Readout MetricReadout(string key, IDictionary values) {
        var value = key == null ? "" : Convert.ToString(values[key]);
        switch (key) {
            case "Output": return new Readout(value, "999999 tok/s");
            case "Weekly": return new Readout("wk " + value, "wk 100%");
            case "FiveHour": return new Readout("5h " + value, "5h 100%");
            case "Cpu": return new Readout("CPU " + value, "CPU 100%");
            case "Gpu": return new Readout("GPU " + value, "GPU 100%");
            case "Memory": return new Readout("MEM " + value, "MEM 100%");
            case "Upload": return new Readout("\u2191: " + value, null, true);
            case "Download": return new Readout("\u2193: " + value, null, true);
            default: return new Readout("");
        }
    }
    string ContentCaption() { var values=new List<string>(); foreach(var c in columns) values.Add(c.Top.Text+" / "+c.Bottom.Text); return "tokcat: "+string.Join(" | ",values.ToArray()); }
    void ContentChanged() {
        if (Handle != IntPtr.Zero) { SetWindowText(Handle,ContentCaption()); InvalidateRect(Handle, IntPtr.Zero, false); }
        if(enabled) RefreshAttachment();
    }
    int DotsWidth(float scale) { int count=Math.Min(6,states.Length); return (int)((count>3?25:count>0?14:0)*scale) + (states.Length>6?(int)(25*scale):0); }
    int FirstColumn(float scale) { return DotsWidth(scale)+(int)(4*scale); }
    int Measure(string text,Font font) { return TextRenderer.MeasureText(measureGraphics,text??"",font,Size.Empty,TextFormatFlags.NoPadding|TextFormatFlags.SingleLine|TextFormatFlags.NoPrefix).Width; }
    int NetworkLabelWidth(Font font) { return Math.Max(Measure("\u2191:",font),Measure("\u2193:",font)); }
    int NetworkSpace(Font font) { return Math.Max(Measure(" ",font),(int)Math.Ceiling(font.Size/4)); }
    int NetworkNumberWidth(Font font) { return Math.Max(Measure("99.9",font),Measure("1023",font)); }
    int NetworkUnitWidth(Font font) { return Math.Max(Measure("K/s",font),Math.Max(Measure("M/s",font),Measure("G/s",font))); }
    int NetworkWidth(Font font) { return NetworkLabelWidth(font)+2*NetworkSpace(font)+NetworkNumberWidth(font)+NetworkUnitWidth(font); }
    int RowWidth(Readout row, Font font) { return row.Network ? NetworkWidth(font) : Measure(row.Sample, font); }
    int ColumnWidth(Column column, Font font) { return Math.Max(RowWidth(column.Top, font), RowWidth(column.Bottom, font)); }
    void DrawReadout(Graphics graphics, Readout row, Font font, Rectangle bounds, Color foreground, Color background, TextFormatFlags flags) {
        if (row.Text.Length == 0) return;
        if (row.Network) {
            int width = NetworkWidth(font);
            DrawNetworkLine(graphics, row.Text, font, new Rectangle(bounds.Left + (bounds.Width - width) / 2, bounds.Top, width, bounds.Height), foreground, background, flags);
            return;
        }
        flags |= TextFormatFlags.HorizontalCenter;
        int measured = Measure(row.Text, font);
        if (measured <= bounds.Width) TextRenderer.DrawText(graphics, row.Text, font, bounds, foreground, background, flags);
        else {
            using (var fitted = new Font(font.FontFamily, Math.Max(1f, font.Size * (bounds.Width - 2) / measured), font.Style, font.Unit))
                TextRenderer.DrawText(graphics, row.Text, fitted, bounds, foreground, background, flags);
        }
    }
    void DrawNetworkLine(Graphics g,string text,Font font,Rectangle rect,Color foreground,Color background,TextFormatFlags flags) {
        int label=NetworkLabelWidth(font),space=NetworkSpace(font),number=NetworkNumberWidth(font),unit=NetworkUnitWidth(font);
        string value=text.Length>=3?text.Substring(3):text; int separator=value.LastIndexOf(' ');
        string digits=separator<0?value:value.Substring(0,separator),suffix=separator<0?"":value.Substring(separator+1);
        TextRenderer.DrawText(g,text.Length>=2?text.Substring(0,2):"",font,new Rectangle(rect.Left,rect.Top,label,rect.Height),foreground,background,flags);
        TextRenderer.DrawText(g,digits,font,new Rectangle(rect.Left+label+space,rect.Top,number,rect.Height),foreground,background,flags|TextFormatFlags.Right);
        TextRenderer.DrawText(g,suffix,font,new Rectangle(rect.Left+label+space+number+space,rect.Top,unit,rect.Height),foreground,background,flags);
    }
    public static Font CreateTextFont(uint dpi) { return new Font("Segoe UI",12*(dpi==0?96:dpi)/96f,FontStyle.Bold,GraphicsUnit.Pixel); }
    public int PreferredWidth(uint dpi) {
        float scale=(dpi==0?96:dpi)/96f; int width=FirstColumn(scale);
        using(var font=CreateTextFont(dpi)) for(int i=0;i<columns.Length;i++) width+=ColumnWidth(columns[i],font)+(int)((i==columns.Length-1?2:4)*scale);
        return Math.Max((int)(100*scale),width);
    }

    // Rectangles are physical screen coordinates; supports negative monitor origins.
    // Do not resize Explorer's windows or cover occupied buttons to make room.
    public static Rectangle FindSlot(Rectangle bar, Rectangle[] occupied, int wanted, int minimum, int margin) {
        if (bar.Height < 20 || bar.Width < bar.Height || minimum <= 0) return Rectangle.Empty;
        var blocks = new List<Rectangle>();
        foreach (var r in occupied ?? new Rectangle[0]) {
            if (!bar.IntersectsWith(r) || r.Width <= 0) continue;
            blocks.Add(Rectangle.FromLTRB(Math.Max(bar.Left, r.Left-margin), bar.Top, Math.Min(bar.Right, r.Right+margin), bar.Bottom));
        }
        blocks.Sort(delegate(Rectangle a, Rectangle b) { return a.Left.CompareTo(b.Left); });
        int left = bar.Left + margin; Rectangle result = Rectangle.Empty;
        foreach (var block in blocks) {
            if (block.Left-left >= minimum) { int width = Math.Min(wanted, block.Left-left); result = new Rectangle(block.Left-width, bar.Top, width, bar.Height); }
            left = Math.Max(left, block.Right);
        }
        if (bar.Right-margin-left >= minimum) { int width = Math.Min(wanted, bar.Right-margin-left); result = new Rectangle(bar.Right-margin-width, bar.Top, width, bar.Height); }
        return result;
    }
    void Observe() {
        EnableDpiAwareness();
        try {
            do {
                if (!enabled) { if(stop.WaitOne(750)) break; continue; }
                var layout = new Layout { At=DateTime.UtcNow, Error="Taskbar unavailable" };
                try {
                    layout.Host = PrimaryTaskbar; RECT rect;
                    if (layout.Host != IntPtr.Zero && GetWindowRect(layout.Host, out rect)) {
                        layout.Bounds = rect.Rect; layout.Dpi = GetDpiForWindow(layout.Host); if (layout.Dpi == 0) layout.Dpi = 96;
                        var blocks = new List<Rectangle>();
                        var root = AutomationElement.FromHandle(layout.Host);
                        var condition = new OrCondition(new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button), new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem));
                        foreach (AutomationElement element in root.FindAll(TreeScope.Descendants, condition)) {
                            try {
                                var current = element.Current; var b = current.BoundingRectangle;
                                if (!current.IsOffscreen && !b.IsEmpty && b.Width > 0 && b.Height > 0) blocks.Add(Rectangle.FromLTRB((int)b.Left, (int)b.Top, (int)Math.Ceiling(b.Right), (int)Math.Ceiling(b.Bottom)));
                            } catch (ElementNotAvailableException) {}
                        }
                        IntPtr tray = FindWindowEx(layout.Host, IntPtr.Zero, "TrayNotifyWnd", null);
                        if (tray != IntPtr.Zero && GetWindowRect(tray, out rect)) blocks.Add(rect.Rect);
                        // Respect other native taskbar widgets (for example TrafficMonitor).
                        IntPtr child=IntPtr.Zero;
                        while ((child=FindWindowEx(layout.Host,child,null,null))!=IntPtr.Zero) {
                            if (child==Handle || !IsWindowVisible(child) || !GetWindowRect(child,out rect)) continue;
                            var cls=new System.Text.StringBuilder(256); GetClassName(child,cls,cls.Capacity);
                            string name=cls.ToString();
                            if (name=="ReBarWindow32" || name=="MSTaskSwWClass" || name=="MSTaskListWClass" || name=="Windows.UI.Composition.DesktopWindowContentBridge" || name=="XamlExplorerHostIslandWindow") continue;
                            if(rect.Rect.Width<layout.Bounds.Width*0.7 && rect.Rect.Height<=layout.Bounds.Height+4) blocks.Add(rect.Rect);
                        }
                        // If accessibility returns no buttons, do not guess an empty taskbar.
                        if (blocks.Count > 0) { layout.Occupied = blocks.ToArray(); layout.Error = null; }
                        else layout.Error = "Taskbar layout unavailable";
                    }
                } catch (Exception ex) { layout.Error = ex.GetType().Name; }
                lock (gate) { latest = layout; }
            } while (!stop.WaitOne(3000));
        } finally { stop.Dispose(); }
    }
    public void RefreshAttachment() {
        if (!enabled || disposed) return;
        Layout layout; lock (gate) { layout = latest; }
        if (layout == null || layout.Error != null || (DateTime.UtcNow-layout.At).TotalSeconds > 8 || !IsWindow(layout.Host) || PrimaryTaskbar != layout.Host) {
            if (Handle != IntPtr.Zero) ShowWindow(Handle, 0);
            Status = layout == null ? "Waiting for taskbar layout" : layout.Error ?? "Taskbar layout expired"; return;
        }
        double scale = layout.Dpi/96.0;
        int width=PreferredWidth(layout.Dpi);
        var slot = FindSlot(layout.Bounds, layout.Occupied, width, width, (int)Math.Ceiling(8*scale));
        if (slot.IsEmpty) { if (Handle != IntPtr.Zero) ShowWindow(Handle, 0); Status = "No free taskbar space"; return; }
        try { Attach(layout.Host, new Rectangle(slot.Left-layout.Bounds.Left, slot.Top-layout.Bounds.Top, slot.Width, slot.Height)); }
        catch (Exception ex) { if (Handle!=IntPtr.Zero) ShowWindow(Handle,0); Status="Taskbar embedding failed: "+ex.GetType().Name; }
    }
    void Attach(IntPtr parent, Rectangle clientBounds) {
        if (Handle != IntPtr.Zero && GetParent(Handle) != parent) DestroyHandle();
        if (Handle == IntPtr.Zero) {
            const int CS_DBLCLKS = 0x0008;
            CreateHandle(new CreateParams { Caption="tokcat taskbar", Parent=parent, ClassStyle=CS_DBLCLKS,
                Style=WS_CHILD|WS_CLIPSIBLINGS, ExStyle=0x08080080 });
        }
        SetWindowText(Handle,ContentCaption());
        if (GetParent(Handle) != parent) { ShowWindow(Handle, 0); Status="Taskbar embedding failed"; return; }
        if (!SetWindowPos(Handle, IntPtr.Zero, clientBounds.X, clientBounds.Y, clientBounds.Width, clientBounds.Height, 0x0010|0x0040)) { Status="Taskbar positioning failed"; ShowWindow(Handle, 0); return; }
        Status="Embedded"; InvalidateRect(Handle, IntPtr.Zero, false);
    }
    public void AttachForTest(IntPtr parent, Rectangle bounds) { Attach(parent, bounds); }
    public bool IsNetworkMetric(Point point, Size bounds, uint dpi) {
        if (!new Rectangle(Point.Empty,bounds).Contains(point)) return false;
        float scale=(dpi==0?96:dpi)/96f;
        int gap=(int)(4*scale), left=FirstColumn(scale);
        using (var font=CreateTextFont(dpi)) {
            foreach (var column in columns) {
                int right=left+ColumnWidth(column,font);
                if (point.X>=left-gap/2 && point.X<right+(gap+1)/2)
                    return (point.Y<bounds.Height/2 ? column.Top : column.Bottom).Network;
                left=right+gap;
            }
        }
        return false;
    }
    // Color-keyed pixels let mouse events fall through to Explorer. Keep the
    // background at 1/255 opacity so spaces between glyphs also accept input.
    void PaintLayer(Size size, uint dpi) {
        if (size.Width<=0 || size.Height<=0) return;
        using (var bitmap=new Bitmap(size.Width,size.Height,System.Drawing.Imaging.PixelFormat.Format32bppPArgb)) {
            using (var g=Graphics.FromImage(bitmap)) {
                g.Clear(Color.FromArgb(1,0,0,0));
                Paint(g,size,dpi);
            }
            IntPtr dc=CreateCompatibleDC(IntPtr.Zero);
            if (dc==IntPtr.Zero) return;
            try {
                IntPtr image=bitmap.GetHbitmap(Color.FromArgb(0));
                IntPtr previous=SelectObject(dc,image);
                try {
                    var origin=Point.Empty;
                    var blend=new BlendFunction { Opacity=255, Format=1 }; // AC_SRC_ALPHA
                    if (!UpdateLayeredWindow(Handle,IntPtr.Zero,IntPtr.Zero,ref size,dc,ref origin,0,ref blend,2))
                        Status="Taskbar rendering failed";
                } finally { SelectObject(dc,previous); DeleteObject(image); }
            } finally { DeleteDC(dc); }
        }
    }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x000F) {
            PAINTSTRUCT paint; BeginPaint(Handle, out paint);
            try { PaintLayer(WindowBounds.Size,GetDpiForWindow(Handle)); } finally { EndPaint(Handle, ref paint); }
            m.Result=IntPtr.Zero; return;
        }
        if (m.Msg == 0x0014) { m.Result=new IntPtr(1); return; }
        if (m.Msg == 0x0201) skipRelease=false; // WM_LBUTTONDOWN
        if (m.Msg == 0x0203) { // WM_LBUTTONDBLCLK, followed by a second button-up
            int coordinates=unchecked((int)m.LParam.ToInt64());
            var point=new Point((short)coordinates,(short)(coordinates>>16));
            var handler=NetworkDoubleClicked;
            skipRelease=handler!=null && IsNetworkMetric(point,WindowBounds.Size,GetDpiForWindow(Handle));
            if (skipRelease) handler(this,EventArgs.Empty);
            m.Result=IntPtr.Zero; return;
        }
        if (m.Msg == 0x0202) {
            var handler=Clicked;
            if (!skipRelease && handler!=null) handler(this,EventArgs.Empty);
            skipRelease=false; m.Result=IntPtr.Zero; return;
        }
        if (m.Msg == 0x0205) { Point p; if (Menu!=null && GetCursorPos(out p)) Menu.Show(p); m.Result=IntPtr.Zero; return; }
        if (m.Msg == 0x0021) { m.Result=new IntPtr(3); return; } // MA_NOACTIVATE
        base.WndProc(ref m);
    }
    static bool UseLightTheme() {
        try {
            using(var key=Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                return key!=null && Convert.ToInt32(key.GetValue("SystemUsesLightTheme",0))!=0;
        } catch { return false; }
    }
    public Bitmap RenderPreview(uint dpi) { return RenderPreview(dpi, UseLightTheme()); }
    public Bitmap RenderPreview(uint dpi, bool light) {
        var bitmap = new Bitmap(PreferredWidth(dpi), (int)(48*(dpi==0?96:dpi)/96.0));
        using(var graphics = Graphics.FromImage(bitmap)) Paint(graphics, bitmap.Size, dpi, light);
        bitmap.MakeTransparent(transparent);
        return bitmap;
    }
    void Paint(Graphics g, Size bounds, uint dpi, bool? previewTheme = null) {
        if (bounds.IsEmpty) return; float scale=(dpi==0?96:dpi)/96f;
        bool light = previewTheme ?? UseLightTheme();
        var background=transparent; var foreground=light?Color.FromArgb(20,20,20):Color.White;
        int left=FirstColumn(scale), padding=(int)(3*scale); int half=bounds.Height/2;
        string signature=ContentCaption()+"|"+bounds+"|"+dpi+"|"+left+"|"+light;
        if(textBitmap==null || signature!=textSignature) {
            if(textBitmap!=null) textBitmap.Dispose(); textBitmap=new Bitmap(bounds.Width,bounds.Height); textSignature=signature;
            using(var textGraphics=Graphics.FromImage(textBitmap)) using(var font=CreateTextFont(dpi)) {
                textGraphics.Clear(background);
                var flags=TextFormatFlags.NoPadding|TextFormatFlags.EndEllipsis|TextFormatFlags.SingleLine|TextFormatFlags.VerticalCenter|TextFormatFlags.NoPrefix;
                foreach(var c in columns) {
                    int width=ColumnWidth(c,font);
                    var upper=new Rectangle(left,padding,width,half-padding); var lower=new Rectangle(left,half,width,half-padding);
                    DrawReadout(textGraphics,c.Top,font,upper,foreground,background,flags);
                    DrawReadout(textGraphics,c.Bottom,font,lower,foreground,background,flags);
                    left+=width+(int)(4*scale);
                }
            }
            inkTop=bounds.Height; inkBottom=-1;
            // Align dots with rendered glyphs, rather than the font's line-box padding.
            for(int y=0;y<bounds.Height;y++) for(int x=FirstColumn(scale);x<bounds.Width;x++) {
                if(textBitmap.GetPixel(x,y).ToArgb()!=background.ToArgb()) { inkTop=Math.Min(inkTop,y); inkBottom=Math.Max(inkBottom,y); break; }
            }
            if(inkBottom<inkTop) { inkTop=padding; inkBottom=bounds.Height-padding-1; }
            textBitmap.MakeTransparent(transparent);
        }
        g.DrawImageUnscaled(textBitmap,0,0); g.SmoothingMode=System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        int shown=Math.Min(6,states.Length);
        int diameter=Math.Max(3,Math.Min((int)Math.Round(9*scale),(int)Math.Floor((inkBottom-inkTop+1-2*scale)/3f)));
        for (int i=0;i<shown;i++) {
            var color=Color.Gray; switch(states[i]) { case "running":color=Color.Goldenrod;break;case "waiting":case "approval":color=Color.OrangeRed;break;case "failed":color=Color.Red;break;case "stalled":color=Color.DarkOrange;break;case "completed":color=Color.ForestGreen;break; }
            // Fixed top, middle, bottom slots match the macOS task-dot order.
            float y=inkTop+(float)Math.Round((inkBottom-inkTop+1-diameter)*(i%3)/2.0);
            if(i<dimmed.Length && dimmed[i]) color=Color.FromArgb(51,color);
            using(var brush=new SolidBrush(color)) g.FillEllipse(brush,(float)Math.Round((3+(i/3)*11)*scale)+0.5f,y,diameter-1,diameter-1);
        }
        if(states.Length>6) using(var font=CreateTextFont(dpi)) {
            var flags=TextFormatFlags.NoPadding|TextFormatFlags.EndEllipsis|TextFormatFlags.SingleLine|TextFormatFlags.VerticalCenter|TextFormatFlags.NoPrefix;
            TextRenderer.DrawText(g,"+"+(states.Length-6),font,new Rectangle((int)(25*scale),0,(int)(25*scale),bounds.Height),foreground,background,flags);
        }
    }
    public void Dispose() { if (disposed) return; disposed=true; timer.Stop(); timer.Dispose(); if(started) stop.Set(); else stop.Dispose(); if(Handle!=IntPtr.Zero) DestroyHandle(); if(textBitmap!=null) textBitmap.Dispose(); measureGraphics.Dispose(); measureBitmap.Dispose(); }
}
