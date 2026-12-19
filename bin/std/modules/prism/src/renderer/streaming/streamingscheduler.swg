#global internal

using Core

// The renderer's loading plans use one executor independent of the frame and device executors.
// Producers keep their own residency policy and return ready work through their plan packets.
#[Swag.NoCopy]
struct StreamingScheduler
{
    executor:   Swag.Executor
    memoryWork: Swag.Work
    heaps:      DeviceMemory
    nextSample: u64
}

impl StreamingScheduler
{
    mtd submit(work: *Swag.Work, body: func||())
    {
        work.submit(body, executor: ref .executor)
    }

    // Heap telemetry is independent of request scheduling. Reuse the last valid sample while
    // the driver is measuring, while the device allocator enforces its hard memory limit.
    mtd sampleMemory(device: *VulkanDevice, previous: DeviceMemory)->DeviceMemory
    {
        if not previous.measured
        {
            return device.accountHeapUsage(previous)
        }

        if .memoryWork.isPending()
        {
            return previous
        }

        let memory = .heaps.heapCount ? .heaps : previous
        let now    = Time.monotonicMilliseconds()
        if now >= .nextSample
        {
            .nextSample = now + 100
            let scheduler = me
            .memoryWork.submit(func|scheduler, device|() { scheduler.heaps = device.queryHeaps() }, .Background)
        }

        return memory
    }
}

// A single admission window for device work across all asset types. Checks are between
// publications. A driver call or a thread deschedule can still exceed the window.
struct StreamingFrameBudget
{
    clock: Time.Stopwatch
}

impl StreamingFrameBudget
{
    func start(limited: bool)->StreamingFrameBudget
    {
        var result: #returntype
        if limited
        {
            result.clock.start()
        }

        return result
    }

    mtd const hasRoom()->bool => not .clock.isRunning() or .clock.elapsedMicroseconds() < 3000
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
            scheduler.executor.start()
            .streamScheduler = scheduler
        }

        return .streamScheduler
    }
}
