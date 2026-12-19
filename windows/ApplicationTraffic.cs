using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Security.Principal;
using System.Threading;

public sealed class TokcatApplicationTraffic
{
    public sealed class Row {
        public string Name, Path;
        public int Processes;
        public double Down, Up;
        public double Value(int filter) { return filter == 1 ? Down : filter == 2 ? Up : Down + Up; }
    }
    readonly Dictionary<string, Row> rows = new Dictionary<string, Row>(StringComparer.OrdinalIgnoreCase);
    public double Down { get; private set; }
    public double Up { get; private set; }
    public double Total(int filter) { return filter == 1 ? Down : filter == 2 ? Up : Down + Up; }
    public void Add(string name, string path, double down, double up) {
        if (!(down >= 0 && up >= 0 && down + up > 0)) return;
        Row row;
        string key = String.IsNullOrEmpty(path) ? name : path;
        if (!rows.TryGetValue(key, out row)) rows[key] = row = new Row { Name = name, Path = path };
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
        for (int i = 0; i < count; i++) {
            int pid = reader.ReadInt32();
            string name = "PID " + pid, path = null;
            try {
                using (var process = Process.GetProcessById(pid)) {
                    name = process.ProcessName;
                    var module = process.MainModule;
                    if (module != null) path = module.FileName;
                }
            } catch (Win32Exception) {} catch (ArgumentException) {} catch (InvalidOperationException) {}
            foreach (var scope in frame) {
                long down = reader.ReadInt64(), up = reader.ReadInt64();
                if (seconds >= 0.2 && seconds < 5) scope.Add(name, path, down / seconds, up / seconds);
            }
        }
        return seconds >= 0.2 && seconds < 5 ? frame : null;
    }
}

// Keep the launcher and the dashboard at normal integrity. Only the small,
// user-requested ETW reader can prompt for elevation. No commands go to it.
internal sealed class TokcatTrafficClient : IDisposable
{
    readonly string token = Guid.NewGuid().ToString("N");
    readonly NamedPipeServerStream pipe;
    volatile bool stopped;
    public volatile string Error;
    public volatile TokcatApplicationTraffic[] Frame;
    public static bool NeedsPermission {
        get {
            using (var identity = WindowsIdentity.GetCurrent()) {
                var principal = new WindowsPrincipal(identity);
                return !principal.IsInRole(WindowsBuiltInRole.Administrator) &&
                    !principal.IsInRole(new SecurityIdentifier("S-1-5-32-559")); // Performance Log Users
            }
        }
    }
    public TokcatTrafficClient(string helper) {
        pipe = new NamedPipeServerStream("TokcatTraffic-" + token, PipeDirection.In, 1,
            PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
        bool elevate = NeedsPermission;
        new Thread(delegate() { Read(helper, elevate); }) { IsBackground = true, Name = "tokcat traffic reader" }.Start();
    }

    void Read(string helper, bool elevate) {
        try {
            var start = new ProcessStartInfo {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                Arguments = "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File \"" + helper + "\" -Token " + token,
                WorkingDirectory = Environment.SystemDirectory, UseShellExecute = true,
                WindowStyle = ProcessWindowStyle.Hidden, Verb = elevate ? "runas" : ""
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
                    while (!stopped) Frame = TokcatApplicationTraffic.ReadFrame(reader);
                }
            }
        } catch (Win32Exception e) {
            Error = e.NativeErrorCode == 1223 ? "已取消授权" : "无法启动应用统计（Windows " + e.NativeErrorCode + "）";
        } catch (Exception) { Error = "应用采样已中断"; }
        finally { pipe.Dispose(); }
    }
    public void Dispose() { stopped = true; pipe.Dispose(); }
}
