using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

// Stream complete JSONL records with bounded memory, even if a tool emits a
// very large output. The snapshot boundary avoids parsing a partial write.
public static class TokcatCodexLogReader {
    const int MaxLineBytes = 2 * 1024 * 1024;

    static FileStream Open(string path) {
        return new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
    }

    // Look for complete records newest first. Track byte offsets across block
    // boundaries so an image or an unfinished suffix needs no extra storage.
    public static long FindLast(string path, long end, string marker, Func<string, bool> accept) {
        using (var file = Open(path)) {
            byte[] block = new byte[65536];
            long newline = -1;
            while (end > 0) {
                int count = (int)Math.Min(block.Length, end);
                end -= count;
                ReadAt(file, end, block, count);
                int i = count;
                while (i > 0) {
                    i = Array.LastIndexOf(block, (byte)10, i - 1, i);
                    if (i < 0 && end > 0) break;
                    long offset = end + i + 1;
                    long length = newline - offset;
                    newline = offset - 1;
                    if (length <= 0 || length > MaxLineBytes) continue;
                    string line;
                    if (i + 1 + length <= count) {
                        line = Encoding.UTF8.GetString(block, i + 1, (int)length);
                    } else {
                        var split = new byte[(int)length];
                        ReadAt(file, offset, split, split.Length);
                        line = Encoding.UTF8.GetString(split);
                    }
                    if (line.Contains(marker) && accept(line)) return offset;
                }
            }
            return -1;
        }
    }

    static void ReadAt(FileStream file, long offset, byte[] bytes, int count) {
        file.Position = offset;
        for (int done = 0; done < count;) {
            int read = file.Read(bytes, done, count - done);
            if (read == 0) throw new EndOfStreamException();
            done += read;
        }
    }

    public static IEnumerable<string> Read(string path) {
        return Read(path, 0, long.MaxValue);
    }

    public static IEnumerable<string> Read(string path, long start, long end) {
        using (var file = Open(path))
        using (var line = new MemoryStream()) {
            file.Position = start;
            long remaining = Math.Min(file.Length, end) - start;
            var buffer = new byte[16384];
            bool skip = false;
            while (remaining > 0) {
                int read = file.Read(buffer, 0, (int)Math.Min(buffer.Length, remaining));
                if (read == 0) break;
                remaining -= read;
                for (int i = 0; i < read;) {
                    int newline = Array.IndexOf(buffer, (byte)10, i, read - i);
                    int size = (newline < 0 ? read : newline) - i;
                    if (line.Length + size > MaxLineBytes) skip = true;
                    if (!skip) line.Write(buffer, i, size);
                    if (newline < 0) break;
                    if (!skip && line.Length > 0) yield return Encoding.UTF8.GetString(line.GetBuffer(), 0, (int)line.Length);
                    line.SetLength(0);
                    skip = false;
                    i = newline + 1;
                }
            }
        }
    }
}
