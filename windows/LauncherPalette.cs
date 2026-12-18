using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Windows.Forms;

// Same IDs, gradient stops and sRGB colors as App/Launcher/LauncherPalette.swift.
public sealed class TokcatLauncherFilm
{
    public static readonly TokcatLauncherFilm[] All = {
        new TokcatLauncherFilm("tokyo", "东京午夜", 0xF4E6D2, 0xE59654, 0x1F6E6A, 0x0A1114),
        new TokcatLauncherFilm("california", "加州薄雾", 0xFCE3C4, 0xE08266, 0x6A587B, 0x181722),
        new TokcatLauncherFilm("hongKong", "香港 1962", 0xF7DFC2, 0xB23532, 0x265952, 0x120A0A),
        new TokcatLauncherFilm("paris", "巴黎黎明", 0xF8F2EC, 0xD6A4A8, 0x5E758E, 0x171C24),
        new TokcatLauncherFilm("arrakis", "沙丘鎏金", 0xFAF0DC, 0xE2AF6F, 0x9E5B34, 0x1A130F),
        new TokcatLauncherFilm("seoul", "首尔余晖", 0xF2EDF6, 0xD47B9E, 0x3A589C, 0x0C1020),
        new TokcatLauncherFilm("nordic", "北欧寒冬", 0xEFF4F6, 0x9CB8C6, 0x335B5E, 0x0D171C),
        new TokcatLauncherFilm("rome", "罗马午后", 0xFAF1E1, 0xD97B54, 0x5E6B47, 0x1C1612),
        new TokcatLauncherFilm("ocean", "深海独白", 0xEAF3F5, 0x78B0BE, 0x244A73, 0x07111F),
        new TokcatLauncherFilm("silver", "银盐黑白", 0xF4F3EE, 0xBAB8B1, 0x545558, 0x0D0E10),
    };
    public readonly string Id, Name;
    public readonly Color Light, Left, Right, Ink;

    TokcatLauncherFilm(string id, string name, int light, int left, int right, int ink)
    {
        Id = id; Name = name;
        Light = Rgb(light); Left = Rgb(left); Right = Rgb(right); Ink = Rgb(ink);
    }

    public override string ToString() { return Id; }
    static Color Rgb(int value) { return Color.FromArgb(value >> 16, (value >> 8) & 255, value & 255); }
    public static TokcatLauncherFilm Find(string id) { return Array.Find(All, film => film.Id == id); }
    public Color Accent(Color source, bool light)
    {
        Color target = light ? Ink : Light;
        return Color.FromArgb((source.R * 35 + target.R * 65 + 50) / 100,
            (source.G * 35 + target.G * 65 + 50) / 100, (source.B * 35 + target.B * 65 + 50) / 100);
    }

    public void DrawGradient(Graphics g, Rectangle bounds)
    {
        using (var horizontal = new LinearGradientBrush(bounds, Left, Right, 0f))
        using (var vertical = new LinearGradientBrush(bounds, Light, Ink, 90f))
        {
            horizontal.InterpolationColors = new ColorBlend {
                Positions = new[] { 0f, .10f, .81f, 1f }, Colors = new[] { Left, Left, Right, Right }
            };
            vertical.InterpolationColors = new ColorBlend {
                Positions = new[] { 0f, .38f, .95f, 1f },
                Colors = new[] { Light, Color.FromArgb(0, Light), Color.FromArgb(235, Ink), Ink }
            };
            g.FillRectangle(horizontal, bounds);
            g.FillRectangle(vertical, bounds);
        }
    }

    // Composite the two gradients before applying 22% opacity. Each window
    // owns its copy so the preview and launcher can paint on separate threads.
    internal const int TextureSize = 128;
    public Bitmap CreateTint()
    {
        var bounds = new Rectangle(0, 0, TextureSize, TextureSize);
        using (var gradient = new Bitmap(bounds.Width, bounds.Height))
        using (var attributes = new ImageAttributes())
        {
            using (var g = Graphics.FromImage(gradient)) DrawGradient(g, bounds);
            attributes.SetColorMatrix(new ColorMatrix { Matrix33 = .22f });
            var tint = new Bitmap(bounds.Width, bounds.Height, PixelFormat.Format32bppPArgb);
            using (var g = Graphics.FromImage(tint)) g.DrawImage(gradient, bounds, 0, 0, bounds.Width, bounds.Height, GraphicsUnit.Pixel, attributes);
            return tint;
        }
    }
}

sealed class TokcatPaletteButton : RadioButton
{
    readonly TokcatLauncherFilm film;
    public TokcatPaletteButton(TokcatLauncherFilm film)
    {
        this.film = film;
        Appearance = Appearance.Button;
        Name = film.Id; Text = AccessibleName = film.Name;
        Cursor = Cursors.Hand;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        if (SystemInformation.HighContrast) { base.OnPaint(e); return; }
        var g = e.Graphics;
        g.Clear(BackColor);
        float scale = DeviceDpi / 96f;
        int d = (int)(14 * scale);
        var rect = Rectangle.Inflate(ClientRectangle, -2, -2);
        using (var path = new GraphicsPath())
        {
            path.AddArc(rect.Left, rect.Top, d, d, 180, 90);
            path.AddArc(rect.Right - d, rect.Top, d, d, 270, 90);
            path.AddArc(rect.Right - d, rect.Bottom - d, d, d, 0, 90);
            path.AddArc(rect.Left, rect.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            var state = g.Save();
            g.SetClip(path);
            film.DrawGradient(g, rect);
            g.Restore(state);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var pen = new Pen(Checked ? SystemColors.Highlight : Color.FromArgb(40, ForeColor), Checked ? 2 * scale : 1))
                g.DrawPath(pen, path);
        }
        rect.Height -= (int)(4 * scale);
        var flags = TextFormatFlags.HorizontalCenter | TextFormatFlags.Bottom | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis;
        TextRenderer.DrawText(g, Text, Font, rect, Color.Black, flags);
        rect.Offset(0, -1);
        TextRenderer.DrawText(g, Text, Font, rect, Color.White, flags);
        if (Checked)
        {
            int x = rect.Right - d - 5, y = 6;
            g.FillEllipse(Brushes.Black, x, y, d, d);
            using (var pen = new Pen(Color.White, 1.6f * scale))
                g.DrawLines(pen, new[] { new Point(x + d/5, y + d/2), new Point(x + d*2/5, y + d*7/10), new Point(x + d*4/5, y + d/4) });
        }
        if (Focused && ShowFocusCues) ControlPaint.DrawFocusRectangle(g, ClientRectangle);
    }
}
