#global public

using Core

private var g_ViewTargetGeneration: u64 = 1

// Identifies one reservation of a slot in the [[Prism.ViewTargetExchange]] that issued it.
struct ViewTargetLease
{
    public readonly
    {
        slot:       u32     // One-based slot. Zero means no slot is available.
        generation: u64     // Changes before the slot is reused.
    }
}

impl ViewTargetLease
{
    mtd const isValid()->bool => .slot != 0
}

// A rendered target borrowed by a presenter on the same graphics device.
struct BorrowedViewFrame
{
    public readonly
    {
        lease:          ViewTargetLease
        target:         Gpu.TargetHandle
        ready:          Gpu.SubmitTicket     // The graphics submission that left its color in `.ShaderRead`.
        serial:         u64     // The request and picking pose that produced this image.
        originRevision: u64     // Coordinate origin revision of the rendered world. Zero when unspecified.
        simulationTick: SimulationTick // Tick published with the rendered world, when supplied.
    }
}

private enum ViewTargetState
{
    Idle
    Recording
    Ready
    Held
    Retired
}

private struct ViewTargetSlot
{
    generation: u64
    state:      ViewTargetState
    frame:      BorrowedViewFrame
    retirement: Gpu.SubmitTicket     // Last graphics submission that can reference this slot.
}

internal struct ViewTargetQueueStatus
{
    offered:           u32
    held:              u32
    skipped:           u64
    lastSkippedSerial: u64
}

// Passes the newest completed same-device target between a view and its presenter.
//
// One device owner allocates, transitions, submits and destroys the actual targets. The view and
// the presenter exchange handles and graphics tickets. Pass a known completed value of that same
// graphics timeline to [[Prism.ViewTargetExchange.reserve]] and [[Prism.ViewTargetExchange.take]].
// Reserve a slot before rendering and retain its target until reclaiming that slot or draining
// the exchange. A presenter can hold a slot across several paints and releases it with its last use.
// None of these methods calls the device or waits for GPU work.
#[Swag.NoCopy]
struct ViewTargetExchange
{
    // One target on screen, the one before until its last paint ends, one that the GPU draws and
    // one that the CPU records.
    const Slots = 4_u32

    lock:              Swag.Mutex
    slots:             [Slots] ViewTargetSlot
    taken:             u64
    skipped:           u64
    lastSkippedSerial: u64
}

impl ViewTargetExchange
{
    // Reserves a target slot or returns an empty lease when the graphics queue or presenter holds them all.
    mtd reserve(graphicsCompleted: u64)->ViewTargetLease
    {
        Sync.scopedLock(ref .lock)
        for ref slot, index in .slots where slot.state == .Idle or (slot.state == .Retired and slot.retirement.value <= graphicsCompleted)
        {
            slot.generation = Atomic.add(ref g_ViewTargetGeneration, 1)
            slot.state      = .Recording
            return {cast(u32, index + 1), slot.generation}
        }

        return {}
    }

    // Makes a rendered slot eligible for presentation when the graphics queue reaches `ready`.
    // A publish overtaken by a newer request can retire once its recording finishes.
    // `originRevision` and `simulationTick` describe the world used by this `serial`.
    mtd publish(lease: ViewTargetLease, target: Gpu.TargetHandle, ready: Gpu.SubmitTicket, serial: u64,
                originRevision = 0_u64, simulationTick: SimulationTick = {})->bool
        => .publishOffer(lease, target, ready, serial, originRevision, simulationTick, null)

    // Writes the host tick of a visible offer, or zero when it is rejected or superseded.
    internal mtd publishOffer(lease: ViewTargetLease, target: Gpu.TargetHandle, ready: Gpu.SubmitTicket, serial, originRevision: u64,
                              simulationTick: SimulationTick, offeredAt: maybe *u64)->bool
    {
        if offeredAt
        {
            deref offeredAt = 0
        }

        if not target.isValid() or ready.queue != .Graphics or not ready.isValid() or not serial
        {
            return false
        }

        Sync.scopedLock(ref .lock)
        let slot = .find(lease, .Recording)
        if not slot
        {
            return false
        }

        slot.frame      = {lease, target, ready, serial, originRevision, simulationTick}
        slot.retirement = ready
        slot.state      = serial > .taken ? .Ready : .Retired
        if slot.state == .Retired
        {
            .recordSkipped(serial)
        }
        else if offeredAt
        {
            deref offeredAt = Time.monotonicTicks()
        }

        return true
    }

    // Retires a recording that will not be published. `lastUse` covers any work already submitted.
    mtd cancel(lease: ViewTargetLease, lastUse: Gpu.SubmitTicket = {})->bool
    {
        if lastUse.isValid() and lastUse.queue != .Graphics
        {
            return false
        }

        Sync.scopedLock(ref .lock)
        let slot = .find(lease, .Recording)
        if not slot
        {
            return false
        }

        slot.retirement = lastUse
        slot.state      = .Retired
        return true
    }

    // Takes the newest completed frame and retires earlier offers that nobody has taken.
    mtd take(graphicsCompleted: u64)->BorrowedViewFrame
    {
        Sync.scopedLock(ref .lock)
        var newest: maybe *ViewTargetSlot
        for ref slot in .slots where slot.state == .Ready and slot.frame.ready.value <= graphicsCompleted
        {
            if not newest or newest.frame.serial < slot.frame.serial
            {
                newest = slot
            }
        }

        if not newest
        {
            return {}
        }

        newest.state = .Held
        .taken       = newest.frame.serial
        for ref slot in .slots where slot.state == .Ready and slot.frame.serial <= .taken
        {
            slot.state = .Retired
            .recordSkipped(slot.frame.serial)
        }

        return newest.frame
    }

    // Counts published offers and leases without polling the GPU.
    internal mtd queueStatus()->ViewTargetQueueStatus
    {
        Sync.scopedLock(ref .lock)
        var result = ViewTargetQueueStatus{skipped: .skipped, lastSkippedSerial: .lastSkippedSerial}
        for ref slot in .slots
        {
            if slot.state == .Ready
            {
                result.offered += 1
            }
            else if slot.state == .Held
            {
                result.held += 1
            }
        }

        return result
    }

    private mtd recordSkipped(serial: u64)
    {
        .skipped += 1
        .lastSkippedSerial = Math.max(.lastSkippedSerial, serial)
    }

    // Returns a taken frame after its last sampling submission, or with an empty ticket when unused.
    mtd release(lease: ViewTargetLease, lastUse: Gpu.SubmitTicket = {})->bool
    {
        if lastUse.isValid() and lastUse.queue != .Graphics
        {
            return false
        }

        Sync.scopedLock(ref .lock)
        let slot = .find(lease, .Held)
        if not slot or (lastUse.isValid() and
                          (not lastUse.sameDevice(slot.frame.ready) or lastUse.value < slot.frame.ready.value))
        {
            return false
        }

        slot.retirement = lastUse.isValid() ? lastUse : slot.frame.ready
        slot.state      = .Retired
        return true
    }

    // Drops unclaimed frames when the owner stops accepting requests.
    mtd discardReady()
    {
        Sync.scopedLock(ref .lock)
        for ref slot in .slots where slot.state == .Ready
        {
            slot.state = .Retired
        }
    }

    // Checks whether the device owner may destroy every target after stopping both endpoints.
    mtd isDrained(graphicsCompleted: u64)->bool
    {
        Sync.scopedLock(ref .lock)
        for slot in .slots where slot.state != .Idle and (slot.state != .Retired or slot.retirement.value > graphicsCompleted)
        {
            return false
        }

        return true
    }

    // Gets the last slot retirement ticket, once the presenter has returned all frames.
    internal mtd drainTicket()->struct {ready: bool, ticket: Gpu.SubmitTicket}
    {
        Sync.scopedLock(ref .lock)
        var ticket: Gpu.SubmitTicket
        for slot in .slots
        {
            if slot.state != .Idle and slot.state != .Retired
            {
                return {false, {}}
            }

            if slot.retirement.value > ticket.value
            {
                ticket = slot.retirement
            }
        }

        return {true, ticket}
    }

    private mtd find(lease: ViewTargetLease, state: ViewTargetState)->maybe *ViewTargetSlot
        where result from me
    {
        if not lease.isValid() or lease.slot > .Slots
        {
            return null
        }

        let slot = ref .slots[lease.slot - 1]
        return slot.state == state and slot.generation == lease.generation ? slot : null
    }
}
