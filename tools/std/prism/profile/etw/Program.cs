using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Text.Json;
using Microsoft.Diagnostics.Symbols;
using Microsoft.Diagnostics.Tracing;
using Microsoft.Diagnostics.Tracing.Etlx;
using Microsoft.Diagnostics.Tracing.Parsers;
using Microsoft.Diagnostics.Tracing.Parsers.Kernel;
using Microsoft.Diagnostics.Tracing.Session;
using Kernel = Microsoft.Diagnostics.Tracing.Parsers.KernelTraceEventParser.Keywords;

internal static class Program
{
    private static int Main(string[] args)
    {
        if (args.Length != 2 || args[0] is not ("record" or "export"))
        {
            Console.Error.WriteLine("Usage: prism-etw record|export CAPTURE_DIRECTORY");
            return 2;
        }

        try
        {
            if (args[0] == "record")
                Record(args[1]);
            else
                Export(args[1]);
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error.Message);
            return 1;
        }
    }

    private static void Record(string directory)
    {
        var name = $"Swag.Prism.{Guid.NewGuid():N}";
        using var session = new TraceEventSession(name, Path.Combine(directory, "cpu.etl"),
            TraceEventSessionOptions.Create | TraceEventSessionOptions.NoRestartOnCreate)
        {
            MaximumFileMB = 128,
        };
        session.EnableKernelProvider(Kernel.Process | Kernel.Thread | Kernel.ImageLoad |
                                     Kernel.ContextSwitch | Kernel.Dispatcher | Kernel.Profile,
                                     Kernel.ContextSwitch | Kernel.Profile);
        int.TryParse(Environment.GetEnvironmentVariable("SWAG_PRISM_PROFILE_PID"), out var pid);
        var threadNames = new Dictionary<int, string>();
        ThreadDescriptions.Read(pid, threadNames);
        using (File.Create(Path.Combine(directory, "ready")))
        {
        }

        // The parent closes the pipe after saving its frame data, even when the app exits.
        var stop = Task.Run(() => Console.OpenStandardInput().ReadByte());
        stop.Wait(TimeSpan.FromSeconds(75));
        session.Stop();
        ThreadDescriptions.Read(pid, threadNames);
        if (threadNames.Count > 0)
            File.WriteAllText(Path.Combine(directory, "thread-names.json"), JsonSerializer.Serialize(threadNames));
    }

    private static void Export(string directory)
    {
        using var capture = JsonDocument.Parse(File.ReadAllText(Path.Combine(directory, "capture.json")));
        var metadata = capture.RootElement;
        var path = Path.Combine(directory, "cpu.etl");
        var index = Path.Combine(directory, "analysis.etlx");
        try
        {
            var timer = Stopwatch.StartNew();
            TraceLog.CreateFromEventTraceLogFile(path, index, new TraceLogOptions());
            Console.Error.WriteLine($"ETW index: {timer.ElapsedMilliseconds} ms");
            timer.Restart();
            using var log = new TraceLog(index);
            using var output = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false), 64 * 1024);
            Console.SetOut(output);
            var namesFile = Path.Combine(directory, "thread-names.json");
            var names = File.Exists(namesFile)
                ? JsonSerializer.Deserialize<Dictionary<int, string>>(File.ReadAllText(namesFile))
                : null;
            var report = new EtwReport(log, metadata.GetProperty("pid").GetInt32(),
                metadata.GetProperty("start_ns").GetInt64(), metadata.GetProperty("end_ns").GetInt64(),
                metadata.GetProperty("clock_frequency_hz").GetInt64());
            report.Write(names);
            output.Flush();
            Console.Error.WriteLine($"ETW report: {timer.ElapsedMilliseconds} ms");
        }
        finally
        {
            File.Delete(index);
        }
    }
}

internal sealed class EtwReport(TraceLog log, int pid, long start, long end, long frequency)
{
    private readonly Dictionary<int, long> cpuSwitch = new();
    private readonly Dictionary<int, OffCpu> offCpu = new();
    private readonly Dictionary<(int tid, int stack), int> samples = new();
    private readonly Dictionary<int, long> blockedStacks = new();

    private record struct OffCpu(long Ts, string State, string? Reason, int Stack,
        long BlockedNs = 0, int WakerTid = -1, int WakerPid = -1, bool Irq = false);

    // The absolute QPC value aligns scheduler events with Prism's monotonic clock.
#pragma warning disable CS0618
    private long Nanoseconds(TraceEvent item) =>
        (long)((Int128)item.TimeStampQPC * 1_000_000_000 / frequency);
#pragma warning restore CS0618

    private static void WriteRow<T>(string kind, T data) =>
        Console.WriteLine($"{kind}\t{JsonSerializer.Serialize(data)}");

    public void Write(IReadOnlyDictionary<int, string>? names)
    {
        foreach (var thread in log.Threads.Where(thread => thread.Process?.ProcessID == pid))
            WriteRow("thread", new
            {
                tid = thread.ThreadID,
                name = names?.GetValueOrDefault(thread.ThreadID) ?? thread.ThreadInfo,
            });

        long first = long.MaxValue, last = 0;
        foreach (var item in log.Events)
        {
            var ts = Nanoseconds(item);
            first = Math.Min(first, ts);
            last = Math.Max(last, ts);
            switch (item)
            {
                case CSwitchTraceData change:
                    Switch(change, ts);
                    break;
                case DispatcherReadyThreadTraceData ready when ready.AwakenedProcessID == pid:
                    Ready(ready, ts);
                    break;
                case SampledProfileTraceData sample when sample.ProcessID == pid && ts >= start && ts < end:
                    var key = (tid: sample.ThreadID, stack: (int)sample.CallStackIndex());
                    samples[key] = samples.GetValueOrDefault(key) + 1;
                    if (key.stack >= 0)
                    {
                        var leaf = log.CallStacks[(CallStackIndex)key.stack];
                        var module = Path.GetFileName(leaf?.CodeAddress.ModuleFilePath);
                        WriteRow("sample", new { key.tid, ts, key.stack, module });
                    }
                    break;
            }
        }

        if (log.EventsLost != 0)
            WriteRow("loss", new { name = "etw_events_lost", count = log.EventsLost, severity = "data_loss" });
        WriteRow("trace", new { start = first == long.MaxValue ? 0 : first, end = last, cpus = log.NumberOfProcessors });
        WriteStacks();
    }

    private void Switch(CSwitchTraceData change, long ts)
    {
        var cpu = change.ProcessorNumber;
        if (cpuSwitch.TryGetValue(cpu, out var previous) && ts > start && previous < end)
        {
            var role = change.OldThreadID == 0 ? "idle" : change.OldProcessID == pid ? "prism" : "other";
            WriteRow("sched", new { ts = previous, end = ts, cpu, tid = change.OldThreadID, role });
            if (role == "prism")
                State(change.OldThreadID, previous, ts, "Running", cpu: cpu);
        }
        cpuSwitch[cpu] = ts;

        if (change.NewProcessID == pid && offCpu.Remove(change.NewThreadID, out var pending))
        {
            State(change.NewThreadID, pending.Ts, ts, pending.State, pending.Reason, pending.Stack);
            if (pending.WakerTid != -1 && ts > start && pending.Ts < end)
            {
                WriteRow("wake", new
                {
                    tid = change.NewThreadID, ts = pending.Ts,
                    waker_tid = pending.WakerTid, waker_pid = pending.WakerPid,
                    irq = pending.Irq, ready_ns = Math.Min(end, ts) - Math.Max(start, pending.Ts),
                    blocked_ns = pending.BlockedNs,
                });
            }
        }

        if (change.OldProcessID != pid)
            return;

        var oldState = change.OldThreadState.ToString();
        if (oldState is "Terminated")
            return;
        var runnable = oldState is "Ready" or "DeferredReady" or "Standby";
        offCpu[change.OldThreadID] = runnable
            ? new OffCpu(ts, "R+", null, -1)
            : new OffCpu(ts, "S", change.OldThreadWaitReason.ToString(), (int)change.BlockingStack());
    }

    private void Ready(DispatcherReadyThreadTraceData ready, long ts)
    {
        var tid = ready.AwakenedThreadID;
        if (!offCpu.TryGetValue(tid, out var pending) || pending.State != "S")
            return;

        State(tid, pending.Ts, ts, pending.State, pending.Reason, pending.Stack);
        var blocked = Math.Max(0, Math.Min(end, ts) - Math.Max(start, pending.Ts));
        var irq = ready.Flags.HasFlag(DispatcherReadyThreadTraceData.ReadyThreadFlags.ReadiedFromDPC);
        offCpu[tid] = new OffCpu(ts, "R", pending.Reason, -1, blocked, ready.ThreadID, ready.ProcessID, irq);
    }

    private void State(int tid, long ts, long stop, string state, string? reason = null,
        int stack = -1, int? cpu = null)
    {
        ts = Math.Max(start, ts);
        stop = Math.Min(end, stop);
        if (stop <= ts)
            return;

        if (stack >= 0)
            blockedStacks[stack] = blockedStacks.GetValueOrDefault(stack) + stop - ts;
        WriteRow("state", new { tid, ts, end = stop, state, reason, cpu, blocking_stack = stack >= 0 ? (int?)stack : null });
    }

    private void WriteStacks()
    {
        var wanted = new HashSet<int>(blockedStacks.OrderByDescending(row => row.Value).Take(256).Select(row => row.Key));
        foreach (var group in samples.GroupBy(row => row.Key.tid))
        {
            var total = group.Sum(row => row.Value);
            var missing = samples.GetValueOrDefault((group.Key, -1));
            WriteRow("sample_count", new { tid = group.Key, samples = total, with_stack = total - missing });
            foreach (var sample in group.Where(row => row.Key.stack >= 0)
                         .OrderByDescending(row => row.Value).ThenBy(row => row.Key.stack).Take(12))
            {
                wanted.Add(sample.Key.stack);
                WriteRow("stack", new { tid = group.Key, stack = sample.Key.stack, samples = sample.Value });
            }
        }

        var timer = Stopwatch.StartNew();
        ResolveSymbols(wanted);
        Console.Error.WriteLine($"ETW symbols: {timer.ElapsedMilliseconds} ms");
        foreach (var id in wanted.Order())
        {
            var stack = log.CallStacks[(CallStackIndex)id];
            for (var depth = 0; stack is not null && depth < 24; depth++, stack = stack.Caller)
            {
                var address = stack.CodeAddress;
                var module = address.ModuleFile;
                var offset = module is null ? address.Address : address.Address - module.ImageBase;
                WriteRow("symbol", new
                {
                    stack = id, depth, name = address.FullMethodName, module = address.ModuleFilePath,
                    offset = offset.ToString("x", CultureInfo.InvariantCulture),
                });
            }
        }
    }

    private void ResolveSymbols(IEnumerable<int> stacks)
    {
        var search = Environment.GetEnvironmentVariable("SWAG_PRISM_SYMBOL_PATH");
        using var reader = new SymbolReader(Console.Error, search ?? ".") { Options = SymbolReaderOptions.CacheOnly };
        var modules = new HashSet<TraceModuleFile>();
        foreach (var id in stacks)
        {
            var stack = log.CallStacks[(CallStackIndex)id];
            for (var depth = 0; stack is not null && depth < 24; depth++, stack = stack.Caller)
                if (stack.CodeAddress.ModuleFile is { } module)
                    modules.Add(module);
        }

        foreach (var module in modules)
        {
            try
            {
                log.CodeAddresses.LookupSymbolsForModule(reader, module);
            }
            catch (Exception error)
            {
                Console.Error.WriteLine($"Symbols for {module.Name}: {error.Message}");
            }
        }
    }
}
