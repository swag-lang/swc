#global namespace Swag
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Host counters share one time unit. Memory values are bytes; validity is independent.
#[Swag.NoDoc]
struct WorkPressure
{
    cpuValid:             bool
    memoryValid:          bool
    totalTicks:           u64
    idleTicks:            u64
    processTicks:         u64
    physicalBytes:        u64
    availableBytes:       u64
    commitBytes:          u64
    availableCommitBytes: u64
}

// Samples host CPU and memory counters together. Check each validity flag before use.
#[Swag.NoDoc]
func workPressure()->WorkPressure => __hostWorkPressure()

// Returns available physical memory in bytes and whether the host supplied the value.
#[Swag.NoDoc]
func availablePhysicalMemory()->struct {bytes: u64, valid: bool}
{
    let sample = __hostWorkPressure()
    return {sample.availableBytes, sample.memoryValid}
}

// Stateful admission policy, separated from host sampling so pressure transitions are testable.
#[Swag.NoDoc]
struct BackgroundBudget
{
    limit:    u32 = 1
    previous: WorkPressure
}

impl BackgroundBudget
{
    // Running bodies keep their slots. Contraction affects the next admission, never preempts work.
    mtd update(sample: WorkPressure, workers, running: u32)
    {
        let ceiling = Swag.max(workers, 1)
        var target  = .limit
        if sample.cpuValid and
           .previous.cpuValid and
           sample.totalTicks > .previous.totalTicks and
           sample.idleTicks >= .previous.idleTicks and
           sample.processTicks >= .previous.processTicks
        {
            let elapsed  = sample.totalTicks - .previous.totalTicks
            let idle     = sample.idleTicks - .previous.idleTicks
            let own      = sample.processTicks - .previous.processTicks
            let external = remainingAfter(remainingAfter(elapsed, idle), own)

            // Exclude this process so productive background work does not throttle itself.
            // Leave one worker's worth of CPU for interactive work when there is room.
            let share = cast(f64, elapsed - external) / cast(f64, elapsed)
            target = cast(u32, share * cast(f64, ceiling))
            if target > 1
            {
                target -= 1
            }
        }

        if sample.memoryValid
        {
            // Keep an eighth of physical/commit capacity free. One additional body needs
            // 256 MiB of headroom; this is admission guidance, not an allocation guarantee.
            const PerBodyBytes = 256_u64 * 1024 * 1024
            let physical = remainingAfter(sample.availableBytes, sample.physicalBytes / 8)
            let commit   = remainingAfter(sample.availableCommitBytes, sample.commitBytes / 8)
            let headroom = Swag.min(physical, commit)
            let bodies   = headroom != 0 ? cast(u64, running) + headroom / PerBodyBytes : 0_u64
            target = cast(u32, Swag.min(bodies, cast(u64, target)))
        }
        else
        {
            target = Swag.min(target, .limit)
        }

        // Recover gradually; a single idle sample must not release the entire backlog at once.
        // One body is always admitted, so background work progresses under any pressure.
        target    = Swag.min(target, .limit + 2_u32)
        .limit    = Swag.max(Swag.min(target, ceiling), 1)
        .previous = sample
    }
}

// Returns what `used` leaves of `total`, or zero when it exceeds it.
private func remainingAfter(total, used: u64)->u64 => total > used ? total - used : 0
