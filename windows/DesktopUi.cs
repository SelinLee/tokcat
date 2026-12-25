using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;
using Microsoft.Win32;

// Code-only WinForms UI: no web runtime, icon font, or external asset dependency.
// Keep this source compatible with the Windows PowerShell 5.1 C# compiler.
public static class TokcatUi
{
    public static Icon ApplicationIcon { get; set; }
    public static readonly bool Dark = IsDark();
    public static readonly Color Background = Palette("#17151C", "#F6F3EE", SystemColors.Window);
    public static readonly Color Surface = Palette("#25222D", "#FFFFFF", SystemColors.Window);
    public static readonly Color Text = Palette("#F5F2F7", "#1F1A26", SystemColors.WindowText);
    public static readonly Color Secondary = Palette("#BDB5CC", "#544D61", SystemColors.WindowText);
    public static readonly Color Border = Palette("#443E50", "#E2DDE7", SystemColors.WindowFrame);
    public static readonly Color Accent = Palette("#91A9FF", "#4965CC", SystemColors.WindowText);
    public static readonly Color Selection = Palette("#34324B", "#EDF0FF", SystemColors.Control);

    static Color Palette(string dark, string light, Color highContrast)
    {
        return SystemInformation.HighContrast ? highContrast : ColorTranslator.FromHtml(Dark ? dark : light);
    }

    static bool IsDark()
    {
        if (SystemInformation.HighContrast) return false;
        try
        {
            using (RegistryKey key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                return key != null && Convert.ToInt32(key.GetValue("AppsUseLightTheme", 1)) == 0;
        }
        catch { return false; }
    }

    public static Color StateColor(string state)
    {
        if (SystemInformation.HighContrast) return SystemColors.WindowText;
        switch (state)
        {
            case "running": return ColorTranslator.FromHtml(Dark ? "#E8B857" : "#966300");
            case "waiting": case "approval": return ColorTranslator.FromHtml(Dark ? "#F2A478" : "#B45422");
            case "failed": case "stalled": return ColorTranslator.FromHtml(Dark ? "#F18E95" : "#BB384A");
            case "completed": return ColorTranslator.FromHtml(Dark ? "#83C7A1" : "#237447");
            default: return Secondary;
        }
    }

    public static void StyleWindow(Form form)
    {
        if (ApplicationIcon != null) form.Icon = ApplicationIcon;
        form.AutoScaleDimensions = new SizeF(96, 96);
        form.AutoScaleMode = AutoScaleMode.Dpi;
        form.BackColor = Background; form.ForeColor = Text;
        form.Font = new Font("Microsoft YaHei UI", 9F);
    }

    public static Label Label(string text, float size, Color color)
    {
        return new Label { Text = text, AutoSize = false, ForeColor = color,
            Font = new Font("Microsoft YaHei UI", size), BackColor = Color.Transparent };
    }

    public static Button Button(string text, string icon, bool primary)
    {
        Button button = new Button { Text = text, Height = 34, Width = 128, FlatStyle = FlatStyle.Flat,
            BackColor = primary ? Selection : Surface, ForeColor = primary ? Accent : Text,
            TextImageRelation = TextImageRelation.ImageBeforeText, ImageAlign = ContentAlignment.MiddleCenter,
            Cursor = Cursors.Hand, AccessibleName = text, Margin = new Padding(0, 0, 8, 0) };
        button.FlatAppearance.BorderColor = Border;
        button.FlatAppearance.MouseOverBackColor = Selection;
        Image image = Icon(icon, primary ? Accent : Secondary, 18);
        button.Image = image;
        button.Disposed += delegate { image.Dispose(); };
        return button;
    }

    public static void StyleList(ListView list)
    {
        list.View = View.Details; list.FullRowSelect = true; list.HideSelection = false;
        list.GridLines = false; list.BorderStyle = BorderStyle.None;
        list.BackColor = Surface; list.ForeColor = Text;
        list.Font = new Font("Microsoft YaHei UI", 9F);
        list.AccessibleName = "任务或用量明细";
        // The image list also provides comfortable row spacing at the current DPI.
        ImageList images = new ImageList { ImageSize = new Size(20, 28), ColorDepth = ColorDepth.Depth32Bit };
        // ImageList defers reading source bitmaps until its native handle exists.
        // Keep them alive for the control's lifetime, including handle recreation.
        List<Bitmap> imageSources = new List<Bitmap>();
        foreach (string state in new[] { "running", "waiting", "approval", "completed", "failed", "stalled", "interrupted", "unknown" })
        {
            Bitmap bitmap = new Bitmap(20, 28);
            imageSources.Add(bitmap);
            using (Graphics graphics = Graphics.FromImage(bitmap))
            using (Bitmap glyph = Icon(state, StateColor(state), 18))
            {
                graphics.DrawImageUnscaled(glyph, 1, 5); images.Images.Add(state, bitmap);
            }
        }
        list.SmallImageList = images;
        list.Disposed += delegate {
            images.Dispose();
            foreach (Bitmap bitmap in imageSources) bitmap.Dispose();
        };
        list.OwnerDraw = true;
        list.DrawColumnHeader += delegate(object sender, DrawListViewColumnHeaderEventArgs e) {
            using (SolidBrush brush = new SolidBrush(Background)) e.Graphics.FillRectangle(brush, e.Bounds);
            using (Pen pen = new Pen(Border)) e.Graphics.DrawLine(pen, e.Bounds.Left, e.Bounds.Bottom - 1, e.Bounds.Right, e.Bounds.Bottom - 1);
            Rectangle bounds = Rectangle.Inflate(e.Bounds, -8, 0);
            TextRenderer.DrawText(e.Graphics, e.Header.Text, list.Font, bounds, Secondary,
                TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine);
        };
        list.DrawSubItem += delegate(object sender, DrawListViewSubItemEventArgs e) {
            Color background = e.Item.Selected ? Selection : Surface;
            using (SolidBrush brush = new SolidBrush(background)) e.Graphics.FillRectangle(brush, e.Bounds);
            Rectangle bounds = Rectangle.Inflate(e.Bounds, -8, 0);
            if (e.ColumnIndex == 0 && !String.IsNullOrEmpty(e.Item.ImageKey))
            {
                Image glyph = images.Images[e.Item.ImageKey];
                if (glyph != null) e.Graphics.DrawImageUnscaled(glyph, bounds.Left, bounds.Top + (bounds.Height - glyph.Height) / 2);
                bounds.X += 24; bounds.Width -= 24;
            }
            TextFormatFlags align = e.Header.TextAlign == HorizontalAlignment.Right ? TextFormatFlags.Right : TextFormatFlags.Left;
            string content = e.SubItem.Text;
            if (list is TokcatSessionList && e.ColumnIndex == 3 && !String.IsNullOrEmpty(content)) {
                string trimmed = content.TrimEnd('\\','/');
                int separator = Math.Max(trimmed.LastIndexOf('\\'),trimmed.LastIndexOf('/'));
                if (separator >= 0) content = trimmed.Substring(separator+1);
            }
            TextRenderer.DrawText(e.Graphics, content, list.Font, bounds, Text,
                align | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine);
        };
    }

    public static void StyleToolbar(Control toolbar)
    {
        toolbar.BackColor = Background; toolbar.Padding = new Padding(12, 8, 12, 8);
        foreach (Control control in toolbar.Controls)
        {
            control.ForeColor = Text;
            if (control is ComboBox) control.BackColor = Surface;
            Button button = control as Button;
            if (button == null) continue;
            button.FlatStyle = FlatStyle.Flat; button.BackColor = Surface;
            button.FlatAppearance.BorderColor = Border; button.Height = 32;
            button.AccessibleName = button.Text;
        }
    }

    public static Bitmap Icon(string name, Color color, int size)
    {
        Bitmap bitmap = new Bitmap(size, size);
        using (Graphics g = Graphics.FromImage(bitmap))
        using (Pen p = new Pen(color, 1.6F))
        using (SolidBrush brush = new SolidBrush(color))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias; g.ScaleTransform(size / 24F, size / 24F);
            p.StartCap = p.EndCap = LineCap.Round; p.LineJoin = LineJoin.Round;
            switch (name)
            {
                case "cat":
                    g.DrawPolygon(p, new[] { new PointF(4, 12), new PointF(4, 4), new PointF(9, 7), new PointF(15, 7), new PointF(20, 4), new PointF(20, 12), new PointF(19, 18), new PointF(15, 21), new PointF(9, 21), new PointF(5, 18) });
                    g.FillEllipse(brush, 8, 12, 2, 2); g.FillEllipse(brush, 14, 12, 2, 2);
                    g.DrawLine(p, 10, 17, 14, 17); break;
                case "tasks":
                    g.DrawRectangle(p, 4, 4, 16, 16); g.DrawLine(p, 8, 9, 16, 9); g.DrawLine(p, 8, 14, 14, 14); break;
                case "network":
                    g.DrawEllipse(p,3,3,18,18); g.DrawEllipse(p,8,3,8,18);
                    g.DrawLine(p,3,12,21,12); break;
                case "usage":
                    g.DrawLine(p, 5, 20, 20, 20); g.DrawLine(p, 6, 16, 6, 11); g.DrawLine(p, 12, 16, 12, 5); g.DrawLine(p, 18, 16, 18, 8); break;
                case "settings":
                    g.DrawEllipse(p, 7, 7, 10, 10); g.DrawEllipse(p, 10, 10, 4, 4);
                    for (int i = 0; i < 8; i++) { double a = i * Math.PI / 4; g.DrawLine(p, 12 + (float)Math.Cos(a) * 7, 12 + (float)Math.Sin(a) * 7, 12 + (float)Math.Cos(a) * 9, 12 + (float)Math.Sin(a) * 9); } break;
                case "refresh":
                    g.DrawArc(p, 5, 5, 14, 14, 45, 290); g.DrawLines(p, new[] { new Point(19, 4), new Point(19, 10), new Point(13, 10) }); break;
                case "launcher":
                    g.DrawEllipse(p, 4, 3, 12, 12); g.DrawLine(p, 15, 15, 21, 21); break;
                case "folder":
                    g.DrawPolygon(p, new[] { new Point(3, 7), new Point(9, 7), new Point(11, 9), new Point(21, 9), new Point(21, 19), new Point(3, 19) }); break;
                case "conversation":
                    g.DrawPolygon(p, new[] { new Point(4, 4), new Point(20, 4), new Point(20, 16), new Point(10, 16), new Point(5, 20), new Point(5, 16), new Point(4, 16) });
                    g.DrawLine(p, 8, 9, 16, 9); break;
                case "record":
                    g.DrawRectangle(p, 6, 3, 12, 18); g.DrawLine(p, 9, 8, 15, 8); g.DrawLine(p, 9, 12, 15, 12); g.DrawLine(p, 9, 16, 13, 16); break;
                case "taskbar":
                    g.DrawRectangle(p, 3, 5, 18, 15); g.DrawLine(p, 3, 16, 21, 16); g.DrawLine(p, 7, 18, 11, 18); break;
                case "exit":
                    g.DrawArc(p, 5, 5, 14, 15, -55, 290); g.DrawLine(p, 12, 3, 12, 11); break;
                case "completed": case "read":
                    g.DrawEllipse(p, 3, 3, 18, 18); g.DrawLines(p, new[] { new Point(7, 12), new Point(10, 15), new Point(17, 8) }); break;
                case "failed":
                    g.DrawEllipse(p, 3, 3, 18, 18); g.DrawLine(p, 8, 8, 16, 16); g.DrawLine(p, 16, 8, 8, 16); break;
                case "waiting": case "approval":
                    g.DrawEllipse(p, 3, 3, 18, 18); g.DrawLine(p, 12, 7, 12, 13); g.FillEllipse(brush, 11, 16, 2, 2); break;
                case "running": g.DrawArc(p, 4, 4, 16, 16, -75, 290); g.FillEllipse(brush, 16, 3, 4, 4); break;
                case "stalled":
                    g.DrawEllipse(p, 3, 3, 18, 18); g.DrawLine(p, 10, 8, 10, 16); g.DrawLine(p, 14, 8, 14, 16); break;
                default: g.DrawEllipse(p, 5, 5, 14, 14); g.FillEllipse(brush, 11, 11, 2, 2); break;
            }
        }
        return bitmap;
    }
}

public sealed class TokcatSessionList : ListView
{
    public TokcatSessionList() { DoubleBuffered = true; }
}

internal sealed class TokcatNavButton : Button
{
    readonly string glyph;
    bool hover;
    public bool Active;
    public TokcatNavButton(string title, string icon) {
        Text = AccessibleName = title;
        glyph = icon;
        Cursor = Cursors.Hand;
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        BackColor = TokcatUi.Surface;
        MouseEnter += delegate { hover = true; Invalidate(); };
        MouseLeave += delegate { hover = false; Invalidate(); };
    }
    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(TokcatUi.Surface);
        float scale = g.DpiX/96f;
        TokcatPaint.Begin(g,scale);
        float w = Width/scale, h = Height/scale;
        if (Active || hover) TokcatPaint.Box(g,0,0,w,h,11,Active ? TokcatUi.Selection : Color.FromArgb(18,TokcatUi.Accent));
        using (var image = TokcatUi.Icon(glyph,Active ? TokcatUi.Accent : TokcatUi.Secondary,(int)(21*scale)))
            g.DrawImage(image,new RectangleF(13,(h-21)/2,21,21));
        TokcatPaint.Text(g,Text,44,0,w-58,h,14,Active ? TokcatUi.Text : TokcatUi.Secondary,Active);
        if (Active) TokcatPaint.Box(g,w-13,h/2-8,3,16,2,TokcatPaint.Down);
        if (Focused && ShowFocusCues) ControlPaint.DrawFocusRectangle(g,new Rectangle(3,3,(int)w-6,(int)h-6));
    }
}

internal sealed class TokcatSidebar : Panel
{
    readonly Button[] buttons;
    float scale = 1;
    public int Running, Waiting;
    public double? Cpu, Gpu, Memory, Down, Up;
    public bool ShowGpu;
    public TokcatSidebar(params Button[] items) {
        Dock = DockStyle.Left;
        Width = 188;
        DoubleBuffered = ResizeRedraw = true;
        BackColor = TokcatUi.Surface;
        buttons = items;
        Controls.AddRange(items);
        HandleCreated += delegate { using (var g = CreateGraphics()) scale = g.DpiX/96; LayoutRail(); };
        Resize += delegate { LayoutRail(); };
    }
    void LayoutRail() {
        int pad = (int)(12*scale), h = (int)(44*scale);
        for (int i = 0; i < buttons.Length; i++) {
            int top = i < 4 ? (int)((132+i*49)*scale) : Height-(int)((i == 4 ? 100 : 54)*scale);
            buttons[i].SetBounds(pad,top,Width-pad*2,h);
        }
    }
    public void SelectPage(Button selected) {
        foreach (TokcatNavButton button in buttons) {
            button.Active = button == selected;
            button.AccessibleDescription = button.Active ? "当前页面" : "";
            button.Invalidate();
        }
    }
    protected override void OnPaint(PaintEventArgs e) {
        base.OnPaint(e);
        var g = e.Graphics;
        TokcatPaint.Begin(g,scale);
        int w = (int)(Width/scale), h = (int)(Height/scale);
        TokcatPaint.Box(g,17,22,42,42,12,TokcatPaint.Down);
        using (var cat = TokcatUi.Icon("cat",Color.White,(int)(28*scale)))
            g.DrawImage(cat,24,29,28,28);
        TokcatPaint.Text(g,"tokcat",68,15,w-70,32,21,TokcatUi.Text,true);
        TokcatPaint.Text(g,"多 Agent 监控",69,44,w-72,22,11,TokcatUi.Secondary);
        using (var pen = new Pen(TokcatUi.Border)) {
            g.DrawLine(pen,18,85,w-18,85);
            g.DrawLine(pen,18,h-110,w-18,h-110);
            g.DrawLine(pen,w-1,0,w-1,h);
        }
        TokcatPaint.Text(g,"工作台",23,98,w-34,25,12,TokcatUi.Secondary,true);
        int y = h - 120 - (ShowGpu ? 217 : 174);
        if (y > 418) {
            int top = 329 + (y-329-78)/2;
            TokcatPaint.Box(g,14,top,w-28,76,12,Color.FromArgb(20,TokcatPaint.Down));
            using (var p = new Pen(TokcatUi.Border)) g.DrawLine(p,w/2,top+20,w/2,top+56);
            for (int i = 0; i < 2; i++) {
                int cx = 14 + (w-28)*(1+2*i)/4;
                TokcatPaint.Text(g,(i == 0 ? Running : Waiting).ToString(),cx-34,top+8,68,33,21,TokcatUi.Text,true,StringAlignment.Center);
                TokcatPaint.Box(g,cx-24,top+50,6,6,3,i == 0 ? TokcatPaint.Down : TokcatPaint.Up);
                TokcatPaint.Text(g,i == 0 ? "运行中" : "待处理",cx-15,top+40,48,25,12,TokcatUi.Secondary);
            }
        }
        if (y >= 329) {
            TokcatPaint.Text(g,"本机状态",20,y,w-40,22,12,TokcatUi.Secondary,true);
            using (var p = new Pen(TokcatUi.Border)) g.DrawLine(p,83,y+11,w-20,y+11);
            y += 28;
            Metric(g,w,y,"CPU",Cpu,TokcatPaint.Down); y += 43;
            if (ShowGpu) { Metric(g,w,y,"GPU",Gpu,Color.Teal); y += 43; }
            Metric(g,w,y,"内存",Memory,TokcatPaint.Violet);
        }
        else if (h >= 542) {
            string[] labels = { "CPU", "内存", "GPU" };
            double?[] values = { Cpu, Memory, Gpu };
            for (int i = 0; i < (ShowGpu ? 3 : 2); i++) {
                int top = h-178-24*(i+1);
                if (top < 327) break;
                TokcatPaint.Text(g,labels[i],20,top,58,22,12,TokcatUi.Secondary);
                TokcatPaint.Text(g,values[i].HasValue ? values[i].Value.ToString("0")+"%" : "—",w-87,top,68,22,12,TokcatUi.Text,false,StringAlignment.Far);
            }
        }
        for (int i = 0; i < 2; i++) {
            int top = h-179+i*27;
            if (top < 329) continue;
            double? rate = i == 0 ? Down : Up;
            TokcatPaint.Text(g,i == 0 ? "↓ 下载" : "↑ 上传",18,top,52,25,13,i == 0 ? TokcatPaint.Down : TokcatPaint.Up,true);
            TokcatPaint.Text(g,rate.HasValue ? TokcatPaint.Amount(rate.Value) : "—",64,top,w-81,25,12,TokcatUi.Text,false,StringAlignment.Far);
        }
    }
    static void Metric(Graphics g, int w, int y, string name, double? value, Color color) {
        TokcatPaint.Text(g,name,20,y,64,22,13,TokcatUi.Secondary);
        TokcatPaint.Text(g,value.HasValue ? value.Value.ToString("0")+"%" : "—",w-90,y,70,22,13,TokcatUi.Text,false,StringAlignment.Far);
        TokcatPaint.Box(g,20,y+26,w-40,5,3,Color.FromArgb(40,color));
        if (value.HasValue) TokcatPaint.Box(g,20,y+26,(float)((w-40)*value.Value/100),5,3,color);
    }
}

public sealed class TokcatMainWindow : Form
{
    public readonly ListView Sessions = new TokcatSessionList();
    public readonly Label Note = TokcatUi.Label("正在读取本地任务…", 9, TokcatUi.Secondary);
    public readonly Label Quota = TokcatUi.Label("Codex 本地额度：等待记录", 9, TokcatUi.Secondary);
    public readonly TextBox Search = new TextBox();
    public readonly ComboBox SourceFilter = new ComboBox();
    public readonly ComboBox StateFilter = new ComboBox();
    public readonly Button UsageButton = new TokcatNavButton("用量统计", "usage");
    public readonly Button LauncherButton = new TokcatNavButton("快速启动", "launcher");
    public readonly Button LauncherSettingsButton = TokcatUi.Button("启动器设置", "settings", false);
    public readonly Label LauncherStatus = TokcatUi.Label("快速启动", 9, TokcatUi.Secondary);
    public readonly Panel LauncherSettingsHost = new Panel { Dock = DockStyle.Fill, Visible = false };
    public readonly Button StripButton = TokcatUi.Button("隐藏任务栏", "taskbar", false);
    public readonly Button TaskbarLayoutButton = TokcatUi.Button("编辑指标布局", "settings", false);
    public readonly Button QuitButton = new TokcatNavButton("退出 tokcat", "exit");
    public readonly Button RefreshButton = TokcatUi.Button("立即刷新", "refresh", false);
    public readonly Button ConversationButton = TokcatUi.Button("打开对话", "conversation", true);
    public readonly Button ProjectButton = TokcatUi.Button("打开项目", "folder", false);
    public readonly Button RecordButton = TokcatUi.Button("原始记录", "record", false);
    public readonly Button ReadButton = TokcatUi.Button("标记已读", "read", false);
    public readonly CheckBox Cpu = new CheckBox(), Gpu = new CheckBox(), Memory = new CheckBox(), Notifications = new CheckBox(), Taskbar = new CheckBox();
    readonly Label title = TokcatUi.Label("任务总览", 20, TokcatUi.Text);
    readonly Label subtitle = TokcatUi.Label("TASKS  /  本地 Agent 的最近 7 天", 9, TokcatUi.Secondary);
    readonly Label selectionTitle = TokcatUi.Label("选择任务，查看详情", 12, TokcatUi.Text);
    readonly Label selectionMeta = TokcatUi.Label("选中后可阅读对话、打开项目或标记已读。", 9, TokcatUi.Secondary);
    readonly Label empty = TokcatUi.Label("尚未发现任务\n照常使用 Agent，本地记录会自动出现在这里。", 11, TokcatUi.Secondary);
    readonly Label resultCount = TokcatUi.Label("等待本地记录", 9, TokcatUi.Secondary);
    readonly Label[] totals = new Label[4];
    readonly Panel tasks = new Panel(), settings = new Panel();
    readonly Button taskNav = new TokcatNavButton("任务总览", "tasks");
    readonly Button settingsNav = new TokcatNavButton("设置", "settings");
    public readonly Button NetworkButton = new TokcatNavButton("网络流量","network");
    public readonly Panel UsageHost = new Panel { Dock = DockStyle.Fill, Visible = false };
    public readonly TokcatNetworkDashboard Network = new TokcatNetworkDashboard { Dock = DockStyle.Fill, Visible = false };
    readonly TokcatSidebar rail;
    public bool Updating;

    public TokcatMainWindow()
    {
        TokcatUi.StyleWindow(this); Text = "tokcat · Agent 监控";
        ClientSize = new Size(1180, 760); MinimumSize = new Size(900, 600);
        StartPosition = FormStartPosition.CenterScreen; KeyPreview = true;
        rail = new TokcatSidebar(taskNav,UsageButton,NetworkButton,LauncherButton,settingsNav,QuitButton);
        rail.SelectPage(taskNav);
        Panel content = new Panel { Dock = DockStyle.Fill, Padding = new Padding(22, 16, 22, 12) };
        Panel header = new Panel { Dock = DockStyle.Top, Height = 75 };
        title.Font = new Font("Microsoft YaHei UI",17,FontStyle.Bold);
        title.SetBounds(0, 0, 315, 36); subtitle.SetBounds(2, 38, 350, 23);
        Network.Modes.Visible = false; Network.Modes.Size = new Size(234,34);
        header.Controls.AddRange(new Control[] { title, subtitle, RefreshButton, Network.Modes });
        header.Resize += delegate {
            RefreshButton.Left = header.ClientSize.Width - RefreshButton.Width;
            Network.Modes.Left = header.ClientSize.Width - Network.Modes.Width;
            Network.Modes.Top = RefreshButton.Top = (header.Height-Network.Modes.Height)/3;
        };
        Note.Dock = DockStyle.Bottom; Note.Height = 32; Note.Padding = new Padding(0, 9, 0, 0); Note.AutoEllipsis = true;
        tasks.Dock = DockStyle.Fill; settings.Dock = DockStyle.Fill; settings.Visible = false;
        content.Controls.AddRange(new Control[] { tasks, settings, LauncherSettingsHost, UsageHost, Network, Note, header });
        Controls.Add(content); Controls.Add(rail);
        Resize += delegate {
            if (!IsHandleCreated) return;
            float dpi = AutoScaleDimensions.Width/96;
            rail.Width = (int)Math.Max(168*dpi,Math.Min(192*dpi,Math.Round(ClientSize.Width*0.165)));
            Network.WindowMinimized(WindowState == FormWindowState.Minimized);
        };

        TableLayoutPanel cards = new TableLayoutPanel { Dock = DockStyle.Top, Height = 80, ColumnCount = 4, RowCount = 1 };
        string[] names = { "运行中", "需要你处理", "本轮结束", "失败 / 无活动" };
        string[] states = { "running", "waiting", "completed", "failed" };
        for (int i = 0; i < 4; i++)
        {
            cards.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 25));
            Panel card = new Panel { Dock = DockStyle.Fill, BackColor = TokcatUi.Surface, Margin = new Padding(0, 0, i == 3 ? 0 : 10, 12) };
            Label caption = TokcatUi.Label(names[i], 9, TokcatUi.Secondary); caption.SetBounds(14, 8, 140, 22); caption.AutoEllipsis = true;
            card.Resize += delegate { caption.Width = Math.Max(10, card.ClientSize.Width - 28); };
            totals[i] = TokcatUi.Label("—", 20, TokcatUi.StateColor(states[i])); totals[i].SetBounds(14, 29, 140, 34);
            card.Controls.Add(caption); card.Controls.Add(totals[i]); cards.Controls.Add(card, i, 0);
        }
        FlowLayoutPanel filters = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, WrapContents = false, Padding = new Padding(0, 6, 0, 0) };
        Label searchLabel = TokcatUi.Label("搜索", 9, TokcatUi.Secondary); searchLabel.Size = new Size(38, 28); searchLabel.TextAlign = ContentAlignment.MiddleLeft;
        Search.Width = 220; Search.BackColor = TokcatUi.Surface; Search.ForeColor = TokcatUi.Text; Search.AccessibleName = "搜索任务、项目或模型";
        Search.Margin = new Padding(0, 2, 12, 0);
        SourceFilter.DropDownStyle = ComboBoxStyle.DropDownList; SourceFilter.Width = 158; SourceFilter.AccessibleName = "按 Agent 筛选";
        SourceFilter.Items.AddRange(new object[] { "全部 Agent", "Codex", "Codex Work", "Claude Code", "WorkBuddy", "WorkBuddy AI", "DeepSeek Harness", "OpenClaw", "Kimi" }); SourceFilter.SelectedIndex = 0;
        StateFilter.DropDownStyle = ComboBoxStyle.DropDownList; StateFilter.Width = 138; StateFilter.AccessibleName = "按状态筛选";
        StateFilter.Items.AddRange(new object[] { "全部状态", "运行中", "需要你处理", "本轮结束", "失败 / 无活动", "未知 / 中断" }); StateFilter.SelectedIndex = 0;
        SourceFilter.BackColor = StateFilter.BackColor = TokcatUi.Surface; SourceFilter.ForeColor = StateFilter.ForeColor = TokcatUi.Text;
        filters.Controls.AddRange(new Control[] { searchLabel, Search, SourceFilter, StateFilter });
        resultCount.Dock = DockStyle.Top; resultCount.Height = 24;
        Panel table = new Panel { Dock = DockStyle.Fill, BackColor = TokcatUi.Surface, Padding = new Padding(1) };
        TokcatUi.StyleList(Sessions); Sessions.Dock = DockStyle.Fill; Sessions.AccessibleName = "最近七天的 Agent 任务";
        string[] columns = { "状态", "来源", "任务", "项目", "阶段", "模型", "输出量", "输出 tok/s", "最后活动" };
        int[] widths = { 102, 106, 170, 89, 78, 103, 82, 83, 112 };
        for (int i = 0; i < columns.Length; i++) Sessions.Columns.Add(columns[i], widths[i]);
        int baseWidth = 0;
        foreach (int width in widths) baseWidth += width;
        Sessions.ShowItemToolTips = true;
        Sessions.Resize += delegate {
            // Give task and project names the spare space. Narrow windows
            // keep all fields available via the native horizontal scrollbar.
            float scale = Math.Max(1,AutoScaleDimensions.Width/96);
            int extra = Math.Max(0, (int)((Sessions.Width-SystemInformation.VerticalScrollBarWidth-3)/scale)-baseWidth);
            for (int i = 0; i < widths.Length; i++) {
                double weight = i == 2 ? .40 : i == 3 ? .25 : i == 4 || i == 5 ? .12 : i == 8 ? .11 : 0;
                Sessions.Columns[i].Width = (int)((widths[i]+extra*weight)*scale);
            }
        };
        empty.Dock = DockStyle.Fill; empty.TextAlign = ContentAlignment.MiddleCenter;
        table.Controls.Add(Sessions); table.Controls.Add(empty);
        Quota.Dock = DockStyle.Bottom; Quota.Height = 28; Quota.Padding = new Padding(0, 6, 0, 0); Quota.AutoEllipsis = true;
        Panel detail = new Panel { Dock = DockStyle.Bottom, Height = 126, Padding = new Padding(14, 12, 14, 8), BackColor = TokcatUi.Surface };
        selectionTitle.Dock = DockStyle.Top; selectionTitle.Height = 28; selectionTitle.AutoEllipsis = true;
        selectionMeta.Dock = DockStyle.Top; selectionMeta.Height = 40; selectionMeta.AutoEllipsis = true;
        FlowLayoutPanel actions = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 36, WrapContents = false };
        actions.Controls.AddRange(new Control[] { ConversationButton, ProjectButton, RecordButton, ReadButton });
        detail.Controls.Add(selectionMeta); detail.Controls.Add(selectionTitle); detail.Controls.Add(actions);
        tasks.Controls.Add(table); tasks.Controls.Add(Quota); tasks.Controls.Add(detail); tasks.Controls.Add(resultCount); tasks.Controls.Add(filters); tasks.Controls.Add(cards);
        BuildSettings(); SetSelection(null, null, null);
        taskNav.Click += delegate { ShowSettings(false); };
        UsageButton.Click += delegate { ShowUsage(); };
        NetworkButton.Click += delegate { ShowNetwork(); };
        settingsNav.Click += delegate { ShowSettings(true); };
        LauncherButton.Click += delegate { ShowLauncherSettings(); };
        LauncherSettingsButton.Click += delegate { ShowLauncherSettings(); };
        KeyDown += delegate(object sender, KeyEventArgs e) {
            if (e.Control && e.KeyCode == Keys.F) { ShowSettings(false); Search.Focus(); e.SuppressKeyPress = true; }
            if (e.KeyCode == Keys.F5 && tasks.Visible) { RefreshButton.PerformClick(); e.SuppressKeyPress = true; }
            if (e.KeyCode == Keys.Escape && tasks.Visible) { Search.Clear(); SourceFilter.SelectedIndex = StateFilter.SelectedIndex = 0; e.SuppressKeyPress = true; }
        };
    }

    public readonly PictureBox TaskbarPreview = new PictureBox { SizeMode = PictureBoxSizeMode.CenterImage, AccessibleName = "任务栏实时预览" };
    public void UpdatePreview(Bitmap bitmap) {
        Image old = TaskbarPreview.Image;
        TaskbarPreview.Image = bitmap;
        if (old != null) old.Dispose();
    }
    static Panel SettingsCard(string heading) {
        var panel = new Panel { Width = 620, Dock = DockStyle.Fill, BackColor = TokcatUi.Surface, Margin = new Padding(0,0,0,14) };
        Label label = TokcatUi.Label(heading,12,TokcatUi.Text);
        label.Font = new Font(label.Font,FontStyle.Bold);
        label.SetBounds(18,15,240,27);
        panel.Controls.Add(label);
        return panel;
    }
    void BuildSettings()
    {
        settings.AutoScroll = true;
        var grid = new TableLayoutPanel { Dock = DockStyle.Top, Height = 540, ColumnCount = 2, RowCount = 4 };
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,50));
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,50));
        foreach (var height in new [] { 130, 195, 124, 91 }) grid.RowStyles.Add(new RowStyle(SizeType.Absolute,height));
        var preview = SettingsCard("任务栏预览");
        preview.Controls.Add(TaskbarPreview);
        TaskbarPreview.BackColor = TokcatUi.Background;
        TaskbarPreview.SetBounds(18,48,preview.Width-36,54);
        TaskbarPreview.Anchor = AnchorStyles.Left | AnchorStyles.Top | AnchorStyles.Right;
        TaskbarPreview.Disposed += delegate { if (TaskbarPreview.Image != null) TaskbarPreview.Image.Dispose(); };
        grid.Controls.Add(preview,0,0); grid.SetColumnSpan(preview,2);

        var display = SettingsCard("显示与提醒");
        display.Margin = new Padding(0,0,7,14);
        var layout = SettingsCard("指标布局");
        layout.Margin = new Padding(7,0,0,14);
        var checks = new [] { Taskbar, Notifications, Cpu, Gpu, Memory };
        var names = new [] { "显示任务栏监控", "启用任务状态通知", "CPU", "GPU", "内存" };
        for (int i = 0; i < checks.Length; i++) {
            var check = checks[i];
            check.Text = check.AccessibleName = names[i];
            check.ForeColor = TokcatUi.Text;
            if (i < 2) {
                check.SetBounds(20,47+34*i,235,30);
                display.Controls.Add(check);
            } else {
                check.SetBounds(20+82*(i-2),47,78,30);
                layout.Controls.Add(check);
            }
        }
        StripButton.SetBounds(18,128,146,34);
        display.Controls.Add(StripButton);
        var hint = TokcatUi.Label("每列可分别设置上排和下排指标。",9,TokcatUi.Secondary);
        hint.SetBounds(18,83,280,35);
        TaskbarLayoutButton.SetBounds(18,128,155,34);
        layout.Controls.AddRange(new Control[] { hint, TaskbarLayoutButton });
        grid.Controls.Add(display,0,1); grid.Controls.Add(layout,1,1);

        var launcher = SettingsCard("快速启动");
        LauncherStatus.SetBounds(18,51,launcher.Width-206,46);
        LauncherStatus.Anchor = AnchorStyles.Left | AnchorStyles.Top | AnchorStyles.Right;
        LauncherSettingsButton.SetBounds(launcher.Width-171,38,150,34);
        LauncherSettingsButton.Anchor = AnchorStyles.Right | AnchorStyles.Top;
        launcher.Controls.AddRange(new Control[] { LauncherStatus, LauncherSettingsButton });
        grid.Controls.Add(launcher,0,2); grid.SetColumnSpan(launcher,2);
        var help = TokcatUi.Label("关闭主窗口后继续在后台监控。可在左下角退出 tokcat。\n外观跟随启动时的 Windows 主题，GPU 仅在开启后采样。",9,TokcatUi.Secondary);
        help.Dock = DockStyle.Fill;
        grid.Controls.Add(help,0,3); grid.SetColumnSpan(help,2);
        settings.Controls.Add(grid);
    }

    void Navigate(Button page, string heading, string subheading)
    {
        SuspendLayout();
        tasks.Visible = page == taskNav;
        settings.Visible = page == settingsNav;
        LauncherSettingsHost.Visible = page == LauncherButton;
        UsageHost.Visible = page == UsageButton;
        Network.Visible = Network.Modes.Visible = page == NetworkButton;
        RefreshButton.Visible = Note.Visible = page == taskNav;
        title.Text = heading;
        subtitle.Text = subheading;
        rail.SelectPage(page);
        ResumeLayout();
    }
    public void ShowSettings(bool visible) {
        if (visible) Navigate(settingsNav,"设置","SETTINGS  /  任务栏、指标与通知");
        else Navigate(taskNav,"任务总览","TASKS  /  本地 Agent 的最近 7 天");
    }
    public void ShowLauncherSettings() {
        Navigate(LauncherButton,"快速启动","LAUNCHER  /  预览、快捷键、命令与翻译");
    }
    public void ShowNetwork() {
        Network.Modes.Choose(1); // Open the app ranking from both the sidebar and the tray.
        Navigate(NetworkButton,"网络流量","NETWORK");
    }
    public void ShowUsage() { Navigate(UsageButton,"用量统计","USAGE"); }

    public void UpdateMetrics(TokcatSystemMetrics.Snapshot metrics, double? gpu, bool showGpu) {
        rail.Cpu = metrics.CpuPercent;
        rail.Memory = metrics.MemoryPercent;
        rail.Down = metrics.NetworkDown;
        rail.Up = metrics.NetworkUp;
        rail.Gpu = gpu;
        rail.ShowGpu = showGpu;
        if (rail.Visible) rail.Invalidate();
        Network.RefreshData();
    }

    public void SetTotals(int running, int waiting, int completed, int problems)
    {
        rail.Running = running; rail.Waiting = waiting; rail.Invalidate();
        int[] values = { running, waiting, completed, problems };
        for (int i = 0; i < values.Length; i++) totals[i].Text = values[i].ToString();
    }

    public void SetResults(int visible, int total)
    {
        resultCount.Text = "显示 " + visible + " / " + total + " 项任务 · 双击或按 Enter 阅读对话";
        empty.Text = total == 0 ? "尚未发现任务\n照常使用 Agent，本地记录会自动出现在这里。" : "没有匹配的任务\n调整搜索条件，或按 Esc 清除筛选。";
        empty.Visible = visible == 0; if (empty.Visible) empty.BringToFront();
    }

    public void SetSelection(string name, string metadata, string state)
    {
        bool selected = !String.IsNullOrWhiteSpace(name);
        selectionTitle.Text = selected ? name : "选择任务，查看详情";
        selectionMeta.Text = selected ? metadata : "选中后可阅读对话、打开项目或标记已读。";
        selectionTitle.ForeColor = TokcatUi.Text;
        ConversationButton.Enabled = ProjectButton.Enabled = RecordButton.Enabled = ReadButton.Enabled = selected;
    }
}

public sealed class TokcatTaskbarLayoutDialog : Form
{
    sealed class MetricChoice
    {
        public string Key { get; private set; }
        public string Label { get; private set; }
        public MetricChoice(string key, string label) { Key = key; Label = label; }
    }

    static readonly MetricChoice[] Choices = {
        new MetricChoice("", "留空"), new MetricChoice("Output", "总输出速率 · tok/s"),
        new MetricChoice("Weekly", "Codex 本周剩余额度"), new MetricChoice("FiveHour", "Codex 5 小时剩余额度"),
        new MetricChoice("Upload", "上传网速"), new MetricChoice("Download", "下载网速"),
        new MetricChoice("Cpu", "CPU"), new MetricChoice("Gpu", "GPU"), new MetricChoice("Memory", "内存")
    };
    readonly DataGridView columns = new DataGridView();
    public string[] SelectedRows { get; private set; }

    public TokcatTaskbarLayoutDialog(string[] rows)
    {
        TokcatUi.StyleWindow(this);
        Text = "任务栏指标布局";
        ClientSize = new Size(550, 370); FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false; MinimizeBox = false;
        StartPosition = FormStartPosition.CenterParent; ShowInTaskbar = false;
        Padding = new Padding(16);
        Label hint = TokcatUi.Label("从第一列向右排列。每列的上排、下排可独立选择。", 10, TokcatUi.Secondary);
        hint.Dock = DockStyle.Top; hint.Height = 36;

        columns.Dock = DockStyle.Fill;
        columns.BackgroundColor = TokcatUi.Surface; columns.GridColor = TokcatUi.Border;
        columns.DefaultCellStyle.BackColor = TokcatUi.Surface; columns.DefaultCellStyle.ForeColor = TokcatUi.Text;
        columns.ColumnHeadersDefaultCellStyle.BackColor = TokcatUi.Background;
        columns.ColumnHeadersDefaultCellStyle.ForeColor = TokcatUi.Text;
        columns.EnableHeadersVisualStyles = false; columns.RowTemplate.Height = 32;
        columns.AllowUserToAddRows = false; columns.AllowUserToDeleteRows = false;
        columns.AllowUserToResizeRows = false; columns.RowHeadersWidth = 48;
        columns.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.Fill;
        columns.MultiSelect = false; columns.SelectionMode = DataGridViewSelectionMode.CellSelect;
        columns.EditMode = DataGridViewEditMode.EditOnEnter;
        columns.AccessibleName = "任务栏指标列";
        foreach (string label in new[] { "上排", "下排" })
            columns.Columns.Add(new DataGridViewComboBoxColumn {
                HeaderText = label, ValueMember = "Key", DisplayMember = "Label", DataSource = (MetricChoice[])Choices.Clone(),
                FlatStyle = FlatStyle.Flat, SortMode = DataGridViewColumnSortMode.NotSortable
            });
        for (int index = 0; index + 1 < rows.Length; index += 2) columns.Rows.Add(rows[index], rows[index + 1]);
        Renumber();

        var footer = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 49, Padding = new Padding(0, 10, 0, 0), WrapContents = false };
        var add = TokcatUi.Button("添加列", null, false); add.Width = 80;
        var remove = TokcatUi.Button("移除列", null, false); remove.Width = 80;
        var defaults = TokcatUi.Button("恢复默认", null, false); defaults.Width = 100;
        var save = TokcatUi.Button("保存", null, true); save.Width = 80;
        var cancel = TokcatUi.Button("取消", null, false); cancel.Width = 76; cancel.DialogResult = DialogResult.Cancel;
        footer.Controls.AddRange(new Control[] { add, remove, defaults, save, cancel });
        add.Click += delegate {
            columns.EndEdit();
            int index = columns.Rows.Add("", "");
            Renumber();
            columns.CurrentCell = columns.Rows[index].Cells[0];
        };
        remove.Click += delegate {
            var row = columns.CurrentRow;
            if (row == null) return;
            columns.EndEdit();
            columns.Rows.Remove(row);
            Renumber();
        };
        defaults.Click += delegate {
            columns.EndEdit();
            columns.Rows.Clear(); columns.Rows.Add("Output", "Weekly"); columns.Rows.Add("Upload", "Download");
            Renumber();
        };
        save.Click += delegate {
            columns.EndEdit();
            var output = new System.Collections.Generic.List<string>();
            foreach (DataGridViewRow row in columns.Rows) {
                string top = Convert.ToString(row.Cells[0].Value), bottom = Convert.ToString(row.Cells[1].Value);
                if (top.Length != 0 || bottom.Length != 0) { output.Add(top); output.Add(bottom); }
            }
            SelectedRows = output.ToArray();
            DialogResult = DialogResult.OK;
        };
        CancelButton = cancel;
        Controls.Add(columns); Controls.Add(footer); Controls.Add(hint);
    }

    void Renumber()
    {
        foreach (DataGridViewRow row in columns.Rows) row.HeaderCell.Value = (row.Index + 1).ToString();
    }
}
