using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Threading;

// This helper has no access to the launcher, settings or task logs. Only
// per-PID byte totals cross the one-way pipe. No trace files are created.
public sealed class TokcatNetworkTrace : IDisposable
{
    const string SessionName = "Tokcat.ApplicationTraffic";
    static Guid provider = new Guid("7dd42a49-5329-4832-8dfd-43d979153a88");
    const uint RealTime = 0x100, EventRecord = 0x10000000;
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    sealed class Properties {
        public int Size;
        public uint ProviderId;
        public ulong HistoricalContext, TimeStamp;
        public Guid Guid;
        public uint Clock = 1, Flags = 0x20000; // QPC, WNODE_FLAG_TRACED_GUID
        public uint BufferSize = 64, MinimumBuffers, MaximumBuffers, MaximumFileSize;
        public uint Mode = RealTime, FlushSeconds = 1, EnableFlags, AgeLimit;
        public uint Buffers, FreeBuffers, Lost, Written, LogLost, RealTimeLost;
        public IntPtr LoggerThread;
        public int FileOffset, NameOffset;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=1024)] public string Name;
        public Properties() {
            Size = Marshal.SizeOf(typeof(Properties));
            NameOffset = (int)Marshal.OffsetOf(typeof(Properties), "Name");
        }
    }
    // EVENT_TRACE and TRACE_LOGFILE_HEADER contain unions and a native time
    // zone structure. Only their sizes are needed by this consumer.
    [StructLayout(LayoutKind.Sequential, Size=88)] struct CurrentEvent { public long Alignment; }
    [StructLayout(LayoutKind.Sequential)]
    struct LogHeader {
        public long BootInfo, ProcessorInfo, EndTime, FileInfo, ModeInfo;
        public Guid LogInstance;
        public IntPtr LoggerName, FileName;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst=172)] public byte[] Zone;
        public long BootTime, Frequency, StartTime, Flags;
    }
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    sealed class LogFile {
        public IntPtr FileName;
        public string LoggerName = SessionName;
        public long Time;
        public uint Read, Mode = RealTime | EventRecord;
        public CurrentEvent Event;
        public LogHeader Header = new LogHeader { Zone = new byte[172] };
        public IntPtr BufferCallback;
        public uint BufferSize, Filled, Lost;
        public Callback Receive;
        public uint Kernel;
        public IntPtr Context;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Record {
        public ushort Size, HeaderType, Flags, Property;
        public uint ThreadId, ProcessId;
        public long Time;
        public Guid Provider;
        public ushort Id;
        public byte Version, Channel, Level, Opcode;
        public ushort Task;
        public ulong Keywords, CpuTime;
        public Guid Activity;
        public uint BufferContext;
        public ushort ExtendedCount, Length;
        public IntPtr ExtendedData, Data, Context;
    }
    delegate void Callback(ref Record record);
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode)] static extern uint StartTrace(out ulong session, string name, [In, Out] Properties props);
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode)] static extern uint ControlTrace(ulong session, string name, [In, Out] Properties props, uint code);
    [DllImport("advapi32.dll")] static extern uint EnableTraceEx2(ulong session, ref Guid id, uint control, byte level, ulong keywords, ulong all, uint timeout, IntPtr parameters);
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern ulong OpenTrace([In, Out] LogFile file);
    [DllImport("advapi32.dll")] static extern uint ProcessTrace(ref ulong handle, uint count, IntPtr start, IntPtr end);
    [DllImport("advapi32.dll")] static extern uint CloseTrace(ulong handle);

    readonly object gate = new object();
    readonly LogFile log = new LogFile();
    Dictionary<int,long[]> totals = new Dictionary<int,long[]>();
    ulong session, consumer = UInt64.MaxValue;
    Thread worker;
    volatile bool ended;
    public void Start() {
        ulong handle;
        uint error = StartTrace(out handle, SessionName, new Properties());
        if (error != 0) throw new Win32Exception((int)error);
        session = handle;
        log.Receive = OnEvent;
        consumer = OpenTrace(log);
        if (consumer == UInt64.MaxValue || (IntPtr.Size == 4 && consumer == UInt32.MaxValue))
            throw new Win32Exception(Marshal.GetLastWin32Error());
        error = EnableTraceEx2(session, ref provider, 1, 5, 0x30, 0, 2000, IntPtr.Zero);
        if (error != 0) throw new Win32Exception((int)error);
        worker = new Thread(delegate() {
            ulong trace = consumer;
            ProcessTrace(ref trace, 1, IntPtr.Zero, IntPtr.Zero);
            ended = true;
        }) { IsBackground = true };
        worker.Start();
    }

    static bool Loopback(IntPtr data, int offset, bool ipv6) {
        if (!ipv6) return Marshal.ReadByte(data, offset) == 127;
        for (int i = 0; i < 10; i++) if (Marshal.ReadByte(data, offset+i) != 0) return false;
        int prefix = (ushort)Marshal.ReadInt16(data, offset+10);
        if (prefix == 65535) return Marshal.ReadByte(data, offset+12) == 127;
        return prefix == 0 && Marshal.ReadInt32(data, offset+12) == 0x01000000;
    }

    void OnEvent(ref Record record) {
        if (record.Provider == provider && record.Version == 0)
            Accumulate(record.Id, record.Data, record.Length);
    }
    // Microsoft-Windows-Kernel-Network v0: PID, size, destination, source.
    // Inspect only loopback prefixes and discard the addresses immediately.
    public void Accumulate(int id, IntPtr data, int length) {
        bool ipv6 = id == 26 || id == 27 || id == 58 || id == 59;
        if (!ipv6 && id != 10 && id != 11 && id != 42 && id != 43) return;
        if (data == IntPtr.Zero || length < (ipv6 ? 40 : 16)) return;
        int pid = Marshal.ReadInt32(data), size = Marshal.ReadInt32(data, 4);
        if (pid <= 0 || size <= 0) return;
        bool local = Loopback(data, 8, ipv6) || Loopback(data, ipv6 ? 24 : 12, ipv6);
        int index = (local ? 2 : 0) + ((id & 1) == 0 ? 1 : 0);
        lock (gate) {
            long[] bytes;
            if (!totals.TryGetValue(pid, out bytes)) totals[pid] = bytes = new long[4];
            bytes[index] += size;
        }
    }
    public void WriteFrame(BinaryWriter writer, double seconds) {
        Dictionary<int,long[]> frame;
        lock (gate) { frame = totals; totals = new Dictionary<int,long[]>(); }
        writer.Write(seconds);
        writer.Write(frame.Count);
        foreach (var item in frame) {
            writer.Write(item.Key);
            foreach (long bytes in item.Value) writer.Write(bytes);
        }
        writer.Flush();
    }
    public void Dispose() {
        if (session != 0) { ControlTrace(session, null, new Properties(), 1); session = 0; }
        if (consumer != UInt64.MaxValue) { CloseTrace(consumer); consumer = UInt64.MaxValue; }
        if (worker != null && worker.IsAlive) worker.Join(2000);
        GC.KeepAlive(log);
    }

    public static void Run(string token) {
        using (var pipe = new NamedPipeClientStream(".", "TokcatTraffic-" + Guid.ParseExact(token, "N").ToString("N"),
                PipeDirection.Out, PipeOptions.None, TokenImpersonationLevel.Anonymous)) {
            pipe.Connect(5000);
            using (var trace = new TokcatNetworkTrace())
            using (var writer = new BinaryWriter(pipe)) {
                try {
                    try { trace.Start(); }
                    catch (Win32Exception e) { writer.Write(e.NativeErrorCode); return; }
                    writer.Write(0);
                    writer.Flush();
                    var clock = Stopwatch.StartNew();
                    while (!trace.ended) {
                        Thread.Sleep(1000);
                        double elapsed = clock.Elapsed.TotalSeconds;
                        clock.Restart();
                        trace.WriteFrame(writer, elapsed);
                    }
                } catch (IOException) { /* The dashboard closed its end of the pipe. */ }
            }
        }
    }
}
