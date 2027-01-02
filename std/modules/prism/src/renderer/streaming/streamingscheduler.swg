#global internal

using Core

// Shares I/O workers across asset requests and runs residency plans off the frame thread.
// Asset loaders decode on the runtime pool and return ready work through their plan packets.
#[Swag.NoCopy]
struct StreamingScheduler
{
    executor:       Swag.Executor
    files:          Streaming.FileSource
    stagingBudget:  Streaming.StagingBudget
    profileCapture: maybe *ProfileSnapshot
    memoryWork:     Swag.Work
    heaps:          DeviceMemory                       // The last finished measure.
    committed:      [MaxDeviceMemoryHeaps] u64         // What the device had committed when it was asked for.
    nextHeaps:      DeviceMemory                       // The measure the worker writes.
    nextCommitted:  [MaxDeviceMemoryHeaps] u64
    nextSample:     u64
    nextService:    u64
}

impl StreamingScheduler
{
    // The device owner checks for new work while waiting for presentation or another request.
    const PollIntervalMs = 4_u64

    // Threads that read files. They mostly wait for the disk, and a machine with more processors feeds more decoders.
    func readThreads()->u32 => Hardware.processorShare(4, 4)

    // Reads given to the source at once: enough for each thread to find the next one ready, few enough to keep the order
    // of urgency. The staging budget bounds their bytes.
    func readsInFlight()->u32 => 8 * readThreads()

    mtd submit(work: *Swag.Work, body: func||())
        where .executor keeps work
        where work keeps body
    {
        work.submit(body, executor: ref .executor)
    }

    mtd beginWork(name: string)->ProfileWork
        where result from me or name => .profileCapture?.beginWork(name) orelse ProfileWork{}

    // Heap telemetry is independent of request scheduling. Reuse the last valid sample while
    // the driver is measuring, with what the device has committed and released since, while the
    // device allocator enforces its hard memory limit.
    mtd sampleMemory(device: *VulkanDevice, previous: DeviceMemory)->DeviceMemory
        where .memoryWork keeps device
    {
        if not previous.measured
        {
            return device.accountHeapUsage(previous)
        }

        if not .memoryWork.isPending()
        {
            if .nextHeaps.heapCount
            {
                .heaps     = .nextHeaps
                .committed = .nextCommitted
            }

            let now = Time.monotonicMilliseconds()
            if now >= .nextSample
            {
                .nextSample    = now + 100
                .nextCommitted = device.heapCommitments()
                let scheduler = me
                .memoryWork.submit(func|scheduler, device|() { scheduler.nextHeaps = device.queryHeaps() }, .Background)
            }
        }

        return .heaps.heapCount ? .heaps.since(.committed, device.heapCommitments()) : previous
    }
}

// A single admission window for device work across all asset types. Checks are between
// publications. A driver call or a thread deschedule can still exceed the window.
struct StreamingFrameBudget
{
    clock:   Time.Stopwatch
    startNs: u64
    frameNs: f64
    gpuNs:   f64
    pace:    f64 = 1    // How many target frames the last frame lasted, which stretch every time slice.
}

impl StreamingFrameBudget
{
    const GpuFrameShare = 0.15

    // Returns how much to stretch the time slices after a frame of `lastMs`. They are shares of the
    // target frame: kept fixed under a scene that misses it by far, they would leave streaming a
    // few calls a second, and the scene would wait minutes for the data that makes it cheaper. Nothing bounds the stretch:
    // streaming takes the same share of a frame of any length, so the time it adds cannot feed itself.
    func paceOf(lastMs, targetMs: f64)->f64
    {
        let target = targetMs > 0 and Math.isFinite(targetMs) ? targetMs : RenderSettings.DefaultTargetMs
        return Math.isFinite(lastMs) ? Math.max(lastMs / target, 1) : 1
    }

    // Returns the microseconds of a share `part` of the last frame, never less than `least`, so that work advances on any
    // machine.
    mtd const share(part: f64, least: u64)->u64 => Math.max(least, cast(u64, .frameNs * .pace * part / 1000))

    // Reserve a share of the requested frame time for asynchronous GPU streaming work.
    func start(limited: bool, targetMs: f32, pace: f64 = 1)->StreamingFrameBudget
    {
        var result: #returntype
        let frameMs = targetMs > 0 and Math.isFinite(targetMs) ? targetMs : RenderSettings.DefaultTargetMs
        result.frameNs = cast(f64, frameMs) * 1_000_000
        result.gpuNs   = result.frameNs * GpuFrameShare
        result.pace    = pace
        if limited
        {
            result.startNs = snapshotNow()
            result.clock.start()
        }

        return result
    }

    // Reserve room for follow-up work that runs after demand collection.
    mtd const hasRoom(reservedUs: f64 = 0)->bool
        => not .clock.isRunning() or (cast(f64, .clock.elapsedMicroseconds()) + reservedUs) * 1000 < .frameNs * GpuFrameShare * .pace
}

impl Renderer
{
    mtd streamingScheduler()->maybe *StreamingScheduler
    {
        if not (.device is VulkanDevice) or Swag.jit()
        {
            return null
        }

        if not .streamScheduler
        {
            let scheduler = Memory.new!{StreamingScheduler}()
            scheduler.profileCapture = .profileCapture
            scheduler.files = Streaming.FileSource.create({threads: StreamingScheduler.readThreads()})
            scheduler.stagingBudget.setLimit(Cook.hostTransferBudget(Streaming.MinStagingBytes))
            scheduler.executor.start("Prism Stream")
            .streamScheduler = scheduler
        }

        return .streamScheduler
    }
}
