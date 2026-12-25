using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Windows.Forms;

public sealed partial class TokcatLauncherWindow
{
    readonly Button wheelButton = new Button { Text = "轮盘  Tab", FlatStyle = FlatStyle.Flat,
        TabStop = false, Visible = false, Cursor = Cursors.Hand, AccessibleName = "切换为轮盘 (Tab)" };
    int Pixels(int units) { return (int)Math.Round(units * LayoutScale); }

    void InitializeRadialList()
    {
        wheelButton.FlatAppearance.BorderSize = 0;
        wheelButton.Font = new Font("Microsoft YaHei UI", 9);
        wheelButton.Click += delegate { Query.Focus(); Radial.ToggleList(); };
        input.Controls.Add(wheelButton);
        Query.MouseDown += delegate { if (Radial.IsList) Results.SelectedIndex = -1; };
        Results.MouseMove += delegate(object sender, MouseEventArgs e) {
            if (!Radial.IsList || Radial.Following) return;
            int row = Results.IndexFromPoint(e.Location);
            if (row >= 0 && row != Results.SelectedIndex) Results.SelectedIndex = row;
        };
        Results.MouseClick += delegate(object sender, MouseEventArgs e) {
            if (!Radial.IsList || e.Button != MouseButtons.Left) return;
            int row = Results.IndexFromPoint(e.Location);
            if (row >= 0) { Results.SelectedIndex = row; Query.Focus(); Submit(); }
        };
    }

    // Keep the edit handle and its selection live, but avoid a cascading
    // layout and layered repaint for each child while the host is invisible.
    internal void ArrangeRadialControls(bool list)
    {
        bool redraw = Visible;
        SuspendLayout(); input.SuspendLayout();
        if (redraw) SendMessage(Handle, 0x000B, IntPtr.Zero, IntPtr.Zero); // WM_SETREDRAW
        try
        {
            SetListControls(list);
            if (list) FitRadialList(Cursor.Position, true);
            else LayoutRadialEditor();
        }
        finally
        {
            input.ResumeLayout(false); ResumeLayout(false);
            if (redraw) SendMessage(Handle, 0x000B, new IntPtr(1), IntPtr.Zero);
        }
        Invalidate(true);
    }

    void RestoreListControls()
    {
        wheelButton.Visible = false;
        webTranslation.Visible = true;
        Results.Dock = dictionaryPanel.Dock = DockStyle.Fill;
        Hint.Dock = DockStyle.Bottom;
        input.Cursor = Cursors.SizeAll;
        searchIcon.Cursor = Cursors.SizeAll;
        searchIcon.Dock = DockStyle.Left;
        searchIcon.Width = Pixels(48);
        input.AccessibleName = "拖动空白处以移动快速启动框";
    }

    internal void SetListControls(bool list)
    {
        if (!list)
        {
            if (Query.Region == null) Query.Region = new Region(Rectangle.Empty);
            BackColor = input.BackColor = Query.BackColor = Query.ForeColor = TransparencyKey;
            searchIcon.Visible = wheelButton.Visible = placeholder.Visible = false;
            Results.Visible = Hint.Visible = dictionaryPanel.Visible = false;
            return;
        }
        if (Query.Region != null) { var region = Query.Region; Query.Region = null; region.Dispose(); }
        BackColor = input.BackColor = Query.BackColor = definition.BackColor = Appearance.Surface;
        Query.ForeColor = Appearance.Foreground;
        wheelButton.BackColor = Color.Transparent;
        wheelButton.ForeColor = Appearance.Accent;
        input.Cursor = searchIcon.Cursor = Cursors.IBeam;
        input.AccessibleName = "横排搜索，按住 Ctrl 固定位置";
        Results.Dock = dictionaryPanel.Dock = Hint.Dock = searchIcon.Dock = DockStyle.None;
        searchIcon.Visible = wheelButton.Visible = true;
        webTranslation.Visible = false;
        UpdatePlaceholder();
        UpdateListHint();
    }

    void UpdateListHint()
    {
        Hint.Visible = Query.DisplayText.Length != 0 || RadialError;
        Hint.ForeColor = RadialError ? Appearance.SecondaryAccent : Appearance.Secondary;
        Hint.Padding = new Padding(Pixels(14), 0, 0, 0);
        if (!RadialError) Hint.Text = "↓ 选择    Enter 执行    按住 Ctrl 固定位置    Tab 切回轮盘";
    }

    void PositionListEditor()
    {
        int h = input.Height;
        searchIcon.SetBounds(0, 0, Pixels(48), h);
        wheelButton.SetBounds(input.Width - Pixels(80), (h - Pixels(32)) / 2, Pixels(74), Pixels(32));
        Query.SetBounds(Pixels(50), Pixels(11), Math.Max(1, input.Width - Pixels(132)), Math.Max(1, h - Pixels(22)));
        placeholder.Bounds = Query.Bounds;
    }

    int listDefinitionHeight;
    int DisplayListDefinition()
    {
        var word = TokcatLauncherTranslationInput.Parse(Query.Text);
        int measured = definition.Display(activeDefinition, word == null ? Query.Text : word.Text,
            Appearance.Foreground, Appearance.Secondary, Appearance.Accent);
        return Math.Min(Pixels(320), Math.Max(Pixels(88), measured + Pixels(18)));
    }

    // Use the edit control's own line wrapping. After four lines Windows
    // scrolls the same editor to keep its insertion point visible.
    int MeasureListInput(int width, out int lines)
    {
        if (input.Width != width) input.Width = width;
        Query.Width = Math.Max(1, width - Pixels(132));
        if (placeholder.Preedit != null)
        {
            lines = 0;
            return Math.Max(Pixels(54), Pixels(24) + placeholder.PreeditHeight(Query.Width));
        }
        lines = SendMessage(Query.Handle, 0x00BA, IntPtr.Zero, IntPtr.Zero).ToInt32(); // EM_GETLINECOUNT
        // The native EDIT line pitch includes font fallback and can exceed
        // Font.Height (notably with CJK characters). Measure actual line starts.
        int pitch = Query.Font.Height;
        if (lines > 1)
        {
            int second = Query.GetFirstCharIndexFromLine(1);
            if (second >= 0) pitch = Math.Max(pitch, Query.GetPositionFromCharIndex(second).Y - Query.GetPositionFromCharIndex(0).Y);
        }
        return Math.Max(Pixels(54), Pixels(24) + Math.Min(4, lines) * pitch);
    }

    internal void FitRadialList(Point pointer, bool revealSelection)
    {
        Rectangle area = Screen.FromPoint(pointer).WorkingArea;
        int width = Math.Min(area.Width, Pixels(560)), gap = Pixels(16);
        int x = Math.Max(area.Left, Math.Min(pointer.X - width / 2, area.Right - width));
        int y = pointer.Y + gap;
        // Refit the viewports at screen edges without asking the native
        // editor or dictionary to measure the same text on every mouse move.
        int lines = 0, inputHeight = input.Height, footer = Hint.Height;
        if (revealSelection || width != Width)
        {
            inputHeight = MeasureListInput(width, out lines);
            footer = Query.DisplayText.Length == 0 && !RadialError ? 0 : Pixels(22);
            if (activeDefinition != null)
            {
                dictionaryPanel.Width = width;
                listDefinitionHeight = DisplayListDefinition();
            }
        }
        int row = Pixels(44), inset = Pixels(4);
        int rows = Math.Min(Results.Items.Count, activeDefinition == null ? 6 : 3);
        int body = activeDefinition == null ? 0 : listDefinitionHeight;
        int fixedHeight = inputHeight + (rows > 0 ? 2 * inset : 0) + footer;
        int available = area.Bottom - y - fixedHeight;
        if (body > 0) body = Math.Max(Pixels(88), Math.Min(body, available - rows * row));
        while (rows > 1 && body + rows * row > available) rows--;
        int height = fixedHeight + rows * row + body;
        y = Math.Max(area.Top, Math.Min(y, area.Bottom - height));
        bool resized = Width != width || Height != height;
        if (!resized && !revealSelection)
        {
            Location = new Point(x, y);
            return;
        }
        Bounds = new Rectangle(x, y, width, height);
        input.SetBounds(0, 0, width, inputHeight);
        PositionListEditor();
        if (Results.ItemHeight != row) Results.ItemHeight = row;
        Results.SetBounds(inset, inputHeight + inset, width - inset * 2, rows * row);
        Results.Visible = rows > 0;
        dictionaryPanel.SetBounds(0, height - body - footer, width, body);
        dictionaryPanel.Visible = body > 0;
        Hint.SetBounds(0, height - footer, width, footer);
        if ((resized || revealSelection) && rows > 0 && Results.SelectedIndex >= 0)
            Results.TopIndex = Math.Max(0, Results.SelectedIndex + 1 - rows);
        if (resized && !Radial.SwitchingLayout) Appearance.PresentListEdges(Opacity);
        if (revealSelection && !Query.Composing)
        {
            if (lines > 4) Query.ScrollToCaret();
            else SendMessage(Query.Handle, 0x00B6, IntPtr.Zero, new IntPtr(-4)); // EM_LINESCROLL
        }
    }

    internal void RefreshListSurface()
    {
        if (activeDefinition != null) DisplayListDefinition();
        BackColor = input.BackColor = Query.BackColor = Results.BackColor =
            dictionaryPanel.BackColor = definition.BackColor = Appearance.Surface;
        Invalidate(true);
        Appearance.PresentListEdges(Opacity);
    }

    internal void ScrollListDefinition(int delta)
    {
        SendMessage(definition.Handle, 0x00B6, IntPtr.Zero, new IntPtr(-delta / 40));
    }

    internal Rectangle ListDefinitionBounds { get { return dictionaryPanel.Visible ? RectangleToScreen(dictionaryPanel.Bounds) : Rectangle.Empty; } }
}

public sealed partial class TokcatLauncherRadial
{
    public bool AutoExpand = true;
    public bool IsList { get; private set; }
    public bool SwitchingLayout { get { return transition.IsRunning; } }
    public double ListProgress { get; private set; }
    public double Pressure { get; private set; }
    bool? listOverride;
    bool destinationList;
    Point? listPin;
    string measuredQuery;
    double fill;
    readonly Stopwatch transition = new Stopwatch();
    // Form.TopMost activates the window when creating its handle on this thread.
    // Instead, the overlay is raised with SWP_NOACTIVATE when presented.
    readonly TokcatRadialSurface overlay = new TokcatRadialSurface { TopMost = false };
    TokcatLauncherBurst burst, cachedBurst;
    Point? frozenWheel;
    public int ParticleCount { get { return burst == null ? 0 : burst.Count; } }

    static double Ease(double x)
    {
        x = Math.Max(0, Math.Min(1, x));
        return x * x * (3 - 2 * x);
    }

    public static double InputFill(string text)
    {
        if (string.IsNullOrEmpty(text)) return 0;
        if (text.IndexOfAny(new[] { '\r', '\n' }) >= 0) return 2;
        var starts = GlyphStarts(text);
        using (var bitmap = new Bitmap(1, 1))
        using (var g = Graphics.FromImage(bitmap))
        using (var font = new Font("Consolas", 18, GraphicsUnit.Pixel))
        using (var emoji = new Font("Segoe UI Emoji", 18, GraphicsUnit.Pixel))
        using (var format = (StringFormat)StringFormat.GenericTypographic.Clone())
        {
            format.FormatFlags |= StringFormatFlags.MeasureTrailingSpaces;
            double width = 0, capacity = Math.PI * 0.76 * TokcatRadialLayout.InputRadius;
            for (int i = 0; i + 1 < starts.Count && width <= capacity; i++)
            {
                string glyph = text.Substring(starts[i], starts[i + 1] - starts[i]);
                width += GlyphAdvance(g, glyph, font, emoji, format);
            }
            return width / capacity;
        }
    }

    static double GlyphAdvance(Graphics g, string glyph, Font font, Font emoji, StringFormat format)
    {
        return Math.Max(2, g.MeasureString(glyph, char.IsSurrogatePair(glyph, 0) ? emoji : font, PointF.Empty, format).Width + 0.35);
    }

    public void ToggleList()
    {
        if (!Active || window.Query.Composing) return;
        bool target = !(SwitchingLayout ? destinationList : IsList);
        listOverride = target == (AutoExpand && fill > 1) ? (bool?)null : target;
        ChangeLayout(target);
        window.Query.Focus();
    }

    void UpdateExpansion()
    {
        string query = window.Query.DisplayText;
        if (measuredQuery != query)
        {
            measuredQuery = query;
            if (query.Length == 0 && !window.Query.Composing) listOverride = null;
            fill = InputFill(query);
        }
        // Expand on preedit overflow. During a partial commit the IME may
        // briefly clear the reading before delivering its replacement.
        if (window.IsPreview || (window.Query.Composing && fill <= 1)) return;
        ChangeLayout(listOverride ?? (AutoExpand && fill > 1));
    }

    void ChangeLayout(bool list)
    {
        Pressure = !list && !listOverride.HasValue && AutoExpand ? Ease((fill - .58) / .42) : 0;
        if (SwitchingLayout) { destinationList = list; return; }
        if (IsList == list) return;
        CancelAim(); EndHistoryRoll();
        destinationList = list;
        if (!filtering || !window.Visible || window.IsPreview || TokcatRadialMotion.ReducedMotion)
        {
            FinishLayout(list);
            return;
        }
        // Keep the native editor live throughout. Only the wheel is rasterized.
        // One timeline drives both directions, including a second Tab in flight.
        frozenWheel = !IsList && !Following ? (Point?)window.Location : null;
        if (IsList)
        {
            Motion.Finish();
            Scale = WheelScale();
        }
        int side = (int)Math.Ceiling(Motion.Extent * 2 * Scale);
        if (cachedBurst == null || !cachedBurst.Matches(side, window))
            cachedBurst = new TokcatLauncherBurst(side, window);
        burst = cachedBurst;
        using (var snapshot = new Bitmap(side, side, PixelFormat.Format32bppPArgb))
        {
            RenderInto(snapshot);
            burst.ReadWheel(snapshot);
        }
        ListProgress = IsList ? 1 : 0;
        transition.Restart(); PaceFrames(true);
        if (!IsList)
        {
            window.Opacity = 0;
            SetList(true);
        }
        DrawTransition(Cursor.Position);
        transition.Restart();
    }

    void SetList(bool list)
    {
        if (list == IsList) return;
        listPin = null;
        IsList = list;
        if (list)
        {
            surface.SetFollowing(false);
            dictionaryWindow.Hide();
        }
        else
        {
            Following = true;
            Motion.Finish(); ResizeCanvas();
        }
        window.ArrangeRadialControls(list);
        dirty = true;
    }

    void FinishLayout(bool list)
    {
        transition.Reset();
        burst = null;
        ListProgress = list ? 1 : 0;
        if (Active && IsList != list)
        {
            // Paint the new child-control layout before exposing the host.
            // Otherwise the previous list can flash at the wheel's size.
            if (window.Visible) window.Opacity = 0;
            SetList(list);
            if (window.Visible) window.Refresh();
        }
        if (!Active) IsList = false;
        window.Opacity = 1;
        window.Appearance.PresentListEdges(list ? 1 : 0);
        if (list) surface.Hide();
    }

    void PinList(bool pin)
    {
        if (!IsList || pin == listPin.HasValue) return;
        listPin = pin ? (Point?)Cursor.Position : null;
        if (!pin) window.FitRadialList(Cursor.Position, false);
    }

    void TickList(Point pointer, bool control, bool moving)
    {
        if (!control) PinList(false);
        if (!listPin.HasValue && pointer != previousPointer) window.FitRadialList(pointer, false);
        previousPointer = pointer;
        if (!SwitchingLayout)
        {
            // Keep the native controls on one palette while following the
            // pointer. Reuse the frame clock's settling interval before sampling.
            if (!moving && window.Appearance.PollRadialBackground()) window.RefreshListSurface();
            return;
        }
        // Keep the palette fixed in flight and limit jumps after a slow paint.
        double dt = Math.Min(1.0 / 30, transition.Elapsed.TotalSeconds) * (60.0 / 32);
        transition.Restart();
        ListProgress = Math.Max(0, Math.Min(1, ListProgress + (destinationList ? dt : -dt)));
        // Show the exact wheel endpoint before fitting the hidden controls.
        // It remains visible until the interactive surface takes over.
        if (ListProgress < 1) DrawTransition(pointer);
        if (ListProgress == (destinationList ? 1 : 0)) FinishLayout(destinationList);
    }

    static void Spark(Graphics g, float x, float y, float radius, Color color)
    {
        using (var soft = new SolidBrush(Color.FromArgb(color.A / 6, color)))
            g.FillEllipse(soft, x - radius * 2, y - radius * 2, radius * 4, radius * 4);
        using (var brush = new SolidBrush(color))
        {
            float d = radius * .25f;
            g.FillPolygon(brush, new[] { new PointF(x, y - radius * 1.4f), new PointF(x + d, y - d),
                new PointF(x + radius, y), new PointF(x + d, y + d), new PointF(x, y + radius * 1.4f),
                new PointF(x - d, y + d), new PointF(x - radius, y), new PointF(x - d, y - d) });
        }
    }

    void DrawTransition(Point pointer)
    {
        var area = Screen.FromPoint(pointer).WorkingArea;
        int side = burst.Side;
        Point location = frozenWheel ?? new Point(
            Math.Max(area.Left, Math.Min(pointer.X - side / 2, area.Right - side)),
            Math.Max(area.Top, Math.Min(pointer.Y - side / 2, area.Bottom - side)));
        burst.Render(window, location, pointer, ListProgress);
        surface.PresentTransition(burst.Pixels, burst.Size, burst.Location);
        if (window.Opacity != burst.ListOpacity)
        {
            window.Opacity = burst.ListOpacity;
            window.Appearance.PresentListEdges(burst.ListOpacity);
        }
    }

    void DrawPressure(Graphics g)
    {
        if (Pressure <= 0) return;
        var style = window.Appearance;
        float span = (float)(33 + Pressure * 40), radius = (float)(93 + Pressure * 4);
        var color = Color.FromArgb((int)(Pressure * 215), style.Accent);
        using (var pen = new Pen(color, 1.2f))
            g.DrawArc(pen, -radius, -radius, radius * 2, radius * 2, 270 - span, 2 * span);
        foreach (int sign in new[] { -1, 1 })
        {
            double a = span * Math.PI / 180;
            Spark(g, sign * (float)Math.Sin(a) * radius, -(float)Math.Cos(a) * radius, (float)(4 * Pressure), color);
        }
    }

    // The ray can extend beyond the wheel, including when the wheel has
    // been clamped to the working area. This layer never intercepts clicks.
    void PresentRay(Point pointer)
    {
        Point center = new Point(window.Left + window.Width / 2, window.Top + window.Height / 2);
        Rectangle bounds = Rectangle.Inflate(Rectangle.FromLTRB(Math.Min(center.X, pointer.X), Math.Min(center.Y, pointer.Y),
            Math.Max(center.X, pointer.X), Math.Max(center.Y, pointer.Y)), (int)(18 * Scale), (int)(18 * Scale));
        using (var image = new Bitmap(bounds.Width, bounds.Height, PixelFormat.Format32bppPArgb))
        using (var g = Graphics.FromImage(image))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TranslateTransform(center.X - bounds.X, center.Y - bounds.Y);
            g.ScaleTransform(Scale, Scale);
            DrawRay(g);
            overlay.SetClickThrough(true);
            overlay.Update(image, bounds.Location, window.Handle);
        }
    }
}
