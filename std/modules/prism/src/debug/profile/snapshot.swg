#global internal

using Core, Core.Errors

// Only one view owns a performance capture at a time.
private var g_SnapshotMutex:  Swag.Mutex
private var g_SnapshotActive: bool

// The progress of a Prism performance capture, as returned by [[Prism.View.profileStatus]].
public enum SnapshotPhase: string
{
    Idle      = "idle"          // This view has never started a capture.
    Starting  = "starting"      // The capture is starting.
    Recording = "recording"     // The view is collecting data.
    Stopping  = "stopping"      // A stop was requested and collection has ended.
    Writing   = "writing"       // The capture files are being saved.
    Complete  = "complete"      // The report is ready to open.
    Failed    = "failed"        // The capture or report could not finish.
}

public impl SnapshotPhase
{
    // Reports whether a stop request still affects this capture.
    mtd const canStop()->bool => me == .Starting or me == .Recording
}

// An owned reading of the current or most recent performance capture of a view.
public struct SnapshotStatus
{
    public
    {
        phase:     SnapshotPhase = .Idle     // Current progress.
        frames:    u32        // View requests completed while recording.
        report:    String     // Absolute path to summary.json when complete, empty otherwise.
        timeline:  String     // Absolute path to the Perfetto trace when complete, empty otherwise.
        directory: String     // Absolute output directory, empty before the first capture.
        error:     String     // Diagnostic when failed, empty otherwise.
    }
}

public impl View
{
    // Returns the current or most recent performance capture of this view.
    mtd profileStatus()->SnapshotStatus => .snapshot.read()

    // Records an opening milestone using the host monotonic clock in [[Core.Time.monotonicTicks]].
    // Record `Requested` once before starting a new model opening. Later milestones retain their first time.
    mtd recordOpening(stage: OpeningStage, ticks: u64)->void => .snapshot.recordOpening(stage, Gpu.monotonicTicksToNanoseconds(ticks))
}

// Milestones on the timeline of a model opening.
public enum OpeningStage
{
    Requested            // The host starts opening a model.
    Imported             // Scene import has returned.
    Presented            // The host presents its first model frame.
    StreamingSettled     // The renderer's opening streaming work no longer needs service.
}

private const OpeningStages    = [OpeningStage.Requested, .Imported, .Presented, .StreamingSettled]
private const OpeningMarkCount = OpeningStages.count

private struct SnapshotFrame
{
    request:   u64
    requested: u64    // Host request time in nanoseconds within this recording, or zero.
    complete:  u64
    images:    Streaming.LoaderStats
    meshes:    Streaming.LoaderStats
}

private struct SnapshotOutputEvent
{
    request: u64
    time:    u64
}

private struct SnapshotReplacement
{
    request:     u64
    replacement: u64
    time:        u64
    requested:   u64     // Time of the replaced request within the capture, or zero.
}

// Page counters of a frame, which its own readback delivers later.
private struct SnapshotShadow
{
    frameIndex: u64
    stats:      VirtualShadowStats
}

enum ProfileRetirementReason
{
    StartupFailure
    DeviceLoss
}

private const RetirementReasons = [ProfileRetirementReason.StartupFailure, .DeviceLoss]

struct ProfileRequestRetirement
{
    request, ticks: u64
}

// Requests retired by a terminal failure have consecutive serials within a recording.
private struct SnapshotRetiredRequests
{
    first, last: u64
    time:        u64     // Time of the first observed retirement.
}

private impl SnapshotRetiredRequests
{
    mtd const count()->u64 => .first ? .last - .first + 1 : 0
}

enum ProfileStartupStage
{
    DeviceReady
    RendererReady
}

private const StartupNames = ["Graphics device ready", "Renderer ready"]

#[Swag.NoCopy]
struct ProfileSnapshot
{
    const HudKey             = ViewCommands.ToggleProfile.name
    const MinCaptureBytes    = 64_u64 * 1024 * 1024
    const HudIntervalNs      = 250_000_000_u64
    const MinWaitNs          = 500_000_u64

    // The host owns the thread handle. The lock protects the data shared with the view worker.
    thread:           Threading.Thread
    mutex:            Swag.Mutex
    streamMutex:      Swag.Mutex     // The streaming workers never hold the frame capture lock.
    wake:             Sync.Event
    collecting:       Swag.AtomicValue!{u64}     // Active recording's start time, or zero when idle.
    hud:              maybe *DebugDraw.Hud
    status:           SnapshotStatus
    durationMs:       u32
    startNs:          u64
    stopNs:           u64
    frameRows:        CaptureRing!{SnapshotFrame}
    presentations:    CaptureRing!{SnapshotOutputEvent}
    publications:     CaptureRing!{SnapshotOutputEvent}
    takes:            CaptureRing!{SnapshotOutputEvent}
    replacements:     CaptureRing!{SnapshotReplacement}
    timings:          CaptureRing!{FrameStats}
    shadowFrames:     CaptureRing!{SnapshotShadow}
    streaming:        CaptureRing!{StreamingSpan}
    activeWaits:      HashTable!{u64, ProfileWait}
    waits:            CaptureRing!{StreamingSpan}
    waitSession:      u64
    opening:          [OpeningMarkCount] u64
    startup:          [StartupNames.count] u64
    startupWork:      Array!{StreamingSpan}
    nextHudNs:        u64
    pipelineSpans:    CaptureRing!{StreamingSpan}
    deviceWork:       Swag.AtomicValue!{u32}     // Spans of the device that began and have not ended.
    retiredRequests:  [RetirementReasons.count] SnapshotRetiredRequests
}

impl ProfileSnapshot
{
    mtd read()->SnapshotStatus
    {
        Sync.scopedLock(ref .mutex)
        return .status
    }

    mtd isActive()->bool
    {
        Sync.scopedLock(ref .mutex)
        let phase = .status.phase
        return phase.canStop() or phase == .Stopping or phase == .Writing
    }

    mtd start(hud: *DebugDraw.Hud, durationMs: u32)->SnapshotStatus fail
    {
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
            .hud          = hud
            .durationMs   = durationMs
            .startNs      = 0
            .stopNs       = 0
            .shareMemory(Hardware.freeMemoryShare(MinCaptureBytes, 16))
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

    // Divides `bytes` between the rings. Spans of streaming work are by far the most numerous of a cold load.
    mtd shareMemory(bytes: u64)
    {
        Sync.scopedLock(ref .streamMutex)
        .streaming.budget     = bytes / 2
        .timings.budget       = bytes / 4
        .pipelineSpans.budget = bytes / 32
        .waits.budget         = bytes / 32
        .frameRows.budget     = bytes / 32
        .shadowFrames.budget  = bytes / 32
        .presentations.budget = bytes / 32
        .publications.budget  = bytes / 32
        .takes.budget         = bytes / 32
        .replacements.budget  = bytes / 32
    }

    // Returns the time at which a capture started at `start` ends on its own. Without a duration, only a stop ends it.
    mtd const deadline(start: u64)->u64 => .durationMs ? start + cast(u64, .durationMs) * 1_000_000 : Swag.U64.Max

    mtd stop()->SnapshotStatus
    {
        Sync.scopedLock(ref .mutex)
        if .status.phase.canStop()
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
        where ends .thread
    {
        if .thread.isValid()
        {
            .thread.wait()
            .wake.release()
        }
    }

    mtd const isRecording()->bool => .collecting.load() != 0

    // Starts a span that belongs to a streaming worker, independent of any frame's lifetime.
    mtd beginWork(name: string, pipeline = false)->ProfileWork
        where result from me or name
    {
        let session = .collecting.load()
        return session ? {me, session, snapshotNow(), name, pipeline} : ProfileWork{}
    }

    mtd beginWait(name: string)->u64
    {
        let thread = Env.Process.currentThreadId()
        Sync.scopedLock(ref .streamMutex)
        discard .activeWaits.add(thread, {name, snapshotNow()})
        return thread
    }

    mtd endWait(thread: u64)
        where ends .waits
    {
        let end = snapshotNow()
        Sync.scopedLock(ref .streamMutex)
        if .waitSession
        {
            .appendWait(thread, .activeWaits[thread], end)
        }

        .activeWaits.remove(thread)
    }

    mtd appendWait(thread: u64, wait: ProfileWait, end: u64)
        where ends .waits
    {
        let start = Math.max(wait.start, .waitSession)
        if end >= start + MinWaitNs
        {
            .waits.add({wait.name, thread, start, end}, #sizeof(StreamingSpan), end)
        }
    }

    // Checks whether the host has presented an opening still waiting for streaming to settle.
    mtd openingNeedsSettlement()->bool
    {
        return Swag.atomicLoad(ref .opening[cast(u64, OpeningStage.Presented)]) != 0 and
               Swag.atomicLoad(ref .opening[cast(u64, OpeningStage.StreamingSettled)]) == 0
    }

    mtd recordOpening(stage: OpeningStage, time: u64)
    {
        Sync.scopedLock(ref .mutex)
        if stage == .Requested
        {
            for ref mark in .opening
            {
                Swag.atomicStore(mark, 0)
            }
        }

        if stage == .StreamingSettled and not .opening[cast(u64, OpeningStage.Presented)]
        {
            return
        }

        let index = cast(u64, stage)
        if not .opening[index]
        {
            Swag.atomicStore(ref .opening[index], time)
        }
    }

    mtd recordStartup(stage: ProfileStartupStage)
    {
        let time = snapshotNow()
        Sync.scopedLock(ref .mutex)
        .startup[cast(u64, stage)] = time
    }

    mtd recordStartupWork(name: string, start: u64)->u64
        where ends .startupWork
    {
        let end    = snapshotNow()
        let thread = Env.Process.currentThreadId()
        Sync.scopedLock(ref .mutex)
        .startupWork.add({name: name, thread: thread, start: start, end: end})
        return end
    }

    // Keeps page counters from the GPU readback keyed by the frame that produced them.
    mtd recordShadowFrame(frameIndex, frameStart: u64, stats: VirtualShadowStats)
    {
        if not .isRecording()
        {
            return
        }

        Sync.scopedLock(ref .mutex)
        if .isRecording() and
           frameStart >= .startNs and
           frameStart < .deadline(.startNs)
        {
            .shadowFrames.add({frameIndex, stats}, #sizeof(SnapshotShadow), frameStart)
        }
    }

    // Receives the monotonic time recorded when the image or borrowed offer is published.
    mtd recordPublication(request, ticks: u64) => .recordOutputEvent(request, ticks, ref .publications)

    // Receives the host time at which a presenter took a CPU image or a borrowed frame.
    mtd recordTake(request, ticks: u64) => .recordOutputEvent(request, ticks, ref .takes)

    // Receives the same monotonic time recorded with the presenter's current frame.
    mtd recordPresentation(request, ticks: u64) => .recordOutputEvent(request, ticks, ref .presentations)

    private mtd recordOutputEvent(request, ticks: u64, events: *CaptureRing!{SnapshotOutputEvent})
    {
        let session = .collecting.load()
        if not session
        {
            return
        }

        let time = Gpu.monotonicTicksToNanoseconds(ticks)
        Sync.scopedLock(ref .mutex)
        if not .inSession(session, time)
        {
            return
        }

        events.add({request, time}, #sizeof(SnapshotOutputEvent), time)
    }

    // Reports whether `time` falls in the window of `session`, which is still collecting.
    private mtd const inSession(session, time: u64)->bool
    {
        return .collecting.load() == session and
               time >= session and
               time < .deadline(session)
    }

    // Records when a new host request replaces one that has not started rendering.
    mtd recordReplacement(request, replacement, ticks, requestedAt: u64)
    {
        let session = .collecting.load()
        if not session
        {
            return
        }

        let time = Gpu.monotonicTicksToNanoseconds(ticks)
        Sync.scopedLock(ref .mutex)
        if not .inSession(session, time)
        {
            return
        }

        let original  = Gpu.monotonicTicksToNanoseconds(requestedAt)
        let requested = original >= session and original <= time ? original : 0
        .replacements.add({request, replacement, time, requested}, #sizeof(SnapshotReplacement), time)
    }

    // Retains the serial range without growing storage when a failed view keeps receiving requests.
    mtd recordRequestRetirement(reason: ProfileRetirementReason, retired: ProfileRequestRetirement)
    {
        let session = .collecting.load()
        if not session or not retired.request
        {
            return
        }

        let time = Gpu.monotonicTicksToNanoseconds(retired.ticks)
        Sync.scopedLock(ref .mutex)
        if not .inSession(session, time)
        {
            return
        }

        let range = ref .retiredRequests[cast(u32, reason)]

        // Host threads can reach the capture out of serial order after releasing the view lock.
        if not range.first or retired.request < range.first
        {
            range.first = retired.request
            range.time  = time
        }

        range.last = Math.max(range.last, retired.request)
    }

    // Records each newly published measurement, including a batch of completed GPU queries.
    mtd observeFrames(profiler: *FrameProfiler)
        where profiler keeps me
    {
        profiler.setFrameObserver(func|snapshot = me|(stats: *const FrameStats)
        {
            snapshot.addTiming(stats)
        })
    }

    private mtd addTiming(stats: *const FrameStats)
        where ends .timings
    {
        if not .isRecording()
        {
            return
        }

        let now = snapshotNow()
        Sync.scopedLock(ref .mutex)
        if not .isRecording() or stats.submitNs < .startNs or stats.submitNs > now or
           now >= .deadline(.startNs)
        {
            return
        }

        let bytes = #sizeof(FrameStats) + stats.jobs.count * #sizeof(JobTiming) + stats.passes.count * #sizeof(PassTiming)
        // The view waits for the capture before dropping the profiler that owns the names.
        var copy: FrameStats
        copy.copyFrom(stats)
        .timings.add(#move copy, bytes, stats.submitNs)
    }

    // Called after the renderer completes a view request, before the device publishes it.
    mtd addFrame(request, requestedAt: u64, images, meshes: Streaming.LoaderStats)
        where ends .frameRows
    {
        if not .isRecording()
        {
            return
        }

        let now = snapshotNow()
        Sync.scopedLock(ref .mutex)
        if not .isRecording() or now < .startNs or now >= .deadline(.startNs)
        {
            return
        }

        .status.frames += 1
        let requested = Gpu.monotonicTicksToNanoseconds(requestedAt)
        let capturedRequest = requested >= .startNs and requested <= now ? requested : 0
        .frameRows.add({request, capturedRequest, now, images, meshes}, #sizeof(SnapshotFrame), now)

        if now >= .nextHudNs
        {
            .nextHudNs = now + HudIntervalNs
            .show(Format.toString("Profiling, % frames", .status.frames))
        }
    }

    private mtd show(text: string)
    {
        let runs: [1] DebugDraw.HudRun = [{String.from(text)}]
        let capturing = .status.phase.canStop()
        .hud?.set(.BottomRight, HudKey, {category: "Profile", runs: runs, icon: .Timing, dismissible: capturing, ground: capturing ? .Capture : .None}, DebugDraw.Hud.Forever)
    }

    private mtd finish(error: string)
    {
        .collecting.store(0)
        scope
        {
            Sync.scopedLock(ref .streamMutex)
            .streaming     = {}
            .pipelineSpans = {}
            .waits         = {}
            .waitSession   = 0
        }

        Sync.scopedLock(ref .mutex)
        .timings              = {}
        .frameRows            = {}
        .shadowFrames         = {}
        .presentations        = {}
        .publications         = {}
        .takes                = {}
        .replacements         = {}
        .retiredRequests      = [{}, {}]
        .hud?.remove(.BottomRight, HudKey)
        if error.count
        {
            .status.phase = .Failed
            .status.error = error
            return
        }

        .status.phase    = .Complete
        .status.report   = Path.combine(.status.directory, "summary.json")
        .status.timeline = Path.combine(.status.directory, "timeline.json")
    }
}

impl Gpu.IDeviceProfile for ProfileSnapshot
{
    mtd impl startup(name: string, start: u64)->u64 => .recordStartupWork(name, start)

    mtd impl begin(name: string, pipeline: bool)->Gpu.DeviceProfileWork
    {
        let session = .collecting.load()
        if not session
        {
            return {}
        }

        discard .deviceWork.add(1)
        return {profile: me, session, start: snapshotNow(), name, pipeline}
    }

    mtd impl finish(work: Gpu.DeviceProfileWork, asset: string, proxyBatch: Gpu.ProxyBuildSample)
    {
        let span = ProfileWork{capture: me, session: work.session, start: work.start, name: work.name, pipeline: work.pipeline}
        span.finish(asset, proxyBatch: proxyBatch)
        discard .deviceWork.sub(1)
    }
}

internal impl ProfileSnapshot
{
    // Waits for the device work that will still report here, once the device begins no more.
    mtd waitDeviceWork()
    {
        let snapshot = me
        Swag.helpUntil(func|snapshot|()->bool => snapshot.deviceWork.load() == 0)
    }
}

// Lends the snapshot to device workers without exposing the rest of the renderer's profile.
internal func deviceProfile(profile: maybe *ProfileSnapshot)->maybe Gpu.IDeviceProfile
    where result keeps profile
{
    if let snapshot = profile
    {
        let observer: Gpu.IDeviceProfile = snapshot
        return observer
    }

    return null
}

private func releaseSnapshot()
{
    Sync.scopedLock(ref g_SnapshotMutex)
    g_SnapshotActive = false
}

func snapshotNow()->u64 => Gpu.monotonicTicksToNanoseconds(Time.monotonicTicks())

private func snapshotWorker(thread: *const Threading.Thread)
{
    discard Swag.setCurrentThreadName("Prism Profile")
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
    var deadline: u64
    scope
    {
        Sync.scopedLock(ref snapshot.mutex)
        snapshot.startNs = snapshotNow()
        deadline         = snapshot.deadline(snapshot.startNs)
        if not snapshot.stopNs
        {
            snapshot.status.phase = .Recording
            snapshot.nextHudNs    = snapshot.startNs + ProfileSnapshot.HudIntervalNs
            scope
            {
                Sync.scopedLock(ref snapshot.streamMutex)
                snapshot.waitSession = snapshot.startNs
            }

            snapshot.collecting.store(snapshot.startNs)
            snapshot.show("Profiling, 0 frames")
        }
    }

    let now = snapshotNow()
    if deadline == Swag.U64.Max
    {
        snapshot.wake.wait()
    }
    else if now < deadline
    {
        let milliseconds = (deadline - now + 999_999) / 1_000_000
        discard try snapshot.wake.waitFor(Time.Duration.fromMilliseconds(milliseconds))
    }

    snapshot.collecting.store(0)
    var timings:          CaptureRing!{FrameStats}
    var shadowStats:      HashTable!{u64, VirtualShadowStats}
    var frames:           CaptureRing!{SnapshotFrame}
    var presentations:    CaptureRing!{SnapshotOutputEvent}
    var publications:     CaptureRing!{SnapshotOutputEvent}
    var takes:            CaptureRing!{SnapshotOutputEvent}
    var replacements:     CaptureRing!{SnapshotReplacement}
    var streaming:        CaptureRing!{StreamingSpan}
    var waits:            CaptureRing!{StreamingSpan}
    var opening:          [OpeningMarkCount] u64
    var startup:          [StartupNames.count] u64
    var startupWork:      Array!{StreamingSpan}
    var pipelines:        CaptureRing!{StreamingSpan}
    var completeFrom:     u64
    var origin:           u64
    var metadata:         String
    var end:              u64
    var retiredRequests: [RetirementReasons.count] SnapshotRetiredRequests
    scope
    {
        Sync.scopedLock(ref snapshot.streamMutex)
        streaming = #move snapshot.streaming
        pipelines = #move snapshot.pipelineSpans
    }

    scope
    {
        Sync.scopedLock(ref snapshot.mutex)
        end = snapshot.stopNs ? Math.min(snapshot.stopNs, deadline) : deadline
        snapshot.status.phase = .Writing
        snapshot.show("Writing profile")
        origin = snapshot.timings.count ? Math.min(snapshot.startNs, snapshot.timings[0].startNs) : snapshot.startNs
        let settled = snapshot.opening[cast(u64, OpeningStage.StreamingSettled)]
        if not settled or settled >= snapshot.startNs
        {
            opening = snapshot.opening
            startup = snapshot.startup
            let requested = opening[cast(u64, OpeningStage.Requested)]
            for ref span in snapshot.startupWork where requested and span.start >= requested and span.end <= end
            {
                startupWork.add(deref span)
            }
        }

        for time in opening where time and time <= end
        {
            origin = Math.min(origin, time)
        }

        retiredRequests = snapshot.retiredRequests

        // Before this time, newer measures took the place of at least one older one.
        for time in [streaming.completeFrom, pipelines.completeFrom, snapshot.waits.completeFrom,
                     snapshot.timings.completeFrom, snapshot.frameRows.completeFrom, snapshot.shadowFrames.completeFrom,
                     snapshot.presentations.completeFrom, snapshot.publications.completeFrom,
                     snapshot.takes.completeFrom, snapshot.replacements.completeFrom]
        {
            completeFrom = Math.max(completeFrom, time)
        }

        completeFrom = Math.max(completeFrom, snapshot.startNs)
        metadata = Format.toString("{\"pid\":%,\"logical_cpus\":%,\"clock_frequency_hz\":%,\"start_ns\":%,\"end_ns\":%,\"complete_from_ns\":%,\"frames\":%,\"frame_origin_ns\":%,\"timed_frames\":%,\"overwritten_frame_stats\":%,\"streaming_frames\":%,\"streaming_spans\":%,\"overwritten_streaming_spans\":%,\"presentation_events\":%,\"overwritten_presentation_events\":%,\"publication_events\":%,\"overwritten_publication_events\":%,\"take_events\":%,\"overwritten_take_events\":%,\"replaced_request_events\":%,\"overwritten_replaced_request_events\":%,\"startup_failed_requests\":%,\"device_lost_requests\":%}",
                                   Env.Process.currentProcessId(),
                                   Hardware.processorCount(),
                                   Time.monotonicFrequency(),
                                   snapshot.startNs,
                                   Math.max(snapshot.startNs, end),
                                   completeFrom,
                                   snapshot.status.frames,
                                   origin,
                                   snapshot.timings.count,
                                   snapshot.timings.overwritten,
                                   snapshot.frameRows.count,
                                   streaming.count + pipelines.count,
                                   streaming.overwritten + pipelines.overwritten,
                                   snapshot.presentations.count,
                                   snapshot.presentations.overwritten,
                                   snapshot.publications.count,
                                   snapshot.publications.overwritten,
                                   snapshot.takes.count,
                                   snapshot.takes.overwritten,
                                   snapshot.replacements.count,
                                   snapshot.replacements.overwritten,
                                   retiredRequests[cast(u32, ProfileRetirementReason.StartupFailure)].count(),
                                   retiredRequests[cast(u32, ProfileRetirementReason.DeviceLoss)].count())
        timings       = #move snapshot.timings
        frames        = #move snapshot.frameRows
        for shadow in snapshot.shadowFrames
        {
            shadowStats[shadow.frameIndex] = shadow.stats
        }

        presentations = #move snapshot.presentations
        publications  = #move snapshot.publications
        takes         = #move snapshot.takes
        replacements  = #move snapshot.replacements
    }

    scope
    {
        Sync.scopedLock(ref snapshot.streamMutex)
        if snapshot.waitSession
        {
            for thread, wait in snapshot.activeWaits
            {
                snapshot.appendWait(thread, wait, end)
            }
        }

        waits = #move snapshot.waits
        snapshot.waitSession = 0
    }

    var trace = FrameTrace{origin: origin}
    var names: HashTable!{u64, String}
    for stage, index in OpeningStages where opening[index] and opening[index] <= end
    {
        trace.addOpeningMark(stage, opening[index])
    }

    if completeFrom > snapshot.startNs
    {
        trace.addIncompletePart(snapshot.startNs, completeFrom, timings.overwritten, streaming.overwritten + pipelines.overwritten)
    }

    let requested = opening[cast(u64, OpeningStage.Requested)]
    for time, index in startup where requested and time >= requested and time <= end
    {
        trace.addNamedOpeningMark(StartupNames[index], time)
    }

    for ref span in startupWork
    {
        trace.addStartupSpan(span)
        if not names.contains(span.thread)
        {
            discard names.add(span.thread, Env.Process.threadName(span.thread))
        }
    }

    for ref timing in timings
    {
        if let shadow = shadowStats.tryFind(timing.frameIndex)
        {
            trace.addTimelineFrame(timing, ref shadow.value)
        }
        else
        {
            trace.addTimelineFrame(timing)
        }

        for job in timing.jobs where job.thread and not names.contains(job.thread)
        {
            discard names.add(job.thread, Env.Process.threadName(job.thread))
        }
    }

    for publication in publications
    {
        trace.addPublication(publication.request, publication.time)
    }

    for take in takes
    {
        trace.addTake(take.request, take.time)
    }

    for presentation in presentations
    {
        trace.addPresentation(presentation.request, presentation.time)
    }

    for replacement in replacements
    {
        trace.addReplacement(replacement.request, replacement.replacement, replacement.time, replacement.requested)
    }

    for range, index in retiredRequests where range.first
    {
        trace.addRetiredRequests(RetirementReasons[index], range.first, range.last, range.time)
    }

    for spans in [ref streaming, ref pipelines]
    {
        for ref span in deref spans
        {
            trace.addStreamingSpan(span)
            if not names.contains(span.thread)
            {
                discard names.add(span.thread, Env.Process.threadName(span.thread))
            }
        }
    }

    for ref span in waits where Math.min(span.end, end) >= span.start + ProfileSnapshot.MinWaitNs
    {
        span.end = Math.min(span.end, end)
        trace.addWaitSpan(span)
        if not names.contains(span.thread)
        {
            discard names.add(span.thread, Env.Process.threadName(span.thread))
        }
    }

    var rows: String
    for ref frame in frames
    {
        if frame.requested
        {
            trace.addRequest(frame.request, frame.requested)
        }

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
    try writeSnapshot(directory, "timeline.json", trace.toTimelineJson(ref names))
    let report = Format.toString("{\"schema\":1,\"backend\":\"prism-frames\",\"capture\":%,\"files\":{\"timeline\":\"timeline.json\",\"streaming\":\"streaming.ndjson\"}}\n", metadata)
    try writeSnapshot(directory, "summary.json", report)
}

private func writeSnapshot(directory, name, text: string) fail
{
    discard try File.writeAllBytes(Path.combine(directory, name), cast([..] const u8, text))
}
