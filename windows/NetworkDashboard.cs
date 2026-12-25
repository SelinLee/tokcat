using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Windows.Forms;

internal static class TokcatPaint
{
    public static readonly Color Down = TokcatUi.Dark ? Color.FromArgb(132,165,255) : Color.FromArgb(76,113,226);
    public static readonly Color Up = TokcatUi.Dark ? Color.FromArgb(247,169,106) : Color.FromArgb(205,106,37);
    public static readonly Color Violet = TokcatUi.Dark ? Color.FromArgb(182,150,255) : Color.FromArgb(130,92,207);
    public static void Begin(Graphics g, float scale) {
        g.ScaleTransform(scale, scale);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
    }
    public static void Text(Graphics g, string text, float x, float y, float w, float h, float size,
                            Color color, bool bold = false, StringAlignment alignment = StringAlignment.Near) {
        if (w <= 0 || h <= 0) return;
        using (var f = new Font("Microsoft YaHei UI", size, bold ? FontStyle.Bold : FontStyle.Regular, GraphicsUnit.Pixel))
        using (var b = new SolidBrush(SystemInformation.HighContrast ? TokcatUi.Text : color))
        using (var format = new StringFormat { Alignment = alignment, LineAlignment = StringAlignment.Center,
            Trimming = StringTrimming.EllipsisCharacter, FormatFlags = StringFormatFlags.NoWrap })
            g.DrawString(text, f, b, new RectangleF(x,y,w,h), format);
    }
    public static void Box(Graphics g, float x, float y, float w, float h, float radius, Color color, bool border = false) {
        if (w <= 0 || h <= 0) return;
        float d = Math.Min(radius * 2, Math.Min(w,h));
        using (var shape = new GraphicsPath())
        using (var brush = new SolidBrush(color)) {
            shape.AddArc(x,y,d,d,180,90);
            shape.AddArc(x+w-d,y,d,d,270,90);
            shape.AddArc(x+w-d,y+h-d,d,d,0,90);
            shape.AddArc(x,y+h-d,d,d,90,90);
            shape.CloseFigure();
            g.FillPath(brush, shape);
            if (border) using (var p = new Pen(TokcatUi.Border)) g.DrawPath(p, shape);
        }
    }
    public static string Amount(double value, bool speed = true) {
        string[] units = { "B", "KB", "MB", "GB", "TB", "PB" };
        int index = 0;
        while (value >= 1024 && index < units.Length-1) { value /= 1024; index++; }
        string format = index == 0 || value >= 100 ? "0" : value >= 10 ? "0.0" : "0.00";
        return value.ToString(format) + " " + units[index] + (speed ? "/s" : "");
    }
    public static string Percent(double share) {
        return share > 0 && share < 0.0005 ? "<0.1%" : (share * 100).ToString("0.0") + "%";
    }
}

// Use native focusable buttons so keyboard navigation also works on the chart.
public sealed class TokcatSegments : Panel
{
    readonly Button[] choices;
    public int Selected { get; private set; }
    public event EventHandler Changed;
    public TokcatSegments(string title, params string[] items) {
        AccessibleName = title;
        BackColor = TokcatUi.Border;
        choices = new Button[items.Length];
        for (int i = 0; i < items.Length; i++) {
            int index = i;
            var button = new Button { Text = items[i], AccessibleName = items[i], FlatStyle = FlatStyle.Flat,
                Cursor = Cursors.Hand, Font = new Font("Microsoft YaHei UI", 9) };
            button.FlatAppearance.BorderSize = 0;
            button.FlatAppearance.MouseOverBackColor = TokcatUi.Selection;
            button.Click += delegate { Choose(index); };
            choices[i] = button;
            Controls.Add(button);
        }
        Resize += delegate {
            for (int i = 0; i < choices.Length; i++) {
                int left = i * (Width-1) / choices.Length;
                choices[i].SetBounds(left+1, 1, (i+1)*(Width-1)/choices.Length-left-1, Height-2);
            }
        };
        Choose(0);
    }
    public void Choose(int index) {
        Selected = index;
        for (int i = 0; i < choices.Length; i++) {
            choices[i].ForeColor = i == index ? TokcatUi.Accent : TokcatUi.Secondary;
            choices[i].BackColor = i == index ? TokcatUi.Selection : TokcatUi.Surface;
            choices[i].AccessibleDescription = i == index ? "已选中" : "";
        }
        if (Changed != null) Changed(this, EventArgs.Empty);
    }
}

public sealed class TokcatNetworkDashboard : Panel
{
    public readonly TokcatSegments Modes = new TokcatSegments("网络视图", "整机趋势", "应用排行");
    public readonly TokcatSegments Ranges = new TokcatSegments("统计范围", "1 分钟", "5 分钟", "15 分钟", "1 小时");
    public readonly TokcatSegments Filters = new TokcatSegments("流量排序", "合计", "下载", "上传");
    public readonly TokcatSegments Scope = new TokcatSegments("网络范围", "外部网络", "本机回环");
    readonly Button down = Legend("下载", TokcatPaint.Down), up = Legend("上传", TokcatPaint.Up);
    readonly VScrollBar scroll = new VScrollBar();
    readonly ToolTip tip = new ToolTip();
    readonly Dictionary<string, Icon> icons = new Dictionary<string, Icon>(StringComparer.OrdinalIgnoreCase);
    readonly int[] spans = {60,300,900,3600};
    public string HelperPath { get; set; }
    public TokcatNetworkHistory History = TokcatSystemMetrics.History;
    public TokcatApplicationTraffic[] Preview;
    TokcatTrafficClient client;
    TokcatApplicationTraffic snapshot;
    List<TokcatApplicationTraffic.Row> ranking = new List<TokcatApplicationTraffic.Row>();
    TokcatNetworkHistory.Summary summary;
    float scale = 1;
    int hover = -1, solo;
    bool minimized;
    bool connectionsOnly, failed;
    bool Applications { get { return Modes.Selected == 1; } }
    int W { get { return (int)(ClientSize.Width/scale); } }
    int H { get { return (int)(ClientSize.Height/scale); } }
    bool Compact { get { return H < 550; } }
    int ChartTop { get { return Compact ? 112 : 160; } }
    int Rows { get { return Math.Max(1,(H-253)/46); } }
    int Px(int units) { return (int)Math.Round(units * scale); }
    static Button Legend(string title, Color color) {
        var button = new Button { Text = "━  " + title, AccessibleName = "单独显示" + title, FlatStyle = FlatStyle.Flat,
            Cursor = Cursors.Hand, BackColor = TokcatUi.Surface, ForeColor = color };
        button.FlatAppearance.BorderSize = 0;
        button.FlatAppearance.MouseOverBackColor = TokcatUi.Selection;
        return button;
    }

    public TokcatNetworkDashboard() {
        DoubleBuffered = true;
        ResizeRedraw = true;
        AccessibleName = "网络流量";
        BackColor = TokcatUi.Background;
        Controls.AddRange(new Control[] { Ranges, down, up, Filters, Scope, scroll });
        Modes.Changed += delegate { UpdateActivity(); };
        Ranges.Changed += delegate { RefreshData(); };
        Scope.Changed += delegate { scroll.Value = 0; RefreshData(); };
        Filters.Changed += delegate { scroll.Value = 0; RefreshData(); };
        down.Click += delegate { SetLegend(1); };
        up.Click += delegate { SetLegend(2); };
        scroll.ValueChanged += delegate { Invalidate(); };
        VisibleChanged += delegate { UpdateActivity(); };
        Resize += delegate { LayoutControls(); };
        HandleCreated += delegate {
            using (var g = CreateGraphics()) scale = g.DpiX / 96;
            LayoutControls();
        };
        MouseLeave += delegate { hover = -1; tip.SetToolTip(this, null); Invalidate(); };
        tip.SetToolTip(down, "只看下载，再次点击显示全部");
        tip.SetToolTip(up, "只看上传，再次点击显示全部");
    }
    public void WindowMinimized(bool value) {
        if (minimized == value) return;
        minimized = value;
        UpdateActivity();
    }
    void SetLegend(int direction) {
        solo = solo == direction ? 0 : direction;
        down.ForeColor = solo == 2 ? TokcatUi.Secondary : TokcatPaint.Down;
        up.ForeColor = solo == 1 ? TokcatUi.Secondary : TokcatPaint.Up;
        down.Text = solo == 2 ? "    下载" : "━  下载";
        up.Text = solo == 1 ? "    上传" : "━  上传";
        Invalidate();
    }
    void UpdateActivity() {
        if (IsDisposed || Disposing) return;
        if (!Visible || minimized || !Applications) {
            if (client != null) client.Dispose();
            client = null; snapshot = null; ranking.Clear();
        } else if (Preview == null && client == null) {
            client = new TokcatTrafficClient(HelperPath);
        }
        RefreshData();
    }
    public void RefreshData() {
        if (!Visible || minimized || IsDisposed) return;
        if (Applications) {
            var sample = client == null ? null : client.Latest;
            failed = sample != null && sample.Failed;
            var frame = Preview ?? (sample == null ? null : sample.Frame);
            snapshot = frame == null ? null : frame[Scope.Selected];
            connectionsOnly = Preview == null ? sample != null && sample.ConnectionsOnly : snapshot != null && snapshot.Connections > 0;
            ranking = snapshot == null ? new List<TokcatApplicationTraffic.Row>() :
                connectionsOnly ? snapshot.RankConnections() : snapshot.Rank(Filters.Selected);
            if (snapshot == null) AccessibleDescription = failed ? "无法读取 TCP 连接" : "等待应用采样";
            else if (connectionsOnly) AccessibleDescription = "已建立 TCP 连接 " + snapshot.Connections +
                (ranking.Count == 0 ? "" : "，连接占比最高 " + ranking[0].Name + " " + Share(ranking[0]));
            else AccessibleDescription = "下载 " + TokcatPaint.Amount(snapshot.Down) + "，上传 " +
                TokcatPaint.Amount(snapshot.Up) + (ranking.Count == 0 ? "" : "，占比最高 " + ranking[0].Name);
        } else {
            summary = History.Last(spans[Ranges.Selected]);
            AccessibleDescription = History.Latest == null ? "等待采样" : "下载 " + TokcatPaint.Amount(History.Latest.Down) +
                "，上传 " + TokcatPaint.Amount(History.Latest.Up) + "，总量 " + TokcatPaint.Amount(summary.Received+summary.Sent,false);
        }
        LayoutControls();
        Invalidate();
    }
    void LayoutControls() {
        bool apps = Applications;
        Ranges.Visible = down.Visible = up.Visible = !apps;
        Scope.Visible = apps;
        Filters.Visible = apps && !connectionsOnly;
        Ranges.SetBounds(Px(Compact ? W-304 : W-286),Px(Compact ? ChartTop+10 : 0),Px(285),Px(32));
        down.SetBounds(Px(Compact ? W-480 : W-172),Px(ChartTop+11),Px(74),Px(30));
        up.SetBounds(Px(Compact ? W-402 : W-94),Px(ChartTop+11),Px(74),Px(30));
        Scope.SetBounds(Px(W-(connectionsOnly ? 196 : 394)),Px(130),Px(176),Px(32));
        Filters.SetBounds(Px(W-204),Px(130),Px(184),Px(32));
        scroll.Visible = apps && ranking.Count > Rows;
        scroll.SetBounds(Px(W-19),Px(212),SystemInformation.VerticalScrollBarWidth,Px(Rows*46));
        scroll.Maximum = Math.Max(0,ranking.Count-1);
        scroll.LargeChange = Rows;
        scroll.Value = Math.Min(scroll.Value, Math.Max(0,ranking.Count-Rows));
    }
    protected override void OnMouseWheel(MouseEventArgs e) {
        if (scroll.Visible) scroll.Value = Math.Max(0,Math.Min(scroll.Value - Math.Sign(e.Delta)*3, ranking.Count-Rows));
        base.OnMouseWheel(e);
    }
    protected override void OnMouseMove(MouseEventArgs e) {
        base.OnMouseMove(e);
        int x = (int)(e.X/scale), y = (int)(e.Y/scale);
        if (Applications) {
            int index = scroll.Value + (y-212)/46;
            var row = y >= 212 && index < ranking.Count ? ranking[index] : null;
            string help = row == null ? null : row.Name + " · " + row.Processes + " 个进程";
            if (tip.GetToolTip(this) != help) tip.SetToolTip(this, help);
        } else {
            int next = Plot.Contains(x,y) ? x : -1;
            if (hover != next) { hover = next; Invalidate(); }
        }
    }
    protected override void Dispose(bool disposing) {
        if (disposing) {
            if (client != null) client.Dispose();
            foreach (var icon in icons.Values) if (icon != null) icon.Dispose();
            tip.Dispose();
        }
        base.Dispose(disposing);
    }

    protected override void OnPaint(PaintEventArgs e) {
        base.OnPaint(e);
        if (W < 480 || H < 420) return;
        Graphics g = e.Graphics;
        TokcatPaint.Begin(g, scale);
        if (Applications) DrawApplications(g);
        else if (summary != null) DrawTrend(g);
    }
    static void PanelBox(Graphics g, int x, int y, int w, int h) {
        TokcatPaint.Box(g,x+1,y+1,w-2,h-2,14,TokcatUi.Surface,true);
    }
    static void Caption(Graphics g, string text, int x, int y, int w) {
        TokcatPaint.Text(g,text,x,y,w,26,16,TokcatUi.Text,true);
    }
    static void Hint(Graphics g, string text, int x, int y, int w, bool right = false) {
        TokcatPaint.Text(g,text,x,y,w,24,12,TokcatUi.Secondary,false,right ? StringAlignment.Far : StringAlignment.Near);
    }
    static void Status(Graphics g, bool live, int x, int y, string message) {
        TokcatPaint.Box(g,x,y+9,7,7,4,live ? Color.FromArgb(46,174,121) : TokcatPaint.Up);
        Hint(g,message,x+13,y,122);
    }
    void Cards(Graphics g, double? rx, double? tx) {
        int y = Applications || Compact ? 0 : 46;
        int w = (W-26)/3;
        var colors = new [] { TokcatPaint.Down, TokcatPaint.Up, TokcatPaint.Violet };
        string[] labels = { "实时下载", "实时上传", Applications ? new [] { "占比最高", "下载占比最高", "上传占比最高" }[Filters.Selected] : "区间总流量" };
        if (Applications && connectionsOnly) labels = new [] { "整机下载", "整机上传", "TCP 连接数" };
        for (int i = 0; i < 3; i++) {
            int x = i*(w+13);
            PanelBox(g,x,y,i == 2 ? W-x : w,100);
            TokcatPaint.Box(g,x+16,y+13,26,26,8,Color.FromArgb(30,colors[i]));
            if (i == 2) {
                using (var brush = new SolidBrush(colors[i])) {
                    g.FillPie(brush,x+22,y+19,14,14,0,270);
                    g.FillPie(brush,x+24,y+17,14,14,270,90);
                }
            } else TokcatPaint.Text(g,i == 0 ? "↓" : "↑",x+15,y+11,28,29,18,colors[i],true,StringAlignment.Center);
            TokcatPaint.Text(g,labels[i],x+49,y+13,w-50,26,13,TokcatUi.Secondary,true);
            if (i == 2 && Applications && !connectionsOnly && ranking.Count > 0) {
                var row = ranking[0];
                TokcatPaint.Text(g,Share(row),x+w-83,y+12,68,26,15,TokcatPaint.Violet,true,StringAlignment.Far);
                DrawApp(g,row,x+16,y+49,w-32,17);
                continue;
            }
            double? value = i == 0 ? rx : i == 1 ? tx : !Applications && summary.Duration > 0 ? (double?)(summary.Received+summary.Sent) : null;
            string amount = value.HasValue ? TokcatPaint.Amount(value.Value,i < 2) : "—";
            if (i == 2 && Applications && connectionsOnly && snapshot != null) amount = snapshot.Connections.ToString();
            string[] parts = amount.Split(' ');
            int unitX;
            using (var number = new Font("Microsoft YaHei UI",27,FontStyle.Bold,GraphicsUnit.Pixel))
                unitX = x + 16 + (int)Math.Ceiling(g.MeasureString(parts[0],number).Width);
            TokcatPaint.Text(g,parts[0],x+15,y+41,w-24,45,27,TokcatUi.Text,true);
            if (parts.Length == 2) TokcatPaint.Text(g,parts[1],unitX,y+51,61,32,14,TokcatUi.Secondary,true);
            if (Applications) continue;
            if (i == 2) {
                double total = summary.Received+summary.Sent;
                using (var track = new Pen(total > 0 ? TokcatPaint.Up : TokcatUi.Border,5))
                using (var fill = new Pen(TokcatPaint.Down,5)) {
                    var ring = new Rectangle(x+w-55,y+46,32,32);
                    g.DrawEllipse(track,ring);
                    if (total > 0) g.DrawArc(fill,ring,-90,(float)(360*summary.Received/total));
                }
            } else if (w >= 240) {
                PlotLine(g,new Rectangle(x+w-90,y+48,72,32),i == 0,Ceiling(i == 0 ? summary.PeakDown : summary.PeakUp),true);
            }
        }
    }

    Rectangle Plot { get { return new Rectangle(108,ChartTop+54,W-138,H-ChartTop-282); } }
    static double Ceiling(double peak) {
        if (peak <= 0) return 1024;
        double unit = Math.Pow(1024,Math.Floor(Math.Log(peak,1024)));
        double step = unit * Math.Pow(10,Math.Floor(Math.Log10(peak/4/unit)));
        foreach (double factor in new double[] {1,1.25,1.5,2,2.5,3,4,5,6,8,10,12.5})
            if (step*factor*4 >= peak*1.03) return Math.Max(4,step*factor*4);
        return peak*1.05;
    }
    void DrawTrend(Graphics g) {
        var latest = History.Latest;
        if (!Compact) Status(g,latest != null,3,4,latest != null ? "实时更新" : "等待采样");
        Cards(g,latest == null ? null : (double?)latest.Down, latest == null ? null : (double?)latest.Up);
        PanelBox(g,0,ChartTop,W,H-190-ChartTop);
        Caption(g,"网速趋势",18,ChartTop+13,140);
        Rectangle plot = Plot;
        double limit = Ceiling(solo == 1 ? summary.PeakDown : solo == 2 ? summary.PeakUp : Math.Max(summary.PeakDown,summary.PeakUp));
        using (var line = new Pen(TokcatUi.Border) { DashStyle = DashStyle.Dash }) {
            for (int i = 0; i <= 4; i++) {
                int y = plot.Bottom - i*plot.Height/4;
                if (plot.Height >= 90 || i%2 == 0) {
                    Hint(g,i == 0 ? "0" : TokcatPaint.Amount(limit*i/4),4,y-12,92,true);
                    g.DrawLine(line,plot.Left,y,plot.Right,y);
                }
                int x = plot.Left + i*plot.Width/4;
                string time = summary.End.AddSeconds((i-4)*summary.Span/4).ToLocalTime().ToString("HH:mm:ss");
                Hint(g,time,x-25,plot.Bottom+6,72);
            }
        }
        if (summary.Samples.Count == 0)
            TokcatPaint.Text(g,"正在等待第一组网速数据…",plot.X,plot.Y,plot.Width,plot.Height,14,TokcatUi.Secondary,false,StringAlignment.Center);
        else {
            if (solo != 2) PlotLine(g,plot,true,limit,false);
            if (solo != 1) PlotLine(g,plot,false,limit,false);
            if (hover >= plot.Left && hover <= plot.Right) HoverReadout(g,plot);
        }
        int top = H-178;
        PanelBox(g,0,top,W,144);
        Caption(g,"流量明细",18,top+10,140);
        int elapsed = (int)Math.Round(summary.Duration);
        Hint(g,"已采样 " + (elapsed < 60 ? elapsed + " 秒" : (elapsed/60) + " 分 " + (elapsed%60) + " 秒"), W-238,top+11,220,true);
        Hint(g,"方向",20,top+39,85);
        Hint(g,"传输流量",96,top+39,92,true);
        Hint(g,"流量占比",216,top+39,112);
        Hint(g,"平均速度",W-245,top+39,103,true);
        Hint(g,"峰值速度",W-124,top+39,103,true);
        double total = summary.Received + summary.Sent;
        for (int i = 0; i < 2; i++) {
            int y = top+67+i*34;
            double bytes = i == 0 ? summary.Received : summary.Sent;
            var color = i == 0 ? TokcatPaint.Down : TokcatPaint.Up;
            TokcatPaint.Text(g,i == 0 ? "↓  下载" : "↑  上传",20,y,85,24,13,color,true);
            Value(g,summary.Duration > 0 ? TokcatPaint.Amount(bytes,false) : "—",188,y);
            Bar(g,216,y+8,W-544,total > 0 ? bytes/total : 0, i == 0 ? 1 : 0);
            Value(g,total > 0 ? TokcatPaint.Percent(bytes/total) : "—",W-258,y);
            Value(g,summary.Duration > 0 ? TokcatPaint.Amount(bytes/summary.Duration) : "—",W-142,y);
            Value(g,summary.Duration > 0 ? TokcatPaint.Amount(i == 0 ? summary.PeakDown : summary.PeakUp) : "—",W-21,y);
        }
        Hint(g,"汇总本机活动的非回环网卡，VPN 等虚拟网卡可能重复计入。",3,H-25,W-6);
    }
    void PlotLine(Graphics g, Rectangle area, bool download, double limit, bool mini) {
        if (summary.Samples.Count == 0) return;
        var color = download ? TokcatPaint.Down : TokcatPaint.Up;
        using (var stroke = new Pen(color,mini ? 1.6f : 2.2f) { LineJoin = LineJoin.Round })
        using (var fill = new LinearGradientBrush(area, Color.FromArgb(65,color), Color.FromArgb(5,color),90f))
        {
            var line = new List<PointF>();
            double previous = -1;
            PointF last = PointF.Empty;
            foreach (var sample in summary.Samples) {
                var rate = sample.Rate;
                double t = summary.Span - (summary.End-sample.End).TotalSeconds;
                float y = area.Bottom - (float)((download ? rate.Down : rate.Up)/limit*area.Height);
                if (previous < 0 || t-rate.Duration-previous > 0.1) {
                    if (previous >= 0) DrawSeries(g,line,area.Bottom,stroke,fill);
                    float startX = area.Left + (float)(Math.Max(0,t-rate.Duration)/summary.Span*area.Width);
                    last = new PointF(startX,y);
                    line.Add(last);
                }
                var point = new PointF(area.Left + (float)(t/summary.Span*area.Width),y);
                line.Add(point);
                last = point;
                previous = t;
            }
            DrawSeries(g,line,area.Bottom,stroke,fill);
            if (!mini) TokcatPaint.Box(g,last.X-3,last.Y-3,6,6,3,color);
        }
    }
    static void DrawSeries(Graphics g, List<PointF> line, int bottom, Pen stroke, Brush fill) {
        var points = line.ToArray();
        using (var shape = new GraphicsPath()) {
            shape.AddLines(points);
            shape.AddLine(points[points.Length-1].X,bottom,points[0].X,bottom);
            shape.CloseFigure();
            g.FillPath(fill,shape);
        }
        g.DrawLines(stroke,points);
        line.Clear();
    }
    void HoverReadout(Graphics g, Rectangle plot) {
        var target = summary.End.AddSeconds((double)(hover-plot.Right)*summary.Span/plot.Width);
        foreach (var sample in summary.Samples) {
            double age = (sample.End-target).TotalSeconds;
            if (age < 0) continue;
            if (age > sample.Rate.Duration+0.05) return;
            int x = hover + 188 < plot.Right ? hover+10 : hover-182;
            int y = Math.Min(plot.Top+3,plot.Bottom-80);
            using (var line = new Pen(TokcatUi.Secondary)) g.DrawLine(line,hover,plot.Top,hover,plot.Bottom);
            PanelBox(g,x,y,172,solo == 0 ? 81 : 59);
            Hint(g,sample.End.ToLocalTime().ToString("HH:mm:ss"),x+12,y+4,130);
            if (solo != 2) TokcatPaint.Text(g,"↓  " + TokcatPaint.Amount(sample.Rate.Down),x+12,y+26,150,21,13,TokcatPaint.Down,true);
            if (solo != 1) TokcatPaint.Text(g,"↑  " + TokcatPaint.Amount(sample.Rate.Up),x+12,y+(solo == 0 ? 48 : 26),150,21,13,TokcatPaint.Up,true);
            return;
        }
    }
    static void Value(Graphics g, string text, int right, int y) {
        TokcatPaint.Text(g,text,right-112,y,112,24,13,TokcatUi.Text,false,StringAlignment.Far);
    }
    static void Bar(Graphics g, int x, int y, int w, double share, double fraction) {
        TokcatPaint.Box(g,x,y,w,8,4,TokcatUi.Border);
        float width = (float)(w*share);
        if (width <= 0) return;
        TokcatPaint.Box(g,x,y,width,8,4,fraction == 1 ? TokcatPaint.Down : TokcatPaint.Up);
        if (fraction > 0 && fraction < 1) TokcatPaint.Box(g,x,y,(float)(width*fraction),8,4,TokcatPaint.Down);
    }
    double Proportion(TokcatApplicationTraffic.Row row) {
        return connectionsOnly ? snapshot.ConnectionShare(row) : row.Value(Filters.Selected)/snapshot.Total(Filters.Selected);
    }
    string Share(TokcatApplicationTraffic.Row row) {
        return TokcatPaint.Percent(Proportion(row));
    }
    void DrawApp(Graphics g, TokcatApplicationTraffic.Row row, int x, int y, int w, int size) {
        Icon icon = null;
        if (!String.IsNullOrEmpty(row.Path) && !row.Path.StartsWith(@"\\") && !icons.TryGetValue(row.Path,out icon) && icons.Count < 96) {
            try { icon = Icon.ExtractAssociatedIcon(row.Path); } catch {}
            icons[row.Path] = icon;
        }
        if (icon != null) g.DrawIcon(icon,new Rectangle(x,y+3,26,26));
        else {
            TokcatPaint.Box(g,x,y+3,26,26,7,TokcatUi.Selection);
            TokcatPaint.Text(g,row.Name.Substring(0,1).ToUpperInvariant(),x,y+3,26,26,14,TokcatUi.Accent,true,StringAlignment.Center);
        }
        TokcatPaint.Text(g,row.Name,x+35,y,w-35,32,size,TokcatUi.Text,true);
    }
    void DrawApplications(Graphics g) {
        if (connectionsOnly) {
            var rate = History.Latest;
            Cards(g,rate == null ? null : (double?)rate.Down,rate == null ? null : (double?)rate.Up);
        } else Cards(g,snapshot == null ? null : (double?)snapshot.Down,snapshot == null ? null : (double?)snapshot.Up);
        PanelBox(g,0,112,W,H-146);
        Caption(g,connectionsOnly ? "TCP 连接排行" : "应用实时流量",19,132,116);
        if (snapshot != null) Status(g,true,139,134,"每秒更新");
        int nameWidth = (W-270)/2, rx = nameWidth+123, tx = rx+115;
        TokcatPaint.Box(g,17,175,W-34,34,8,TokcatUi.Background);
        Hint(g,"应用 / 进程",32,180,nameWidth);
        Hint(g,connectionsOnly ? "进程数" : "↓  下载速度",rx-105,180,105,true);
        Hint(g,connectionsOnly ? "连接数" : "↑  上传速度",tx-105,180,105,true);
        Hint(g,connectionsOnly ? "连接占比" : new [] { "流量占比","下载占比","上传占比" }[Filters.Selected],W-150,180,116,true);
        if (ranking.Count == 0) {
            string msg = connectionsOnly ? (failed ? "无法读取 TCP 连接，正在重试…" :
                snapshot == null ? "正在读取 TCP 连接…" : "当前没有已建立的 TCP 连接") :
                snapshot == null ? "正在采集应用流量…" : "这一秒暂无" + new [] { "", "下载", "上传" }[Filters.Selected] + "流量";
            TokcatPaint.Text(g,msg,20,(H+176)/2-16,W-40,30,15,TokcatUi.Text,true,StringAlignment.Center);
        }
        for (int i = 0; i < Rows && scroll.Value+i < ranking.Count; i++) {
            int y = 212+i*46, index = scroll.Value+i;
            var row = ranking[index];
            if (i > 0) using (var line = new Pen(TokcatUi.Border)) g.DrawLine(line,24,y,W-24,y);
            Hint(g,(index+1).ToString(),24,y+11,28,true);
            DrawApp(g,row,63,y+7,nameWidth-52,14);
            Value(g,connectionsOnly ? row.Processes.ToString() : TokcatPaint.Amount(row.Down),rx,y+11);
            Value(g,connectionsOnly ? row.Connections.ToString() : TokcatPaint.Amount(row.Up),tx,y+11);
            double fraction = connectionsOnly ? 1 : Filters.Selected == 0 ? row.Down/(row.Down+row.Up) : Filters.Selected == 1 ? 1 : 0;
            Bar(g,tx+26,y+19,W-tx-130,Proportion(row),fraction);
            Value(g,Share(row),W-34,y+11);
        }
        if (connectionsOnly) {
            Hint(g,"仅统计已建立的 TCP 连接，含空闲连接。" +
                (Scope.Selected == 1 ? "回环两端分别计数。" : "") + "连接占比不代表流量占比。",3,H-25,W-6);
        } else Hint(g,Scope.Selected == 0 ? "占比按本秒可识别的 TCP / UDP 流量计算。使用代理时，外部流量可能记在代理进程名下。" :
            "仅统计本机回环通信。收发两端分别计入，包含本机代理。",3,H-25,W-6);
    }
}
