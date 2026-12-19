using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading;

public sealed class TokcatApplicationTraffic
{
    public sealed class Row {
        public string Name, Path;
        public int Processes, Connections;
        public double Down, Up;
        public double Value(int filter) { return filter == 1 ? Down : filter == 2 ? Up : Down + Up; }
    }
    readonly Dictionary<string, Row> rows = new Dictionary<string, Row>(StringComparer.OrdinalIgnoreCase);
    public int Connections { get; private set; }
    public double Down { get; private set; }
    public double Up { get; private set; }
    public double Total(int filter) { return filter == 1 ? Down : filter == 2 ? Up : Down + Up; }
    Row Application(string name, string path) {
        Row row;
        string key = String.IsNullOrEmpty(path) ? name : path;
        if (!rows.TryGetValue(key, out row)) rows[key] = row = new Row { Name = name, Path = path };
        return row;
    }
    public void AddConnections(string name, string path, int count) {
        if (count <= 0) return;
        Row row = Application(name, path);
        row.Connections += count; row.Processes++;
        Connections += count;
    }
    public List<Row> RankConnections() {
        var result = new List<Row>();
        foreach (Row row in rows.Values) if (row.Connections > 0) result.Add(row);
        result.Sort(delegate(Row a, Row b) {
            int byCount = b.Connections.CompareTo(a.Connections);
            return byCount != 0 ? byCount : StringComparer.OrdinalIgnoreCase.Compare(a.Name, b.Name);
        });
        return result;
    }
    public double ConnectionShare(Row row) {
        return Connections == 0 ? 0 : (double)row.Connections / Connections;
    }
    public void Add(string name, string path, double down, double up) {
        if (!(down >= 0 && up >= 0 && down + up > 0)) return;
        Row row = Application(name, path);
        row.Down += down; row.Up += up; row.Processes++;
        Down += down; Up += up;
    }
    public List<Row> Rank(int filter) {
        var result = new List<Row>();
        foreach (Row row in rows.Values) if (row.Value(filter) > 0) result.Add(row);
        result.Sort(delegate(Row a, Row b) {
            int byTraffic = b.Value(filter).CompareTo(a.Value(filter));
            return byTraffic != 0 ? byTraffic : StringComparer.OrdinalIgnoreCase.Compare(a.Name, b.Name);
        });
        return result;
    }
    public static TokcatApplicationTraffic[] ReadFrame(BinaryReader reader) {
        double seconds = reader.ReadDouble();
        int count = reader.ReadInt32();
        if (count < 0 || count > 65536) throw new InvalidDataException();
        var frame = new [] { new TokcatApplicationTraffic(), new TokcatApplicationTraffic() };
        var names = new ProcessNames();
        for (int i = 0; i < count; i++) {
            int pid = reader.ReadInt32();
            string name, path;
            names.Resolve(pid, out name, out path);
            foreach (var scope in frame) {
                long down = reader.ReadInt64(), up = reader.ReadInt64();
                if (seconds >= 0.2 && seconds < 5) scope.Add(name, path, down / seconds, up / seconds);
            }
        }
        return seconds >= 0.2 && seconds < 5 ? frame : null;
    }
    internal sealed class ProcessNames {
        // Query only the image path. For protected processes, use the names
        // Windows exposes in its process list, fetched at most once per frame.
        [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(int access, bool inherit, int pid);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        static extern bool QueryFullProcessImageName(IntPtr process, int flags, StringBuilder path, ref int length);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
        readonly StringBuilder buffer = new StringBuilder(1024);
        Dictionary<int,string> fallback;
        string ImagePath(int pid) {
            IntPtr process = OpenProcess(0x1000, false, pid); // PROCESS_QUERY_LIMITED_INFORMATION
            if (process == IntPtr.Zero) return null;
            try {
                int size = buffer.Capacity;
                return QueryFullProcessImageName(process, 0, buffer, ref size) ? buffer.ToString() : null;
            } finally { CloseHandle(process); }
        }
        public void Resolve(int pid, out string name, out string path) {
            path = ImagePath(pid);
            name = Path.GetFileNameWithoutExtension(path);
            if (!String.IsNullOrEmpty(name)) return;
            if (fallback == null) {
                fallback = new Dictionary<int,string>();
                try {
                    foreach (var process in Process.GetProcesses()) {
                        using (process) {
                            try { fallback[process.Id] = process.ProcessName; }
                            catch (InvalidOperationException) {} catch (Win32Exception) {}
                        }
                    }
                } catch (InvalidOperationException) {} catch (Win32Exception) {}
            }
            if (!fallback.TryGetValue(pid, out name) || String.IsNullOrEmpty(name)) name = "PID " + pid;
        }
    }
}

public static class TokcatTcpConnections
{
    const int OwnerPidConnections = 4, Established = 5, InsufficientBuffer = 122;
    [DllImport("iphlpapi.dll")]
    static extern int GetExtendedTcpTable([Out] byte[] table, ref int size, bool sort, int family, int type, int reserved);

    static bool Loopback(byte[] data, int offset, bool ipv6) {
        if (!ipv6) return data[offset] == 127;
        for (int i = 0; i < 10; i++) if (data[offset+i] != 0) return false;
        int prefix = BitConverter.ToUInt16(data, offset+10);
        if (prefix == 65535) return data[offset+12] == 127;
        return prefix == 0 && BitConverter.ToInt32(data, offset+12) == 0x01000000;
    }

    static void Count(Dictionary<int,int[]> counts, bool ipv6) {
        int size = 0;
        byte[] table = null;
        for (int attempt = 0; attempt < 4; attempt++) {
            int code = GetExtendedTcpTable(table, ref size, false, ipv6 ? 23 : 2, OwnerPidConnections, 0);
            if (ipv6 && code == 50) return; // ERROR_NOT_SUPPORTED
            if (code == InsufficientBuffer && size > 0 && size <= 64*1024*1024) {
                size += 4096; // Allow for sockets opened between the size query and the read.
                table = new byte[size];
                continue;
            }
            if (code != 0) throw new Win32Exception(code);
            // DWORD count followed by MIB_TCPROW_OWNER_PID or MIB_TCP6ROW_OWNER_PID.
            int stride = ipv6 ? 56 : 24;
            if (table == null || table.Length < 4) throw new InvalidDataException();
            int rows = BitConverter.ToInt32(table, 0);
            if (rows < 0 || rows > (table.Length-4)/stride) throw new InvalidDataException();
            for (int i = 0, offset = 4; i < rows; i++, offset += stride) {
                if (BitConverter.ToInt32(table, offset + (ipv6 ? 48 : 0)) != Established) continue;
                int pid = BitConverter.ToInt32(table, offset + stride-4);
                if (pid <= 0) continue;
                bool loopback = Loopback(table, offset + (ipv6 ? 0 : 4), ipv6) ||
                                Loopback(table, offset + (ipv6 ? 24 : 12), ipv6);
                int[] pair;
                if (!counts.TryGetValue(pid, out pair)) counts[pid] = pair = new int[2];
                pair[loopback ? 1 : 0]++;
            }
            return;
        }
        throw new Win32Exception(InsufficientBuffer);
    }

    public static TokcatApplicationTraffic[] Read() {
        var counts = new Dictionary<int,int[]>();
        Count(counts, false);
        Count(counts, true);
        var frame = new [] { new TokcatApplicationTraffic(), new TokcatApplicationTraffic() };
        var names = new TokcatApplicationTraffic.ProcessNames();
        foreach (var entry in counts) {
            string name, path;
            names.Resolve(entry.Key, out name, out path);
            for (int i = 0; i < frame.Length; i++) frame[i].AddConnections(name, path, entry.Value[i]);
        }
        return frame;
    }
}

// Use only the current token. If tracing is unavailable, read the TCP table in-process.
internal sealed class TokcatTrafficClient : IDisposable
{
    volatile NamedPipeServerStream pipe;
    volatile bool stopped;
    internal sealed class Sample {
        public readonly bool ConnectionsOnly, Failed;
        public readonly TokcatApplicationTraffic[] Frame;
        public Sample(bool connectionsOnly, TokcatApplicationTraffic[] frame = null, bool failed = false) {
            ConnectionsOnly = connectionsOnly; Frame = frame; Failed = failed;
        }
    }
    public volatile Sample Latest;
    static bool CanTrace() {
        try {
            using (var identity = WindowsIdentity.GetCurrent()) {
                var principal = new WindowsPrincipal(identity);
                return principal.IsInRole(WindowsBuiltInRole.Administrator) ||
                    principal.IsInRole(new SecurityIdentifier("S-1-5-32-559")); // Performance Log Users
            }
        } catch (System.Security.SecurityException) { return false; }
    }
    public TokcatTrafficClient(string helper) {
        Latest = new Sample(!File.Exists(helper) || !CanTrace());
        new Thread(delegate() { Read(helper); }) { IsBackground = true, Name = "tokcat traffic reader" }.Start();
    }

    void Read(string helper) {
        if (!Latest.ConnectionsOnly) {
            try { Trace(helper); }
            catch (Exception) { Latest = new Sample(true); }
        }
        while (!stopped) {
            try { Latest = new Sample(true, TokcatTcpConnections.Read()); }
            catch (Exception) { Latest = new Sample(true, null, true); }
            Thread.Sleep(1000);
        }
    }

    void Trace(string helper) {
        string token = Guid.NewGuid().ToString("N");
        using (var stream = new NamedPipeServerStream("TokcatTraffic-" + token, PipeDirection.In, 1,
            PipeTransmissionMode.Byte, PipeOptions.Asynchronous)) {
            pipe = stream;
            if (stopped) return;
            var start = new ProcessStartInfo {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                Arguments = "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File \"" + helper + "\" -Token " + token,
                WorkingDirectory = Environment.SystemDirectory, UseShellExecute = false,
                WindowStyle = ProcessWindowStyle.Hidden, CreateNoWindow = true
            };
            using (var child = Process.Start(start)) {
                if (child == null) throw new IOException();
                var pending = pipe.BeginWaitForConnection(null, null);
                using (var ready = pending.AsyncWaitHandle) {
                    for (int i = 0; !ready.WaitOne(200); i++) {
                        if (stopped) return;
                        if (child.HasExited || i >= 75) throw new IOException();
                    }
                    pipe.EndWaitForConnection(pending);
                }
                using (var reader = new BinaryReader(pipe)) {
                    int code = reader.ReadInt32();
                    if (code != 0) throw new Win32Exception(code);
                    while (!stopped) Latest = new Sample(false, TokcatApplicationTraffic.ReadFrame(reader));
                }
            }
        }
    }
    public void Dispose() {
        stopped = true;
        var stream = pipe;
        if (stream != null) stream.Dispose();
    }
}
