#global #[Swag.StrictSafety]
#global public

using Core

// State of an optionally measured windowless compute submission.
enum ComputeTimingState
{
    Disabled        // No device timing was requested.
    Unsubmitted     // The owner has not attempted to submit timed work, or submission failed.
    Unsupported     // The queue has no device clock available for this trace.
    Pending         // A timed submission has not been retired by its owner.
    Unavailable     // Query setup, readback or a reliable timestamp interval could not be obtained.
    Measured        // A device timestamp interval is available, including a possible zero duration.
}

// Device timing for the owner's graphics-queue submission, including command barriers and copies.
// Uploads outside the submitted lists, query readback and host waits are outside this interval.
// CpuDevice's simulated query clock cannot produce a measured duration.
struct ComputeTiming
{
    public readonly
    {
        state:           ComputeTimingState
        elapsedNs:       u64    // Read only when the state is Measured.
        timestampWrites: u32    // Actual timestamp commands recorded, including on rejected submission.
    }
}

internal impl ComputeTiming
{
    func snapshot(state: ComputeTimingState, elapsedNs: u64 = 0, timestampWrites: u32 = 0)->ComputeTiming
    {
        return {state, elapsedNs, timestampWrites}
    }
}

internal struct ComputeTimestampDuration
{
    available:   bool
    elapsedNs:   u64
}

// Query support alone is insufficient: SoftGpu also exposes a simulated query clock.
internal interface IComputeTimestampClock
{
    mtd supportsGraphicsTimestamps()->bool
    mtd readComputeDuration(pool: QueryPoolHandle, hostElapsedNs: u64)->ComputeTimestampDuration fail
}

internal struct ComputeTimestampSample
{
    pool:         QueryPoolHandle
    beforeSubmit: u64
}

internal impl ComputeTimestampSample
{
    // Bracket the work in its existing submission. Prefix and suffix are separate lists
    // so the command indices in the work's snapshot still identify its recorded commands.
    mtd submit(device: IDevice, commands: *const CommandList, trace: *ComputeCommandTrace)->SubmitTicket fail
    {
        if trace.timing.state != .Unsubmitted
        {
            return try device.submit({lists: [commands]})
        }
        var supported = false
        if device is IComputeTimestampClock as clock
        {
            supported = clock.supportsGraphicsTimestamps()
        }
        if not supported
        {
            trace.setTiming(.Unsupported)
            return try device.submit({lists: [commands]})
        }

        .pool = catch device.createQueryPool(2)
        {
            trace.setTiming(.Unavailable)
            return try device.submit({lists: [commands]})
        }
        var first, last: CommandList
        first.resetQueries(.pool, 0, 2)
        first.writeTimestamp(.pool, 0)
        last.writeTimestamp(.pool, 1)
        trace.setTiming(.Unsubmitted, timestampWrites: 2)
        .beforeSubmit = Time.monotonicTicks()
        let ticket = try device.submit({queue: .Graphics, lists: [ref first, commands, ref last]})
        trace.setTiming(.Pending)
        return ticket
    }

    // Only the owner calls this after its normal wait succeeds.
    mtd const read(device: IDevice, trace: *ComputeCommandTrace)
    {
        if not .pool.isValid()
        {
            return
        }

        trace.setTiming(.Unavailable)
        let now = Time.monotonicTicks()
        if now < .beforeSubmit
        {
            return
        }
        let hostElapsedNs = monotonicTicksToNanoseconds(now - .beforeSubmit)
        if device is IComputeTimestampClock as clock
        {
            let duration = catch clock.readComputeDuration(.pool, hostElapsedNs)
            {
                return
            }
            if duration.available
            {
                trace.setTiming(.Measured, elapsedNs: duration.elapsedNs)
            }
        }
    }

    mtd release(device: IDevice)
    {
        if .pool.isValid()
        {
            device.destroyQueryPool(.pool)
            deref me = {}
        }
    }
}
