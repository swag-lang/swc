#global public
#global namespace Hardware
#global #[Swag.StrictSafety]

// What an operation may take of the machine, each kind of resource being read here only.
//
// A caller names the part that suits it and the least it needs to advance on any machine, never a
// maximum: [[Hardware.processorShare]] for threads and operations side by side,
// [[Hardware.memoryShare]] for what must be the same in every run, and
// [[Hardware.freeMemoryShare]] for a budget that follows the other programs.

// Milliseconds during which a reading of the free memory holds.
private const FreeMemoryPeriodMs = 250_u64

// Processors and physical bytes of the machine, which do not change; zero until they are read.
private var g_Processors:    AtomicValue!{u32}
private var g_PhysicalBytes: AtomicValue!{u64}

// Free bytes of the machine, and the time of the next reading.
private var g_FreeBytes:  AtomicValue!{u64}
private var g_NextReadMs: AtomicValue!{u64}

// Returns one `parts`th of the processors of the machine, and `least` at least.
//
// `parts` must be positive.
func processorShare(least: u32, parts: u32 = 1)->u32
{
    Swag.assert(parts > 0)
    var processors = g_Processors.load()
    if not processors
    {
        processors = Math.max(processorCount(), 1)
        discard g_Processors.exchange(processors)
    }

    return Math.max(processors / parts, least)
}

// Returns one `parts`th of the physical memory of the machine, in bytes, and `least` at least.
//
// It is the same in every run on one machine, whatever the other programs take. `parts` must be positive.
func memoryShare(least: u64, parts: u64 = 8)->u64
{
    Swag.assert(parts > 0)
    var bytes = g_PhysicalBytes.load()
    if not bytes
    {
        let host = Swag.workPressure()
        bytes = Math.max(host.memoryValid ? host.physicalBytes : 0, 1)
        discard g_PhysicalBytes.exchange(bytes)
    }

    return Math.max(bytes / parts, least)
}

// Returns how many items of `itemBytes` bytes fit one `parts`th of the physical memory of the machine, and
// `least` at least.
//
// It never exceeds what an index of 32 bits can name, unless `least` does. `itemBytes` and `parts` must be positive.
func itemShare(least, itemBytes: u64, parts: u64 = 8)->u64
{
    Swag.assert(itemBytes > 0 and parts > 0)
    return Math.max(least, Math.min(memoryShare(0, parts) / itemBytes, cast(u64, Swag.U32.Max)))
}

// Returns one `parts`th of the memory that the machine has free now, in bytes, and `least` at least.
//
// The free memory is read a few times per second at most, so the call suits a frame or a loop. `parts` must be positive.
func freeMemoryShare(least: u64, parts: u64 = 8)->u64
{
    Swag.assert(parts > 0)
    let now  = Time.monotonicMilliseconds()
    let next = g_NextReadMs.load()

    // One thread reads for all of them.
    if now >= next and g_NextReadMs.compareExchange(next, now + FreeMemoryPeriodMs) == next
    {
        let host = Swag.workPressure()
        g_FreeBytes.store(host.memoryValid ? host.availableBytes : 0)
    }

    return Math.max(g_FreeBytes.load() / parts, least)
}
