using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;
using System.Windows.Forms;

public sealed class TokcatLauncherTranslationInput
{
    public string Text { get; private set; }
    public static TokcatLauncherTranslationInput Parse(string input)
    {
        string value = (input ?? "").Trim();
        if (!value.StartsWith("tran", StringComparison.OrdinalIgnoreCase) ||
            (value.Length > 4 && value[4] != '+' && !char.IsWhiteSpace(value[4]))) return null;
        value = value.Substring(4).Trim();
        if (value.StartsWith("+")) value = value.Substring(1);
        return new TokcatLauncherTranslationInput { Text = value.Trim() };
    }
    public bool IsDictionaryCandidate
    {
        get { return Text.Length > 0 && Text.Length <= 128 && Regex.IsMatch(Text, @"^\p{L}(?:[\p{L}\p{M}'’\-]*\p{L})?$"); }
    }
}

public sealed class TokcatLauncherTranslationProvider
{
    public string Id { get; set; }
    public string Name { get; set; }
    public string UrlTemplate { get; set; }
    public bool Enabled { get; set; }
    public TokcatLauncherTranslationProvider() { Id = Guid.NewGuid().ToString("D"); Enabled = true; }
    public static List<TokcatLauncherTranslationProvider> Defaults()
    {
        return new List<TokcatLauncherTranslationProvider>
        {
            new TokcatLauncherTranslationProvider { Id = "750f5809-c799-4e7f-b4c5-cf765d7b0001", Name = "Google 翻译", UrlTemplate = "https://translate.google.com/?sl=auto&tl=zh-CN&text={query}&op=translate" },
            new TokcatLauncherTranslationProvider { Id = "750f5809-c799-4e7f-b4c5-cf765d7b0002", Name = "Bing 翻译", UrlTemplate = "https://www.bing.com/translator?from=auto&to=zh-Hans&text={query}" }
        };
    }
    public void Validate()
    {
        Guid id;
        if (!Guid.TryParse(Id, out id) || string.IsNullOrWhiteSpace(Name) || Name.Length > 200)
            throw new InvalidDataException("请填写翻译方式名称。");
        if (string.IsNullOrEmpty(UrlTemplate) || UrlTemplate.Length > 8192 || !UrlTemplate.Contains("{query}"))
            throw new InvalidDataException("翻译地址需包含 {query}，用于填入待翻译内容。");
        var url = TokcatLauncherResolver.HttpUrl(UrlTemplate.Replace("{query}", "tokcat-query"), false);
        if (url == null || url.Host.IndexOf("tokcat-query", StringComparison.OrdinalIgnoreCase) >= 0)
            throw new InvalidDataException("翻译地址需为 HTTP(S)，将 {query} 放在路径或参数中。");
    }
    public TokcatLauncherResult Request(string text)
    {
        if (!Enabled || string.IsNullOrWhiteSpace(text)) return null;
        Validate();
        return new TokcatLauncherResult { Title = Name, Detail = text, Kind = "translation",
            Value = UrlTemplate.Replace("{query}", Uri.EscapeDataString(text)), Key = "translation:" + Id };
    }
}

// Windows has no Dictionary Services equivalent. An optional UTF-8 JSON dictionary
// keeps exact-word lookup local; an absent dictionary falls through to web providers.
public sealed class TokcatLauncherDictionary
{
    string cachedPath;
    long cachedLength, cachedWrite;
    Dictionary<string, string> entries;
    public string Lookup(string path, string text)
    {
        var input = TokcatLauncherTranslationInput.Parse("tran+" + text);
        if (!input.IsDictionaryCandidate || string.IsNullOrWhiteSpace(path)) return null;
        var info = new FileInfo(path);
        if (!info.Exists) return null;
        if (info.Length > 8 * 1024 * 1024) throw new InvalidDataException("本地词典不能超过 8 MiB。");
        long write = info.LastWriteTimeUtc.Ticks;
        if (entries == null || cachedPath != info.FullName || cachedWrite != write || cachedLength != info.Length)
        {
            string json;
            using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                if (stream.Length > 8 * 1024 * 1024) throw new InvalidDataException("本地词典不能超过 8 MiB。");
                using (var reader = new StreamReader(stream, Encoding.UTF8, true))
                {
                    var buffer = new char[8192]; var content = new StringBuilder(); int count;
                    while ((count = reader.Read(buffer, 0, buffer.Length)) > 0)
                    {
                        if (content.Length + count > 8 * 1024 * 1024) throw new InvalidDataException("本地词典不能超过 8 MiB。");
                        content.Append(buffer, 0, count);
                    }
                    json = content.ToString();
                }
            }
            var raw = new JavaScriptSerializer { MaxJsonLength = 8 * 1024 * 1024, RecursionLimit = 8 }.DeserializeObject(json) as Dictionary<string, object>;
            if (raw == null || raw.Any(p => !(p.Value is string))) throw new InvalidDataException("本地词典需为单词与释义组成的 JSON 对象。");
            var next = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var pair in raw) next[pair.Key.Normalize(NormalizationForm.FormC)] = (string)pair.Value;
            entries = next; cachedPath = info.FullName; cachedWrite = write; cachedLength = info.Length;
        }
        string definition;
        return entries.TryGetValue(text.Normalize(NormalizationForm.FormC), out definition) && !String.IsNullOrWhiteSpace(definition) ? definition : null;
    }
}

// Split only explicit dictionary notation. Copy always uses the source string.
public sealed class TokcatDictionaryEntry
{
    public enum Kind { Pronunciation, Part, Sense, Example, Text }
    public sealed class Paragraph
    {
        public Kind Style;
        public string Marker, Text;
        public Paragraph(Kind style, string text, string marker = "") { Style = style; Text = text; Marker = marker; }
    }
    const string Part = @"(?:(?:transitive|intransitive|reflexive|auxiliary|modal)[ \t]+verb|plural[ \t]+noun|noun|verb|adjective|adverb|pronoun|preposition|conjunction|exclamation|interjection|determiner|article|abbreviation|prefix|suffix)\b";
    static readonly Regex Header = new Regex(@"\A([^\s|]+(?:[ \t]+\d+)?)[ \t]+\|[ \t]*((?:BrE|AmE)[ \t]+[^|\r\n]+?)[ \t]*\|[ \t]*");
    static readonly Regex Pinyin = new Regex(@"\A([\u3400-\u9fff]+)[ \t]+([a-zA-Z\u00c0-\u024f\u1e00-\u1eff\p{M}'’·•]+)[ \t]+(?=①)");
    static readonly Regex Marker = new Regex(@"(?<sense>[①-⑳㉑-㉟㊱-㊿](?:[动名形副代数介连量助叹拟](?=[ \t]))?)|▸|\b[A-Z]\.[ \t]+(?:\[[^\]\r\n]+\][ \t]+|(?:[a-z'-]+[ \t]+){0,4}?)" + Part);
    public readonly List<Paragraph> Paragraphs = new List<Paragraph>();
    public readonly string Original;

    public TokcatDictionaryEntry(string definition)
    {
        Original = definition;
        // A value can occupy the entire 8 MiB dictionary. Keep unusually
        // large entries selectable without issuing thousands of native edits.
        if (definition.Length > 65536) { Paragraphs.Add(new Paragraph(Kind.Text, definition)); return; }
        string body = definition;
        Match header = Header.Match(body);
        if (!header.Success) header = Pinyin.Match(body);
        if (header.Success)
        {
            Paragraphs.Add(new Paragraph(Kind.Pronunciation, header.Groups[2].Value, header.Groups[1].Value));
            body = body.Substring(header.Length);
            var part = Regex.Match(body, @"\A" + Part);
            if (part.Success) { Paragraphs.Add(new Paragraph(Kind.Part, part.Value)); body = body.Substring(part.Length); }
        }
        Match marker = Marker.Match(body);
        if (!marker.Success && Paragraphs.Count == 0) { Paragraphs.Add(new Paragraph(Kind.Text, definition)); return; }
        string lead = (marker.Success ? body.Substring(0, marker.Index) : body).Trim();
        if (lead.Length > 0) Paragraphs.Add(new Paragraph(Kind.Text, lead));
        while (marker.Success)
        {
            if (Paragraphs.Count >= 512)
            {
                Paragraphs.Add(new Paragraph(Kind.Text, body.Substring(marker.Index)));
                break;
            }
            int start = marker.Index + marker.Length;
            Match next = marker.NextMatch();
            string content = body.Substring(start, (next.Success ? next.Index : body.Length) - start).Trim();
            if (marker.Value == "▸") Paragraphs.Add(new Paragraph(Kind.Example, content, marker.Value));
            else if (marker.Groups["sense"].Success) Paragraphs.Add(new Paragraph(Kind.Sense, content, marker.Value));
            else
            {
                Paragraphs.Add(new Paragraph(Kind.Part, marker.Value));
                if (content.Length > 0) Paragraphs.Add(new Paragraph(Kind.Text, content));
            }
            marker = next;
        }
    }
}

// Native selection, keyboard copying and scrolling for both launcher layouts.
sealed class TokcatDictionaryReader : RichTextBox
{
    public const int MaxBodyHeight = 320;
    struct Run { public int Start, Length; public bool Detail; }
    readonly List<Run> runs = new List<Run>();
    string original, title;
    Color ink, muted, accent;
    int measured;
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr handle, int message, IntPtr w, IntPtr l);
    protected override CreateParams CreateParams
    {
        get { var p = base.CreateParams; p.ExStyle |= 0x20; return p; } // Paint over the launcher background.
    }
    public TokcatDictionaryReader()
    {
        BorderStyle = BorderStyle.None; ReadOnly = true; DetectUrls = false;
        ScrollBars = RichTextBoxScrollBars.Vertical; Font = new Font("Microsoft YaHei UI", 10.5f);
        ContentsResized += delegate(object sender, ContentsResizedEventArgs e) { measured = e.NewRectangle.Height; };
    }
    void SetEntry(string source, string heading)
    {
        original = source; title = heading;
        runs.Clear();
        var text = new StringBuilder();
        foreach (var row in new TokcatDictionaryEntry(source).Paragraphs)
        {
            bool part = row.Style == TokcatDictionaryEntry.Kind.Part;
            bool pronunciation = row.Style == TokcatDictionaryEntry.Kind.Pronunciation;
            bool detail = pronunciation || row.Style == TokcatDictionaryEntry.Kind.Example;
            if (text.Length > 0) text.Append(part ? "\n\n" : "\n");
            int offset = text.Length;
            if (row.Style == TokcatDictionaryEntry.Kind.Example) text.Append("　");
            if (row.Marker.Length > 0 && !(pronunciation && row.Marker == title)) text.Append(row.Marker).Append("  ");
            int prefix = text.Length - offset;
            text.Append(row.Text.Replace("\r\n", "\n").Replace('\r', '\n'));
            if (part || detail || prefix > 0)
                runs.Add(new Run { Start = offset, Length = detail || part ? text.Length - offset : prefix, Detail = detail });
        }
        Text = text.ToString();
    }

    public int Display(string source, string heading, Color foreground, Color secondary, Color highlight)
    {
        bool same = source == original && title == heading;
        if (same && ink == foreground && muted == secondary && accent == highlight) return measured;
        int first = same ? SendMessage(Handle, 0x00CE, IntPtr.Zero, IntPtr.Zero).ToInt32() : 0;
        int start = same ? SelectionStart : 0, length = same ? SelectionLength : 0;
        ink = foreground; muted = secondary; accent = highlight;
        SendMessage(Handle, 0x000B, IntPtr.Zero, IntPtr.Zero);
        try
        {
            if (!same) SetEntry(source, heading);
            SelectAll();
            if (!same) SelectionFont = Font;
            SelectionColor = ink;
            using (var bold = new Font(Font, FontStyle.Bold))
            using (var small = new Font(Font.FontFamily, 9.75f))
            {
                foreach (var run in runs)
                {
                    Select(run.Start, run.Length);
                    if (!same) SelectionFont = run.Detail ? small : bold;
                    SelectionColor = run.Detail ? muted : accent;
                }
            }
            Select(start, length);
            int delta = first - SendMessage(Handle, 0x00CE, IntPtr.Zero, IntPtr.Zero).ToInt32();
            if (delta != 0) SendMessage(Handle, 0x00B6, IntPtr.Zero, new IntPtr(delta));
        }
        finally { SendMessage(Handle, 0x000B, new IntPtr(1), IntPtr.Zero); Invalidate(); }
        if (measured <= 0) measured = TextRenderer.MeasureText(Text, Font, new Size(Math.Max(1, Width - SystemInformation.VerticalScrollBarWidth), int.MaxValue), TextFormatFlags.WordBreak).Height;
        return measured;
    }
}
