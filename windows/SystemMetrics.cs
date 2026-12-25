using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;

// Per-interface baselines prevent a newly attached or reset adapter from
// appearing as a burst of lifetime traffic.
public sealed class TokcatNetworkRateSampler {
    Dictionary<string, long[]> previous;
    double previousTime;
    Rate last;
    public sealed class Rate { public double Down, Up, Duration, Received, Sent; }
    public Rate Observe(Dictionary<string, long[]> counters, double time) {
        if (counters == null || double.IsNaN(time) || double.IsInfinity(time)) { previous = null; last = null; return null; }
        if (previous == null) { previous = counters; previousTime = time; return null; }
        double elapsed = time - previousTime;
        if (elapsed <= 0) return null;
        var rate = new Rate { Duration = elapsed };
        bool reset = previous.Count != counters.Count;
        foreach (var entry in counters) {
            long[] old, current = entry.Value;
            if (current == null || current.Length != 2 || !previous.TryGetValue(entry.Key, out old) || old == null || old.Length != 2 || current[0] < old[0] || current[1] < old[1]) {
                reset = true;
                continue;
            }
            rate.Received += current[0] - old[0];
            rate.Sent += current[1] - old[1];
        }
        previous = counters; previousTime = time;
        rate.Down = rate.Received / elapsed;
        rate.Up = rate.Sent / elapsed;
        // Smooth only the readouts. Adapter changes invalidate the old average.
        if (last != null && !reset && elapsed < 5) {
            double alpha = 1 - Math.Exp(-elapsed / 1.5);
            rate.Down = last.Down + alpha * (rate.Down - last.Down);
            rate.Up = last.Up + alpha * (rate.Up - last.Up);
        }
        last = rate;
        return rate;
    }
}

// Owned by the UI timer. Repainting and task refreshes never append samples.
public sealed class TokcatNetworkHistory {
    public sealed class Interval {
        public DateTime End;
        public TokcatNetworkRateSampler.Rate Rate;
    }
    public sealed class Summary {
        public DateTime End;
        public int Span;
        public double Duration, Received, Sent, PeakDown, PeakUp;
        public readonly List<Interval> Samples = new List<Interval>();
    }
    readonly Queue<Interval> samples = new Queue<Interval>();
    public DateTime End { get; private set; }
    public TokcatNetworkRateSampler.Rate Latest { get; private set; }

    public void Record(DateTime time, TokcatNetworkRateSampler.Rate rate) {
        if (time < End) samples.Clear();
        End = time;
        while (samples.Count > 0 && (time - samples.Peek().End).TotalSeconds >= 3600) samples.Dequeue();
        Latest = null;
        if (rate == null || !(rate.Duration > 0 && rate.Duration < 5)) return;
        Latest = rate;
        samples.Enqueue(new Interval { End = time, Rate = rate });
    }
    public Summary Last(int seconds) {
        var result = new Summary { End = End == DateTime.MinValue ? DateTime.UtcNow : End, Span = seconds };
        foreach (var sample in samples) {
            double visible = seconds - (result.End - sample.End).TotalSeconds;
            if (visible <= 0) continue;
            var rate = sample.Rate;
            double duration = Math.Min(visible, rate.Duration);
            result.Samples.Add(sample);
            result.Duration += duration;
            result.Received += rate.Received * (duration / rate.Duration);
            result.Sent += rate.Sent * (duration / rate.Duration);
            result.PeakDown = Math.Max(result.PeakDown, rate.Down);
            result.PeakUp = Math.Max(result.PeakUp, rate.Up);
        }
        return result;
    }
}

public static class TokcatSystemMetrics {
    public static readonly TokcatNetworkHistory History = new TokcatNetworkHistory();
    [StructLayout(LayoutKind.Sequential)]
    struct FileTime { public uint Low, High; public ulong Value { get { return ((ulong)High << 32) | Low; } } }
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Auto)]
    sealed class MemoryStatus {
        public uint Length, MemoryLoad;
        public ulong TotalPhys, AvailPhys, TotalPageFile, AvailPageFile, TotalVirtual, AvailVirtual, AvailExtendedVirtual;
        public MemoryStatus() { Length = (uint)Marshal.SizeOf(typeof(MemoryStatus)); }
    }
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetSystemTimes(out FileTime idle, out FileTime kernel, out FileTime user);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool GlobalMemoryStatusEx([In, Out] MemoryStatus buffer);
    static ulong previousIdle, previousKernel, previousUser;
    static bool havePrevious;
    static readonly TokcatNetworkRateSampler networkSampler = new TokcatNetworkRateSampler();
    public sealed class Snapshot { public double? CpuPercent; public double? MemoryPercent; public double? NetworkDown; public double? NetworkUp; }
    public static Snapshot Sample() {
        var snapshot = new Snapshot();
        var memory = new MemoryStatus();
        if (GlobalMemoryStatusEx(memory) && memory.TotalPhys > 0)
            snapshot.MemoryPercent = 100.0 * (memory.TotalPhys - memory.AvailPhys) / memory.TotalPhys;
        FileTime idle, kernel, user;
        if (GetSystemTimes(out idle, out kernel, out user)) {
            ulong i = idle.Value, k = kernel.Value, u = user.Value;
            if (havePrevious && i >= previousIdle && k >= previousKernel && u >= previousUser) {
                ulong deltaIdle = i - previousIdle, total = (k - previousKernel) + (u - previousUser);
                if (total > 0 && deltaIdle <= total) snapshot.CpuPercent = 100.0 * (total - deltaIdle) / total;
            }
            previousIdle = i; previousKernel = k; previousUser = u; havePrevious = true;
        }
        TokcatNetworkRateSampler.Rate rate = null;
        try {
            var counters = new Dictionary<string, long[]>();
            foreach (NetworkInterface adapter in NetworkInterface.GetAllNetworkInterfaces()) {
                if (adapter.OperationalStatus != OperationalStatus.Up || adapter.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                var stats = adapter.GetIPStatistics();
                counters[adapter.Id] = new long[] { stats.BytesReceived, stats.BytesSent };
            }
            rate = networkSampler.Observe(counters, (double)Stopwatch.GetTimestamp() / Stopwatch.Frequency);
        } catch (NetworkInformationException) { networkSampler.Observe(null, 0); }
          catch (NotSupportedException) { networkSampler.Observe(null, 0); }
          catch (UnauthorizedAccessException) { networkSampler.Observe(null, 0); }
        History.Record(DateTime.UtcNow, rate);
        if (History.Latest != null) { snapshot.NetworkDown = rate.Down; snapshot.NetworkUp = rate.Up; }
        return snapshot;
    }
}
