#global internal

using Core, Core.Errors, Assets

// Only one view owns the process-wide scheduler capture at a time.
private var g_SnapshotMutex:  Swag.Mutex
private var g_SnapshotActive: bool

enum SnapshotPhase: string
{
    Idle      = "idle"
    Starting  = "starting"
    Recording = "recording"
    Stopping  = "stopping"
    Writing   = "writing"
    Complete  = "complete"
    Failed    = "failed"
}

struct SnapshotStatus
{
    phase:     SnapshotPhase = .Idle
    frames:    u32
    report:    String
    directory: String
    error:     String
}

private struct SnapshotFrame
{
    request:  u64
    complete: u64
    images:   Streaming.LoaderStats
    meshes:   Streaming.LoaderStats
}

#[Swag.NoCopy]
struct ProfileSnapshot
{
    const MaxDurationMs      = 60_000_u32
    const HudKey             = "prism.profile"
    const MaxFrameBytes      = 8 * 1024 * 1024
    const MaxStreamingFrames = 12_000_u32

    // The host owns the thread handle. The lock protects the data shared with the view worker.
    thread:       Threading.Thread
    mutex:        Swag.Mutex
    wake:         Sync.Event
    collecting:   Swag.AtomicValue!{u32}
    hud:          maybe *DebugDraw.Hud
    status:       SnapshotStatus
    tool:         String
    durationMs:   u32
    startNs:      u64
    stopNs:       u64
    frameRows:    Array!{SnapshotFrame}
    timings:      Array!{FrameStats}
    timingBytes:  u64
    nextFrame:    u64
    skippedStats: u32
}

impl ProfileSnapshot
{
    mtd read()->SnapshotStatus
    {
        Sync.scopedLock(ref .mutex)
        return .status
    }

    mtd start(hud: *DebugDraw.Hud, durationMs: u32)->SnapshotStatus fail
    {
        if durationMs > MaxDurationMs
        {
            fail BadParameterError{"A profile can last at most 60000 milliseconds"}
        }

        let tool = Env.variable("SWAG_PRISM_PROFILE_TOOL")
        if tool.isEmpty()
        {
            fail BadParameterError{"Set SWAG_PRISM_PROFILE_TOOL to the absolute path of tools/std/prism/profile.py"}
        }

        let script = try Path.absolute(tool)
        if not File.exists(script)
        {
            fail BadParameterError{"The Prism profile tool could not be found"}
        }

        scope
        {
            Sync.scopedLock(ref g_SnapshotMutex)
            if g_SnapshotActive
            {
                fail BadParameterError{"A process profile is already active"}
            }

            g_SnapshotActive = true
        }

        defer #fail releaseSnapshot()
        .wait()
        let root = Env.getSpecialDirectory(.UserAppData)
        if root.isEmpty()
        {
            fail BadParameterError{"The profile output directory could not be resolved"}
        }

        let name   = Format.toString("%-%-%", Env.Process.currentProcessId(), Time.monotonicMicroseconds(), Guid128.random())
        let result = SnapshotStatus{phase: .Starting, directory: Path.combine(root, "Swag", "Prism", "Profiles", name)}
        try Directory.create(result.directory, recurse: true)
        scope
        {
            Sync.scopedLock(ref .mutex)
            .status       = result
            .tool         = script
            .hud          = hud
            .durationMs   = durationMs == 0 ? MaxDurationMs : durationMs
            .startNs      = 0
            .stopNs       = 0
            .timingBytes  = 0
            .nextFrame    = 0
            .skippedStats = 0
            .wake.init()
            .show("Starting profiler")
        }

        catch
        {
            try .thread.init(ref snapshotWorker, me)
            try .thread.start()
        } as error
        {
            .wake.release()
            .finish(Errors.message(error))
            fail error
        }

        return result
    }

    mtd stop()->SnapshotStatus
    {
        Sync.scopedLock(ref .mutex)
        if (.status.phase == .Starting or .status.phase == .Recording) and not .stopNs
        {
            .stopNs = snapshotNow()
            .collecting.store(0)
            .status.phase = .Stopping
            .show("Stopping profiler")
            .wake.signal()
        }

        return .status
    }

    mtd wait()
    {
        if .thread.isValid()
        {
            .thread.wait()
            .wake.release()
        }
    }

    mtd const isRecording()->bool => .collecting.load() != 0

    // Called after the renderer completes a view request, before the device publishes it.
    mtd addFrame(request: u64, stats: maybe *const FrameStats, images, meshes: Streaming.LoaderStats)
    {
        if not .isRecording()
        {
            return
        }

        let now = snapshotNow()
        Sync.scopedLock(ref .mutex)
        if not .isRecording() or now < .startNs or now >= .startNs + cast(u64, .durationMs) * 1_000_000
        {
            return
        }

        .status.frames += 1
        if .status.frames <= MaxStreamingFrames
        {
            .frameRows.add({request, now, images, meshes})
        }

        if let timing = stats where timing.frameIndex >= .nextFrame and timing.submitNs >= .startNs and timing.submitNs <= now
        {
            .nextFrame = timing.frameIndex + 1
            let bytes = #sizeof(FrameStats) + timing.jobs.count * #sizeof(JobTiming) + timing.passes.count * #sizeof(PassTiming)
            if .timingBytes + bytes <= MaxFrameBytes
            {
                .timingBytes += bytes

                // The view waits for the capture before dropping the profiler that owns the names.
                var copy: FrameStats
                copy.copyFrom(timing)
                .timings.add(#move copy)
            }
            else
            {
                .skippedStats += 1
            }
        }

        .show(Format.toString("Profiling, % frames", .status.frames))
    }

    private mtd show(text: string, lifetime = DebugDraw.Hud.Forever)
    {
        .hud?.set(.BottomRight, HudKey, text, lifetime)
    }

    private mtd finish(error: string)
    {
        .collecting.store(0)
        Sync.scopedLock(ref .mutex)
        .timings   = {}
        .frameRows = {}
        if error.count
        {
            .status.phase = .Failed
            .status.error = error
            .show("Profile failed", DebugDraw.Hud.Lifetime)
            return
        }

        .status.phase  = .Complete
        .status.report = Path.combine(.status.directory, "summary.json")
        .show(Format.toString("Profile saved, % frames", .status.frames), DebugDraw.Hud.Lifetime)
    }
}

private func releaseSnapshot()
{
    Sync.scopedLock(ref g_SnapshotMutex)
    g_SnapshotActive = false
}

private func snapshotNow()->u64 => monotonicTicksToNanoseconds(Time.monotonicTicks())

private func snapshotWorker(thread: *const Threading.Thread)
{
    let snapshot = cast(*ProfileSnapshot, unwrap thread.userParam)
    var message: String
    catch runSnapshot(snapshot) as error
    {
        message = Errors.message(error)
    }

    releaseSnapshot()
    snapshot.finish(message)
}

private func runSnapshot(snapshot: *ProfileSnapshot) fail
{
    let directory = snapshot.read().directory
    let python    = #os == Swag.TargetOs.Windows ? "python.exe" : "python3"
    let pid       = Format.toString("%", Env.Process.currentProcessId())
    let arguments: [?] string = [snapshot.tool, "record", directory, pid]
    var child     = try Env.startProcess(Env.StartInfo{fileName: python, arguments: arguments,
                                                       standardInput: .Pipe, standardOutput: .Discard,
                                                       standardError: .Pipe})
    defer
    {
        snapshot.collecting.store(0)
        child.closeStandardInput()
        if not (catch child.tryWaitForExit(Time.Duration.fromSeconds(15)) orelse false)
        {
            discard catch child.kill()
            discard catch child.waitForExit()
        }
    }

    let readyFile       = Path.combine(directory, "ready")
    let startupDeadline = Time.monotonicMilliseconds() + 40_000
    while not File.exists(readyFile)
    {
        if Time.monotonicMilliseconds() >= startupDeadline
        {
            fail Swag.SystemError{"The CPU trace recorder did not start within 40 seconds"}
        }

        if try child.tryWaitForExit(Time.Duration.fromMilliseconds(20))
        {
            fail Swag.SystemError{Errors.mkString(child.standardError())}
        }
    }

    var deadline: u64
    scope
    {
        Sync.scopedLock(ref snapshot.mutex)
        snapshot.startNs = snapshotNow()
        deadline         = snapshot.startNs + cast(u64, snapshot.durationMs) * 1_000_000
        if not snapshot.stopNs
        {
            snapshot.status.phase = .Recording
            snapshot.collecting.store(1)
            snapshot.show("Profiling, 0 frames")
        }
    }

    // Poll the child as well as the deadline so a full or failed trace stops the HUD promptly.
    for
    {
        let now = snapshotNow()
        if now >= deadline
        {
            break
        }

        let milliseconds = Math.min(100, (deadline - now + 999_999) / 1_000_000)
        if try snapshot.wake.waitFor(Time.Duration.fromMilliseconds(milliseconds))
        {
            break
        }

        if try child.tryWaitForExit(Time.Duration.fromMilliseconds(0))
        {
            fail Swag.SystemError{Errors.mkString(child.standardError())}
        }
    }

    snapshot.collecting.store(0)
    var timings:  Array!{FrameStats}
    var frames:   Array!{SnapshotFrame}
    var metadata: String
    scope
    {
        Sync.scopedLock(ref snapshot.mutex)
        let end = snapshot.stopNs ? Math.min(snapshot.stopNs, deadline) : deadline
        snapshot.status.phase = .Writing
        snapshot.show("Writing profile")
        let origin = snapshot.timings.count ? snapshot.timings[0].startNs : 0
        metadata = Format.toString("{\"pid\":%,\"logical_cpus\":%,\"clock_frequency_hz\":%,\"start_ns\":%,\"end_ns\":%,\"frames\":%,\"frame_origin_ns\":%,\"timed_frames\":%,\"skipped_frame_stats\":%,\"streaming_frames\":%}\n",
                                   pid,
                                   Hardware.processorCount(),
                                   Time.monotonicFrequency(),
                                   snapshot.startNs,
                                   Math.max(snapshot.startNs, end),
                                   snapshot.status.frames,
                                   origin,
                                   snapshot.timings.count,
                                   snapshot.skippedStats,
                                   snapshot.frameRows.count)
        timings = #move snapshot.timings
        frames  = #move snapshot.frameRows
    }

    var trace: FrameTrace
    for ref timing in timings
    {
        trace.add(timing)
    }

    var rows: String
    for ref frame in frames
    {
        let images = frame.images
        let meshes = frame.meshes
        rows += Format.toString("{\"request\":%,\"complete_ns\":%,\"images\":[%,%,%,%,%],\"meshes\":[%,%,%,%,%]}\n",
                                frame.request,
                                frame.complete,
                                images.queued,
                                images.reading,
                                images.waiting,
                                images.decoding,
                                images.bytesRead,
                                meshes.queued,
                                meshes.reading,
                                meshes.waiting,
                                meshes.decoding,
                                meshes.bytesRead)
    }

    try writeSnapshot(directory, "capture.json", metadata)
    try writeSnapshot(directory, "streaming.ndjson", rows)
    try writeSnapshot(directory, "frames.json", trace.toJson())
    child.closeStandardInput()
    if not try child.tryWaitForExit(Time.Duration.fromSeconds(100))
    {
        fail Swag.SystemError{"The profile reporter timed out"}
    }

    if child.exitCode() != 0
    {
        fail Swag.SystemError{Errors.mkString(child.standardError())}
    }

    if not File.exists(Path.combine(directory, "summary.json"))
    {
        fail Swag.SystemError{"The profile reporter did not write summary.json"}
    }
}

private func writeSnapshot(directory, name, text: string) fail
{
    discard try File.writeAllBytes(Path.combine(directory, name), cast([..] const u8, text))
}
