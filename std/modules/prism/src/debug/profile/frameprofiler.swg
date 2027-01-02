#global public

using Core

// Names a job measured by a [[Prism.FrameProfiler]]; the zero value names none.
struct ProfileJob
{
    index: u64     // One more than the serial of the job among every job the profiler measured.
}

impl ProfileJob
{
    // Reports whether the value names a recorded job.
    mtd const isValid()->bool => .index != 0
}

// Measures the CPU jobs and the GPU passes of each frame, and keeps their recent history.
//
// CPU jobs are scoped marks: [[Prism.FrameProfiler.beginJob]] and [[Prism.FrameProfiler.endJob]]
// may be called from any thread, take no lock and allocate nothing, so a job of a task graph
// marks itself. A [[Prism.Renderer]] marks its own jobs (culling, sorting, lights, recording,
// submission) and ends the frame when it submits; the code that drives the frame marks what it
// does before, such as extraction or animation, and those jobs belong to the frame the renderer
// ends next.
//
// GPU passes are timed with timestamp queries the render graph writes around each pass, in one
// query pool per frame in flight. Their results are read once the frame's submissions are
// complete, never by waiting for the GPU: the statistics of a frame are published a few frames
// after it, and [[Prism.FrameProfiler.frameStats]] returns the last frame published. A device
// without timestamps ([[Prism.DeviceFeatures.timestamps]]) reports CPU jobs only.
//
// Use the profiler from the thread that renders, except for the job marks. Times come from a
// monotonic clock in nanoseconds, replaced in tests by the clock given to
// [[Prism.FrameProfiler.create]]. The profiler owns query pools of the device that renders;
// release them with [[Prism.FrameProfiler.release]] before the device goes.
//
// ```swag
// let profiler = renderer.profiler()
// let extract  = profiler.beginJob("extract")
// world.refresh(scene, moved)
// profiler.endJob(extract)
// try renderer.render(world, camera, target, background)
// let stats = renderer.frameStats()
// Console.printf("forward pass %ms\n", stats.passMs("forward"))
// ```
#[Swag.NoCopy]
struct FrameProfiler
{
    enabled:     bool = true
    clock:       maybe func||()->u64        // Replaces the monotonic clock, for tests.
    records:     Array!{ProfileRecord}      // Jobs of the open frame and of the one before, a ring of fixed capacity.
    recordCount: Swag.AtomicValue!{u64}     // Jobs begun so far, dropped ones included.
    frameFirst:  u64                        // Serial of the first job of the open frame; read and written atomically.
    frameStart:  u64                        // Clock at the start of the open frame.
    frames:      u64                        // Frames ended.
    passNames:   Array!{string}             // Timed passes of the open frame, borrowed until it ends.
    passQueues:  Array!{QueueKind}          // Queue of each timed pass.
    slots:       [FrameRing.MaxFramesInFlight] ProfileSlot
    slot:        u32  = Swag.U32.Max     // Slot timing the open frame, `Swag.U32.Max` for none.
    building:    FrameStats     // Statistics of a frame without GPU timing.
    latest:      FrameStats     // Last frame published.
    published:   bool           // Whether a frame was published.
    observer:    maybe func||(*const FrameStats)
    names:       Array!{*String}           // Every job and pass name seen, stable for the profiler's life.
    series:      Array!{ProfileSeries}     // Recent values of each measure.
    timestamps:  Array!{u64}               // Timestamps read for one frame.

    pipelineStatistics: bool
    statistics:         Array!{PipelineStatistics}     // Per-part counters read from one queue of a frame.
}

private struct CpuJobInterval
{
    start, end: u64
}

// A job of the open frame, written by the thread that runs it.
internal struct ProfileRecord
{
    serial: u64     // One more than the serial of the job, stored last and read atomically.
    name:   string = ""
    parent: u64      // One more than the serial of the job it belongs to.
    waits:  bool     // Whether the job waits rather than works.
    thread: u64
    ready:  u64     // Monotonic nanoseconds, or zero when no readiness sample was taken.
    start:  u64
    end:    u64     // Zero while the job runs.
}

// The GPU timing of one frame in flight.
internal struct ProfileSlot
{
    pool:     QueryPoolHandle
    capacity: u32                        // Queries `pool` holds.
    queries:  u32                        // Queries the frame wrote.
    pending:  bool                       // Whether `stats` waits for the frame's GPU results.
    tickets:  Array!{SubmitTicket}       // Submissions of the frame.
    stats:    FrameStats                 // The frame, CPU part filled.
    counters: [2] ProfileCounterPool     // Pools for graphics and compute work.
    parts:    Array!{u32}                // Number of pipeline statistics queries of each timed pass.
}

internal struct ProfileCounterPool
{
    pool:     QueryPoolHandle
    capacity: u32
    queries:  u32     // Queries written for this frame.
}

// What a series of a [[FrameProfiler]] measures.
internal enum ProfileMeasure
{
    Pass
    FrameJob     // A job without a parent.
    ChildJob     // A job that belongs to another.
    Frame
    Cpu
    Gpu
    CriticalPath
}

// The recent values of one measure, kept in a ring.
internal struct ProfileSeries
{
    measure: ProfileMeasure
    name:    string = ""     // Interned name of the pass or job; empty for a total.
    values:  [FrameProfiler.HistoryFrames] f32     // Samples, in milliseconds.
    order:   [FrameProfiler.HistoryFrames] f32     // The same samples, in ascending order.
    count:   u32             // Samples held.
    next:    u32             // Place of the next sample.
    frame:   u64             // One more than the frame of the last sample.
    stats:   TimingStats     // Summary of the samples, after the last frame published.
}

impl FrameProfiler
{
    // Jobs one frame records; the jobs begun past it are counted in [[Prism.FrameStats.droppedJobs]].
    const MaxJobs = 512_u32

    // Records the ring keeps: the jobs of the open frame, and those of the frame before that may
    // still end.
    private const RecordCapacity = MaxJobs * 2

    // Frames the recent statistics summarize.
    const HistoryFrames = 120_u32

    // Returns a profiler measuring with `clock`, in nanoseconds, or with a monotonic clock.
    func create(clock: maybe func||()->u64 = null)->FrameProfiler
    {
        var result: #returntype
        result.clock = clock
        result.records.resize(RecordCapacity)
        result.frameStart = result.now()
        for measure in [ProfileMeasure.Frame, .Cpu, .Gpu, .CriticalPath]
        {
            result.series.add(ProfileSeries{measure: measure})
        }

        return result
    }

    mtd opDrop()
    {
        for slot in .slots
        {
            Swag.assert(not slot.pool.isValid(), "release the profiler's query pools before dropping it")
            for counters in slot.counters
            {
                Swag.assert(not counters.pool.isValid(), "release the profiler's query pools before dropping it")
            }
        }

        for name in .names
        {
            Memory.delete(name)
        }
    }

    // Destroys the query pools on `device`; GPU results still pending are lost.
    mtd release(device: IDevice)
    {
        for ref slot in .slots
        {
            device.destroyQueryPool(slot.pool)
            slot.pool     = {}
            slot.capacity = 0
            slot.pending  = false
            for ref counters in slot.counters
            {
                device.destroyQueryPool(counters.pool)
                deref counters = {}
            }
        }
    }

    // Reports whether frames are measured.
    mtd const isEnabled()->bool => .enabled

    // Reports whether future frames request pipeline statistics alongside their timings.
    mtd const isPipelineStatisticsEnabled()->bool => .pipelineStatistics

    // Turns per-pass pipeline statistics on or off from the next measured frame.
    //
    // The counters are off by default and can affect timings. They are collected for timed passes
    // on devices with [[Prism.DeviceFeatures.pipelineStatistics]].
    mtd setPipelineStatistics(enabled: bool)
    {
        .pipelineStatistics = enabled
    }

    // Turns measuring on or off from the next frame.
    //
    // Off, a job mark costs one test, the render graph writes no timestamp, and the statistics
    // stay those of the last frame measured.
    mtd setEnabled(enabled: bool)
    {
        .enabled = enabled
    }

    // Returns the profiler's clock, in nanoseconds.
    mtd const now()->u64
    {
        if let clock = .clock
        {
            return clock()
        }

        return Gpu.monotonicTicksToNanoseconds(Time.monotonicTicks())
    }

    // Starts measuring a job of the open frame and returns its mark, to give to
    // [[Prism.FrameProfiler.endJob]].
    //
    // Callable from any thread. `parent` names the job this one belongs to, such as the job that
    // spawned it; a job without one is a frame job. `name` is borrowed until the frame ends. The
    // returned mark names nothing when profiling is off or the frame already holds
    // [[Prism.FrameProfiler.MaxJobs]] jobs.
    //
    // A job belongs to the frame open when it begins. When frames overlap, as the frames of a
    // [[Prism.View]] do, the jobs that prepare the next frame before the current one ends count
    // in the current one, and the jobs that end after it are measured up to its end.
    mtd beginJob(name: string, parent: ProfileJob = {})->ProfileJob
        where .records keeps name => .begin(name, parent, false)

    // Starts measuring a job that waits, for the GPU or another thread, rather than works.
    //
    // Same as [[Prism.FrameProfiler.beginJob]], except that the wait is not part of the work of
    // the frame: it is counted in [[Prism.FrameStats.waitMs]], not in the critical path, which
    // already holds the GPU time the CPU waits for.
    mtd beginWait(name: string, parent: ProfileJob = {})->ProfileJob
        where .records keeps name => .begin(name, parent, true)

    // Ends the job `job` began, from any thread; a mark that names nothing is ignored.
    //
    // End every job before the frame it belongs to ends.
    mtd endJob(job: ProfileJob)
    {
        if job.index
        {
            .records[(job.index - 1) % RecordCapacity].end = .now()
        }
    }

    // Returns the most recently published frame, with GPU timings when available.
    //
    // Empty until a frame is published. The statistics can change when the profiler collects
    // completed frames. Copy them to keep them.
    mtd const frameStats()->*const FrameStats => ref .latest

    // Sets an observer that sees each published frame, including several collected at once.
    //
    // It runs synchronously on the thread that collects the timings. The borrowed
    // [[Prism.FrameStats]] is valid for that call. Set or clear the observer between frames
    // when collection is idle, keep its captures alive until then, and do not call the
    // profiler again from the observer. Pass `null` to stop observing.
    mtd setFrameObserver(observer: maybe func||(*const FrameStats))
        where .observer keeps observer
    {
        .observer = observer
    }

    // Reports whether [[Prism.FrameProfiler.frameStats]] holds a frame.
    mtd const hasFrameStats()->bool => .published
}

private impl FrameProfiler
{
    // Records the start of a job of the open frame.
    mtd begin(name: string, parent: ProfileJob, waits: bool, readyTicks = 0_u64)->ProfileJob
    {
        // A profiler not made by `create` has no records, and measures nothing.
        if not .enabled or .records.isEmpty()
        {
            return {}
        }

        let first = Swag.atomicLoad(ref .frameFirst)
        let index = .recordCount.add(1)
        if index - first >= MaxJobs
        {
            return {}
        }

        let record = ref .records[index % RecordCapacity]
        with record
        {
            .name   = name
            .parent = parent.index
            .waits  = waits
            .thread = Env.Process.currentThreadId()
            .end    = 0
            .start  = me.now()
            .ready  = readyTicks ? Gpu.monotonicTicksToNanoseconds(readyTicks) : 0
        }

        Swag.atomicStore(ref record.serial, index + 1)
        return {index + 1}
    }
}

internal impl FrameProfiler
{
    // Starts measuring a job with its optional TaskGraph readiness sample.
    mtd beginScheduledJob(name: string, parent: ProfileJob, readyTicks: u64)->ProfileJob
        where .records keeps name => .begin(name, parent, false, readyTicks)

    // Marks dispatch at the start of a job whose work has separate timing scopes.
    mtd noteScheduledStart(name: string, readyTicks: u64)
        where .records keeps name
    {
        let job = .beginScheduledJob(name, {}, readyTicks)
        if job.index
        {
            let record = ref .records[(job.index - 1) % RecordCapacity]
            record.end = record.start
        }
    }

    // Starts the GPU timing of the open frame in slot `slot` of the frame ring.
    //
    // The frame ring waited for the frame that last used the slot, so its results are read
    // without waiting. Nothing is timed when profiling is off or the device has no timestamps.
    mtd beginFrame(device: IDevice, slot: u32)
        where ends .latest.jobs
        where ends .latest.passes
        where ends .names
        where ends .series
    {
        .slot = Swag.U32.Max
        .passNames.clear()
        .passQueues.clear()
        if not .enabled or not device.features().timestamps
        {
            return
        }

        .collect(device)

        // Results the GPU has not delivered by now are given up rather than waited for.
        let reused = ref .slots[slot]
        if reused.pending
        {
            reused.pending        = false
            reused.stats.gpuTimed = false
            reused.stats.passes.clear()
            .publish(ref reused.stats)
        }

        .slot = slot
        reused.parts.clear()
        for ref counters in reused.counters
        {
            counters.queries = 0
        }
    }

    // Returns the pool whose queries from zero time the open frame's `passes` passes, two each,
    // or an invalid pool when the frame is not timed.
    mtd reserveQueries(device: IDevice, passes: u32)->QueryPoolHandle fail
    {
        if .slot == Swag.U32.Max or not passes
        {
            return {}
        }

        let slot = ref .slots[.slot]
        if slot.capacity < passes * 2
        {
            device.destroyQueryPool(slot.pool)
            slot.pool     = {}
            slot.capacity = 0
            let capacity = Math.max(passes * 2, 64)
            slot.pool     = try device.createQueryPool(capacity)
            slot.capacity = capacity
        }

        return slot.pool
    }

    // Reserves one pipeline statistics query per recorded part of the passes on `queue`.
    mtd reserveStatistics(device: IDevice, queue: QueueKind, parts: u32)->QueryPoolHandle fail
    {
        if device is IPipelineStatistics as statistics
        {
            let counters = ref .slots[.slot].counters[cast(u32, queue)]
            if counters.capacity < parts
            {
                let capacity = Math.max(parts, 64)
                let pool     = try statistics.createPipelineStatisticsPool(queue, capacity)
                device.destroyQueryPool(counters.pool)
                counters.pool     = pool
                counters.capacity = capacity
            }
            else
            {
                // FrameRing.begin made the pool idle before this frame reuses it.
                try statistics.resetPipelineStatistics(counters.pool, parts)
            }

            counters.queries = parts
            return counters.pool
        }

        return {}
    }

    // Records that the next timed pass of the open frame is `name`, run on `queue`.
    //
    // Passes are noted in the order of their queries. `name` is borrowed until the frame ends.
    mtd notePass(name: string, queue: QueueKind, statisticsParts: u32)
        where .passNames keeps name
        where ends .passNames
        where ends .passQueues
    {
        .passNames.add(name)
        .passQueues.add(queue)
        if .pipelineStatistics
        {
            .slots[.slot].parts.add(statisticsParts)
        }
    }

    // Ends the open frame and publishes every frame whose GPU results are ready.
    //
    // `tickets` identify this frame's submitted work. `submissionSerial` and `simulationTick`
    // associate the delayed timings with the view submission and its inputs. `frameRequest`
    // identifies the request of an owning or borrowing [[Prism.View]]. `originRevision` is the
    // coordinate-origin revision of the world the frame drew.
    mtd endFrame(device: IDevice, tickets: [..] const SubmitTicket, submissionSerial = 0_u64,
                 simulationTick: SimulationTick = {}, frameRequest = 0_u64, originRevision = 0_u64)
    {
        if not .enabled
        {
            .frames     += 1
            .frameStart = .now()
            .collect(device)
            return
        }

        let end   = .now()
        let begun = .recordCount.load()
        let timed = .slot != Swag.U32.Max and .passNames.count != 0
        var stats = ref .building
        if timed
        {
            stats = ref .slots[.slot].stats
        }

        stats.jobs.clear()
        stats.passes.clear()
        stats.frameIndex       = .frames
        stats.submissionSerial = submissionSerial
        stats.simulationTick   = simulationTick
        stats.frameRequest     = frameRequest
        stats.originRevision   = originRevision
        Swag.init(ref stats.tickets, 1)
        for ticket in tickets where ticket.isValid()
        {
            let queue = cast(u32, ticket.queue)
            if ticket.value > stats.tickets[queue].value
            {
                stats.tickets[queue] = ticket
            }
        }

        stats.startNs    = .frameStart
        stats.submitNs   = end
        stats.frameMs    = .frames ? milliseconds(.frameStart, end) : 0
        stats.gpuTimed   = timed
        stats.gpuStart   = {}
        stats.gpuMs      = 0
        stats.passesMs   = 0
        .fillJobs(stats, begun, end)

        if timed
        {
            for name, index in .passNames
            {
                stats.passes.add(PassTiming{name: .intern(name), queue: .passQueues[index]})
            }

            with ref .slots[me.slot]
            {
                .pending = true
                .queries = cast(u32, me.passNames.count * 2)
                .tickets.clear()
                .tickets.add(tickets)
            }
        }

        .frames     += 1
        .frameStart = end
        Swag.atomicStore(ref .frameFirst, begun)
        .slot = Swag.U32.Max
        .passNames.clear()
        .passQueues.clear()

        // Publish completed GPU frames before advancing the latest sample with CPU timings.
        .collect(device)
        if not timed
        {
            .publish(stats)
        }
    }

    // Forgets the jobs and passes of a frame that failed before it ended; they count in no frame.
    mtd abandonFrame()
    {
        Swag.atomicStore(ref .frameFirst, .recordCount.load())
        .slot = Swag.U32.Max
        .passNames.clear()
        .passQueues.clear()
    }

    // Publishes, oldest first, every pending frame whose submissions are complete, without waiting.
    mtd collect(device: IDevice)
    {
        discard catch .collectReady(device)
    }

    // Returns whether GPU results are still pending. Propagates errors from checked ticket polls.
    mtd poll(device: IDevice)->bool fail
    {
        if device is Gpu.ISubmissionTicketPolling as polling
        {
            return try .collectReady(device, polling)
        }

        return try .collectReady(device)
    }

    private mtd collectReady(device: IDevice, polling: maybe Gpu.ISubmissionTicketPolling = null)->bool fail
    {
        for
        {
            var oldest: maybe *ProfileSlot
            for ref slot in .slots where slot.pending
            {
                if not oldest or slot.stats.frameIndex < oldest.stats.frameIndex
                {
                    oldest = slot
                }
            }

            if not oldest
            {
                return false
            }

            for ticket in oldest.tickets
            {
                let complete = polling ? try polling.pollSubmissionTicket(ticket) : device.isComplete(ticket)
                if not complete
                {
                    return true
                }
            }

            oldest.pending = false
            .readPasses(device, oldest)
            if oldest.stats.gpuTimed and (oldest.counters[0].queries or oldest.counters[1].queries)
            {
                .readStatistics(device, oldest)
            }

            .publish(ref oldest.stats)
        }
    }

    mtd readStatistics(device: IDevice, slot: *ProfileSlot)
        where ends .statistics
    {
        if device is IPipelineStatistics as statistics
        {
            for counters, queue in slot.counters where counters.queries
            {
                .statistics.resize(counters.queries)
                let statisticsSlice = .statistics.toSlice()
                catch statistics.readPipelineStatistics(counters.pool, 0, statisticsSlice)
                {
                    continue
                }

                var first = 0_u32
                for ref pass, index in slot.stats.passes where cast(u32, pass.queue) == queue
                {
                    let count = slot.parts[index]
                    for part in statisticsSlice[first until first + count]
                    {
                        pass.pipeline.inputPrimitives     += part.inputPrimitives
                        pass.pipeline.vertexInvocations   += part.vertexInvocations
                        pass.pipeline.clippingInvocations += part.clippingInvocations
                        pass.pipeline.clippingPrimitives  += part.clippingPrimitives
                        pass.pipeline.fragmentInvocations += part.fragmentInvocations
                        pass.pipeline.computeInvocations  += part.computeInvocations
                    }

                    pass.pipeline.measured = count != 0
                    first += count
                }
            }
        }
    }

    // Reads the timestamps of a complete frame into the times of its passes, which then count
    // in its critical path.
    //
    // A frame whose timestamps cannot be read, or wrapped around, keeps its CPU part only.
    mtd readPasses(device: IDevice, slot: *ProfileSlot)
        where ends .timestamps
    {
        let stats = ref slot.stats
        .timestamps.resize(slot.queries)
        catch device.readTimestamps(slot.pool, 0, .timestamps.toSlice())
        {
            stats.gpuTimed = false
            stats.passes.clear()
            return
        }

        var first = Swag.U64.Max
        var last  = 0_u64
        for index in stats.passes.count
        {
            first = Math.min(first, .timestamps[index * 2])
            last  = Math.max(last, .timestamps[index * 2 + 1])
        }

        for ref pass, index in stats.passes
        {
            let begin = .timestamps[index * 2]
            let end   = .timestamps[index * 2 + 1]
            if end < begin
            {
                stats.gpuTimed = false
                stats.passes.clear()
                stats.passesMs = 0
                return
            }

            pass.startMs   = milliseconds(first, begin)
            pass.endMs     = milliseconds(first, end)
            pass.gpuMs     = milliseconds(begin, end)
            stats.passesMs += pass.gpuMs
        }

        stats.gpuMs = milliseconds(first, last)
        stats.criticalPathMs += stats.gpuMs
        if .clock
        {
            return
        }

        if device is ITimestampCalibration as calibrated
        {
            let start = calibrated.calibrateTimestamp(first)
            if not start.isValid()
            {
                return
            }

            // Clamp the uncertainty window to representable CPU times.
            let now      = .now()
            let earliest = stats.startNs - Math.min(stats.startNs, start.maxDeviationNs)
            let latest   = now + Math.min(Swag.U64.Max - now, start.maxDeviationNs)
            if start.monotonicNs >= earliest and start.monotonicNs <= latest
            {
                stats.gpuStart = start
            }
        }
    }

    // Copies the jobs of the open frame, the jobs begun before serial `begun`, ended at `end`,
    // into `stats`, with the CPU totals and the critical path.
    mtd fillJobs(stats: *FrameStats, begun, end: u64)
        where ends .names
        where ends stats.jobs
    {
        let base  = .frameFirst
        let count = cast(u32, Math.min(begun - base, cast(u64, MaxJobs)))
        stats.droppedJobs = cast(u32, begun - base - count)

        var first     = end
        var last      = .frameStart
        var work:               [MaxJobs] CpuJobInterval
        var workCount = 0_u32
        var longestChild:       [MaxJobs] u32
        var workTime, waitTime: u64
        for index in count
        {
            // A job counted but not yet written began as the frame ended: it takes no time.
            var record = .records[(base + index) % RecordCapacity]
            if Swag.atomicLoad(ref .records[(base + index) % RecordCapacity].serial) != base + index + 1
            {
                record = {start: end, end: end}
            }

            let finish   = record.end ? record.end : end
            let parent   = record.parent > base and record.parent - base <= count ? cast(u32, record.parent - base) : 0
            let duration = finish - Math.min(record.start, finish)
            let elapsed  = milliseconds(0, duration)
            first = Math.min(first, record.start)
            last  = Math.max(last, finish)
            stats.jobs.add(JobTiming{name: .intern(record.name),
                                     thread: record.thread,
                                     parent: parent,
                                     waits: record.waits,
                                     readyNs: record.ready,
                                     startMs: milliseconds(.frameStart, record.start),
                                     endMs: milliseconds(.frameStart, finish),
                                     cpuMs: elapsed,
                                     critical: not parent and not record.waits})

            if parent
            {
                let child = longestChild[parent - 1]
                if not child or elapsed > stats.jobs[child - 1].cpuMs
                {
                    longestChild[parent - 1] = index + 1
                }
            }
            else if record.waits
            {
                waitTime += duration
            }
            else
            {
                workTime += duration

                // Workers can publish a later timestamp in an earlier record.
                var slot = workCount
                while slot and work[slot - 1].start > record.start
                {
                    work[slot] = work[slot - 1]
                    slot       -= 1
                }

                work[slot] = {record.start, finish}
                workCount  += 1
            }
        }

        for index in count where stats.jobs[index].critical
        {
            let child = longestChild[index]
            if child
            {
                stats.jobs[child - 1].critical = true
            }
        }

        var coveredUntil, active: u64
        for interval in work[0 until workCount]
        {
            let start = Math.max(coveredUntil, interval.start)
            if interval.end > start
            {
                active       += interval.end - start
                coveredUntil = interval.end
            }
        }

        // The union and the totals use the same units until the final conversion.
        stats.jobsMs         = milliseconds(0, workTime)
        stats.waitMs         = milliseconds(0, waitTime)
        stats.cpuMs          = count ? milliseconds(first, last) : 0
        stats.criticalPathMs = milliseconds(0, active)
    }

    // Adds a complete frame to the recent history, fills its summaries, and makes it the latest.
    //
    // A frame older than the latest one, whose GPU results came back late, is dropped.
    mtd publish(stats: *FrameStats)
        where ends .latest.jobs
        where ends .latest.passes
        where ends .names
        where ends .series
    {
        if .published and stats.frameIndex <= .latest.frameIndex
        {
            return
        }

        // The first frame has no previous one to measure its period from.
        let sample = stats.frameIndex + 1
        if stats.frameIndex
        {
            .push(.seriesOf(.Frame, ""), sample, stats.frameMs)
        }

        .push(.seriesOf(.Cpu, ""), sample, stats.cpuMs)
        .push(.seriesOf(.CriticalPath, ""), sample, stats.criticalPathMs)
        if stats.gpuTimed
        {
            .push(.seriesOf(.Gpu, ""), sample, stats.gpuMs)
        }

        for pass in stats.passes
        {
            .push(.seriesOf(.Pass, pass.name), sample, pass.gpuMs)
        }

        for job in stats.jobs
        {
            .push(.seriesOf(job.parent ? .ChildJob : .FrameJob, job.name), sample, job.cpuMs)
        }

        for ref series in .series where series.frame == sample
        {
            series.stats = summarize(series.order[0 until series.count])
        }

        stats.recentFrame        = .seriesOf(.Frame, "").stats
        stats.recentCpu          = .seriesOf(.Cpu, "").stats
        stats.recentGpu          = .seriesOf(.Gpu, "").stats
        stats.recentCriticalPath = .seriesOf(.CriticalPath, "").stats
        for ref pass in stats.passes
        {
            pass.recent = .seriesOf(.Pass, pass.name).stats
        }

        for ref job in stats.jobs
        {
            job.recent = .seriesOf(job.parent ? .ChildJob : .FrameJob, job.name).stats
        }

        .latest.copyFrom(stats)
        .published = true
        if let observer = .observer
        {
            observer(ref .latest)
        }
    }

    // Adds `value` to `series` as the sample of frame `sample` - 1, summing samples of one frame.
    func push(series: *ProfileSeries, sample: u64, value: f64)
    {
        if series.frame == sample
        {
            let lastIndex = (series.next + FrameProfiler.HistoryFrames - 1) % FrameProfiler.HistoryFrames
            let previous = series.values[lastIndex]
            series.values[lastIndex] += cast(f32, value)
            reorder(series.order[0 until series.count], previous, series.values[lastIndex])
            return
        }

        let previous = series.values[series.next]
        series.values[series.next] = cast(f32, value)
        if series.count < FrameProfiler.HistoryFrames
        {
            series.order[series.count] = Swag.F32.Inf
            series.count += 1
            reorder(series.order[0 until series.count], Swag.F32.Inf, cast(f32, value))
        }
        else
        {
            reorder(series.order[0 until series.count], previous, cast(f32, value))
        }

        series.next  = (series.next + 1) % FrameProfiler.HistoryFrames
        series.frame = sample
    }

    // Replaces `previous`, one of the values of `order`, by `value`, and keeps the ascending order.
    // Every pass and job has a series: sorting each again at every frame would cost more than most
    // of what they measure.
    private func reorder(order: [..] f32, previous, value: f32)
    {
        var index = 0_u64
        while index + 1 < order.count and order[index] < previous
        {
            index += 1
        }

        while index + 1 < order.count and order[index + 1] < value
        {
            order[index] = order[index + 1]
            index += 1
        }

        while index and order[index - 1] > value
        {
            order[index] = order[index - 1]
            index -= 1
        }

        order[index] = value
    }

    // Returns the series of `measure` for `name`, adding it the first time.
    mtd seriesOf(measure: ProfileMeasure, name: string)->*ProfileSeries
        where ends .names
        where ends .series
    {
        for ref series in .series where series.measure == measure and series.name == name
        {
            return series
        }

        .series.add(ProfileSeries{measure: measure, name: .intern(name)})
        return .series.backPtr()
    }

    // Returns a copy of `name` that lives as long as the profiler, made once per distinct name.
    mtd intern(name: string)->string
        where ends .names
    {
        for known in .names where deref known == name
        {
            return known.toString()
        }

        let copy = Memory.new!{String}()
        deref copy = String.from(name)
        .names.add(copy)
        return copy.toString()
    }
}

// Returns the milliseconds from `start` to `end`, times of the profiler's clock; zero when `end`
// is not later.
private func milliseconds(start, end: u64)->f64 => end > start ? cast(f64, end - start) / 1_000_000.0 : 0

// Returns the summary of the values of `order`, which ascend.
private func summarize(order: [..] const f32)->TimingStats
{
    var result: #returntype
    let count = order.count
    if not count
    {
        return result
    }

    var total = 0_f64
    for value in order
    {
        total += value
    }

    result.samples = cast(u32, count)
    result.minimum = order[0]
    result.maximum = order[count - 1]
    result.mean    = total / cast(f64, count)
    result.median  = count % 2 == 1 ? order[count / 2] : (cast(f64, order[count / 2 - 1]) + order[count / 2]) / 2
    result.p95     = order[(count * 95 + 99) / 100 - 1]
    return result
}
