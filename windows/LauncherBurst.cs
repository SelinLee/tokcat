using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Linq;
using System.Runtime.InteropServices;

// A transition owns one wheel snapshot and one deterministic cloud. Time
// is an absolute phase, so reversing Tab never respawns or skips particles.
internal sealed class TokcatLauncherBurst
{
    const int InputCount = 1856, ResultCount = 3072;
    const double First = .115, Last = .290, Rate = 1.18;
    struct Grain
    {
        public int Row;
        public Color Tint;
        public double X, Y, TangentX, TangentY, U, V, Lead, Bend, Depth, Diameter, From, To;
        public byte Cell;
    }

    readonly Grain[] grains;
    System.Threading.Tasks.Task preparation;
    readonly int side;
    readonly float scale;
    readonly Color left, right, glint, core;
    readonly int[] wheel;
    readonly TokcatRadialMotion.Entry[] settledEntries;
    readonly TokcatLauncherFilm palette;
    readonly bool light;
    readonly double pressure;
    readonly byte[] cells;
    readonly double[] threshold = new double[256];
    readonly int[] coverage = new int[256];
    int[] pixels;
    int width, height;
    public Size Size { get { return new Size(width, height); } }
    public int[] Pixels { get { return pixels; } }
    public int Count { get { return grains.Length; } }
    public int Side { get { return side; } }
    public Point Location { get; private set; }
    public double ListOpacity { get; private set; }

    static Color Mix(Color a, Color b, double t)
    {
        return Color.FromArgb((int)(a.R + (b.R - a.R) * t), (int)(a.G + (b.G - a.G) * t), (int)(a.B + (b.B - a.B) * t));
    }
    static double Ease(double x)
    {
        x = Math.Max(0, Math.Min(1, x));
        return x * x * (3 - 2 * x);
    }

    public TokcatLauncherBurst(int width, TokcatLauncherWindow window)
    {
        var radial = window.Radial;
        var style = window.Appearance;
        var film = style.Film;
        if (!radial.Motion.IsAnimating) settledEntries = radial.Motion.Entries;
        palette = film; light = style.IsLight; pressure = radial.Pressure;
        double mix = style.IsLight ? .32 : .14;
        left = film == null ? style.Accent : Mix(film.Left, style.Foreground, mix);
        right = film == null ? style.SecondaryAccent : Mix(film.Right, style.Foreground, mix);
        glint = film == null ? style.Secondary : style.Accent;
        core = film == null ? Color.FromArgb(232, 255, 245) : film.Light;
        side = width;
        scale = radial.Scale;
        wheel = new int[side * side];
        cells = new byte[wheel.Length];
        var visible = radial.Motion.Entries.Where(e => e.Pose.Opacity > .015).ToArray();
        grains = new Grain[InputCount + (visible.Length == 0 ? 0 : ResultCount)];
        var items = radial.AccessibleItems;
        var rows = visible.Select(e => Array.FindIndex(items, item => item.Key == e.Id)).ToArray();
        var arcs = visible.Select(e => new TokcatRadialMotion.Entry { Pose = e.Pose.Copy(), Departing = e.Departing }).ToArray();
        // The worker only needs the captured geometry. Never read a control,
        // editor, or live animation pose from the thread pool.
        preparation = System.Threading.Tasks.Task.Run(() => BuildCloud(arcs, rows));
    }

    void BuildCloud(TokcatRadialMotion.Entry[] visible, int[] rows)
    {
        // The grain and the glass beneath it use the same threshold. The
        // crown breaks up first, progressing outwards over the visible arcs.
        for (int i = 0; i < 256; i++) threshold[i] = First + i * (Last - First) / 255;
        int size = (int)Math.Ceiling(side / (1.55 * scale));
        var levels = new byte[size * size];
        var random = new Random(0x31ac);
        var columns = new double[size];
        for (int x = 0; x < size; x++)
            columns[x] = .23 * Math.Abs((x + .5) * 2 / size - 1) + .035 * Math.Sin(x * .22);
        for (int y = 0; y < size; y++)
        {
            double row = .48 * (y + .5) / size + .025 * Math.Cos(y * .41);
            for (int x = 0; x < size; x++)
                levels[y * size + x] = (byte)Math.Max(0, Math.Min(255, (row + columns[x] + random.NextDouble() * .29) * 255));
        }
        for (int y = 0; y < side; y++)
            for (int x = 0; x < side; x++) cells[y * side + x] = levels[(y * size / side) * size + x * size / side];

        random = new Random(0x292bd);
        for (int i = 0; i < grains.Length; i++)
        {
            bool input = i < InputCount;
            int sector = input ? -1 : (i - InputCount) * visible.Length / ResultCount;
            var entry = input ? null : visible[sector];
            double angle = input ? -Math.PI / 2 : entry.Pose.Angle;
            double radius = input ? 76 * (1 + .054 * pressure) : entry.Pose.Radius;
            double span = input ? Math.PI : Math.Max(.04, entry.Pose.Span * (1 - entry.Pose.Compression * .12) - .044);
            double u = i * .61803398875 % 1, sign = (i & 1) == 0 ? 1 : -1, inset = random.NextDouble();
            double a = angle + (u - .5) * span * (Math.Sin(angle) > 0 ? -1 : 1);
            double r = (radius + sign * TokcatRadialLayout.Thickness * .48 * inset) * scale;
            double cos = Math.Cos(a), sin = Math.Sin(a);
            double x = side * .5 + cos * r, y = side * .5 + sin * r;
            double radialFade = 1 - Ease((inset - .38) / .62), endFade = Ease(Math.Min(u, 1 - u) / .08);
            double tint = random.NextDouble();
            grains[i] = new Grain {
                Row = input ? -1 : rows[sector],
                U = u, V = sign * inset * (y > side / 2 ? 1 : -1),
                X = x, Y = y, TangentX = -sign * sin, TangentY = sign * cos,
                Cell = cells[Math.Max(0, Math.Min(side - 1, (int)y)) * side + Math.Max(0, Math.Min(side - 1, (int)x))],
                From = (input ? 1 : Math.Min(1, entry.Pose.Opacity)) * (.04 + .96 * radialFade * endFade),
                To = !input && entry.Departing ? 0 : .85 - .64 * Ease((inset - .68) / .32),
                Depth = random.NextDouble(), Lead = (random.NextDouble() - .5) * 1.52, Bend = random.NextDouble() * 2 - 1,
                Diameter = (.54 + .80 * Math.Pow(random.NextDouble(), 2.5) + 2.5 * Math.Pow(random.NextDouble(), 86)) * scale,
                Tint = tint > .88 ? core : tint > .69 ? glint : tint > .44 - u * .2 ? right : left
            };
        }
    }

    public void ReadWheel(Bitmap image)
    {
        var data = image.LockBits(new Rectangle(Point.Empty, image.Size), ImageLockMode.ReadOnly, PixelFormat.Format32bppPArgb);
        try { Marshal.Copy(data.Scan0, wheel, 0, wheel.Length); }
        finally { image.UnlockBits(data); }
    }

    // While the same settled slots are visible their particle seeds and
    // dissolve map are identical. Refresh the text, caret and fog pixels.
    public bool Matches(int width, TokcatLauncherWindow window)
    {
        var radial = window.Radial;
        return width == side && radial.Scale == scale && radial.Pressure == pressure &&
            window.Appearance.Film == palette && window.Appearance.IsLight == light &&
            !radial.Motion.IsAnimating && settledEntries == radial.Motion.Entries;
    }

    // The list stays live for editing and native selection. Use its real
    // layer opacity for arrival, so a grain never fades out twice.
    public void Render(TokcatLauncherWindow window, Point origin, Point pointer, double phase)
    {
        if (preparation != null)
        {
            preparation.GetAwaiter().GetResult();
            preparation = null;
        }
        Rectangle list = window.Bounds;
        Rectangle bounds = Rectangle.Inflate(Rectangle.Union(new Rectangle(origin, new Size(side, side)), list),
            (int)(50 * scale), (int)(50 * scale));
        Location = bounds.Location;
        width = bounds.Width; height = bounds.Height;
        int area = width * height;
        if (pixels == null || pixels.Length < area) pixels = new int[area];
        else Array.Clear(pixels, 0, area);
        double progress = Math.Min(phase, 1 - phase) * Rate;
        ListOpacity = phase > .5 ? 1 - Ease((progress - .08) / .24) : 0;
        int ox = origin.X - bounds.X, oy = origin.Y - bounds.Y;
        for (int i = 0; i < coverage.Length; i++)
            coverage[i] = (int)Math.Round(256 * (1 - Ease((progress - threshold[i] + First) / (2 * First))));
        if (phase < .5 && coverage[255] > 0)
        {
            for (int y = 0; y < side; y++)
            {
                int source = y * side, dest = (oy + y) * width + ox;
                for (int x = 0; x < side; x++, source++, dest++)
                {
                    uint c = (uint)wheel[source];
                    if (c == 0) continue;
                    uint k = (uint)coverage[cells[source]];
                    pixels[dest] = (int)((((c & 0xff00ff) * k >> 8) & 0xff00ff) | ((((c >> 8) & 0xff00ff) * k) & 0xff00ff00));
                }
            }
        }
        int first = window.Results.TopIndex, row = window.Results.ItemHeight;
        int resultsY = window.Results.Top, visible = window.Results.Height / row, inputHeight = window.InputHeight;
        list.Offset(-bounds.X, -bounds.Y);
        foreach (var p in grains)
        {
            double birth = phase < .5 ? 1 - coverage[p.Cell] / 256.0 : 1 - ListOpacity;
            if (birth <= .01) continue;
            int index = p.Row - first;
            bool hasRow = p.Row < 0 || (index >= 0 && index < visible);
            bool header = p.Row < 0 || !hasRow;
            double sx = ox + p.X, sy = oy + p.Y;
            double inset = (header ? 7 : 12) * scale;
            double tx = list.Left + inset + p.U * (list.Width - 2 * inset);
            double ty = list.Top + (header ? inputHeight * .5 : resultsY + (index + .5) * row)
                + p.V * ((header ? inputHeight : row) * .5 - 4 * scale);
            double dx = tx - sx, dy = ty - sy, distance = Math.Max(1, Math.Sqrt(dx * dx + dy * dy));
            double release = .17 + threshold[p.Cell] * .33;
            double landing = .86 - .08 * (1 - Math.Abs(p.U * 2 - 1)) - .055 * (1 - (ty - list.Top) / list.Height) - .04 * p.Depth;
            double t = Ease((phase - release) / (landing - release)), u = t + p.Lead * t * (1 - t);
            double flight = 4 * t * (1 - t);
            double bend = 4 * u * (1 - u) * p.Bend * (13 * scale + 22 * p.Depth * scale + Math.Min(14 * scale, distance * .05)) / distance;
            double x = sx + u * dx - bend * dy, y = sy + u * dy + bend * dx;
            if (phase < release)
            {
                double ignite = threshold[p.Cell] / Rate - .025;
                double slide = Ease((phase - ignite) / (release - ignite));
                slide = 32 * scale * p.Lead * slide * (1 - slide);
                x += p.TangentX * slide; y += p.TangentY * slide;
            }
            double flicker = .97 + .18 * Math.Sin(phase * 29 + p.Depth * 61);
            double alpha = Math.Min(1, birth * (p.From * (1 - t) + (hasRow ? p.To : 0) * t) * flicker * (1 - .27 * p.Depth));
            if (alpha < .02) continue;
            double d = p.Diameter * (.78 + .55 * flight + .18 * birth * (1 - flight));
            if (p.Diameter > 1.39 * scale)
            {
                if (flight > 0)
                {
                    double length = Math.Min(5.5 * scale, distance * .018) * flight;
                    for (int k = -3; k <= 3; k++)
                    {
                        double offset = k / 3.0 * length / distance;
                        Dust(x + dx * offset, y + dy * offset, p.Tint, alpha * .28);
                    }
                    if (p.Diameter > 2.97 * scale) Beacon(x, y, (10 + 6 * flight) * scale, alpha * flight * .74);
                }
                Glow(x, y, 3.1 * d, p.Tint, alpha);
            }
            else Dust(x, y, p.Tint, Math.Min(1, alpha * d * d * 1.5));
        }
        double beacon = Ease((Math.Min(phase, 1 - phase) - .01) / .26) * (.94 + .06 * Math.Sin(phase * 21));
        Beacon(pointer.X - bounds.X, pointer.Y - bounds.Y, 29 * scale, beacon);
    }

    // Composite the entire cloud in premultiplied BGRA. Small sparks are
    // subpixel splats rather than thousands of per-frame GDI+ brush objects.
    void Over(int x, int y, Color color, double opacity)
    {
        if ((uint)x >= width || (uint)y >= height || opacity < .002) return;
        int a = Math.Min(255, (int)(255 * opacity + .5)), inverse = 255 - a;
        int index = y * width + x;
        uint dst = (uint)pixels[index];
        int alpha = a + (int)(dst >> 24) * inverse / 255;
        int red = (color.R * a + (int)((dst >> 16) & 255) * inverse) / 255;
        int green = (color.G * a + (int)((dst >> 8) & 255) * inverse) / 255;
        int blue = (color.B * a + (int)(dst & 255) * inverse) / 255;
        pixels[index] = alpha << 24 | red << 16 | green << 8 | blue;
    }

    void Dust(double x, double y, Color color, double alpha)
    {
        int i = (int)x, j = (int)y;
        double u = x - i, v = y - j;
        Over(i, j, color, alpha * (1 - u) * (1 - v));
        Over(i + 1, j, color, alpha * u * (1 - v));
        Over(i, j + 1, color, alpha * (1 - u) * v);
        Over(i + 1, j + 1, color, alpha * u * v);
    }

    void Glow(double x, double y, double radius, Color color, double alpha)
    {
        for (int j = (int)(y - radius); j <= y + radius; j++)
            for (int i = (int)(x - radius); i <= x + radius; i++)
            {
                double u = (i - x) / radius, v = (j - y) / radius;
                double d = u * u + v * v;
                if (d < 1) Over(i, j, d < .02 ? core : color, alpha * Math.Min(1, 1.6 * (1 - d) / (1 + 41 * d)));
            }
    }

    void Beacon(double x, double y, double radius, double alpha)
    {
        if (alpha < .01) return;
        for (int j = (int)(y - radius); j <= y + radius; j++)
            for (int i = (int)(x - radius); i <= x + radius; i++)
            {
                double u = Math.Abs(i - x) / radius, v = Math.Abs(j - y) / radius;
                double d = u * u + v * v;
                if (d >= 1) continue;
                Over(i, j, left, alpha * (1 - d) / (1 + 17 * d));
                double rays = Math.Max(0, 1 - Math.Min(u, v) * 21);
                Over(i, j, core, alpha * rays * (1 - Math.Sqrt(d)));
            }
        Glow(x, y, radius * .45, glint, alpha);
    }
}
