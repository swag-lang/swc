#global internal

using Core

// One frame slot of a [[Prism.TargetReadback]]: the buffer its copies go to, and the copy it waits
// for.
struct TargetReadbackSlot
{
    buffer:  BufferHandle
    size:    u64     // Bytes of `buffer`.
    ticket:  SubmitTicket     // The copy of the frame read through the slot.
    width:   u32
    height:  u32
    pending: bool     // Whether a copy waits to be read.
}

// Reads the frames drawn into a target back without waiting for the GPU.
//
// [[Prism.TargetReadback.begin]] copies the target into a readback buffer of the next frame slot
// and returns at once, so the next frame records while the GPU still runs the one before.
// [[Prism.TargetReadback.isReady]] checks the ticket without waiting. The completed slot may
// then be read or discarded. Every call uses the device, from the thread that uses it.
#[Swag.NoCopy]
struct TargetReadback
{
    slots: [TargetReadback.Slots] TargetReadbackSlot
    next:  u32     // Slot the next copy takes.
}

impl TargetReadback
{
    // Frames read back at the same time.
    const Slots = 2_u32

    // Copies color image zero of `target`, an RGBA8 target, into the buffer of the next slot after
    // the work submitted before, and returns that slot. The slot must have been read since its
    // last copy.
    mtd begin(device: IDevice, target: TargetHandle)->u32 fail
    {
        let desc = try device.targetDesc(target)
        if desc.format != .Rgba8 and desc.format != .Rgba8Srgb
        {
            fail Errors.BadParameterError{"a target is read back without waiting only in an RGBA8 format"}
        }

        let index = .next
        let slot  = ref .slots[index]
        Swag.assert(not slot.pending, "a readback slot is copied into before its last copy was read")

        // A buffer that grows is replaced: its last copy has been read, so no work still uses it.
        let bytes = cast(u64, desc.width) * desc.height * 4
        if slot.size < bytes
        {
            device.destroyBuffer(slot.buffer)
            slot.buffer = {}
            slot.size   = 0
            slot.buffer = try device.createBuffer(BufferDesc{size: bytes, memory: .Readback}, [])
            slot.size   = bytes
        }

        slot.ticket  = try device.copyTargetToBuffer(target, slot.buffer, 0)
        slot.width   = desc.width
        slot.height  = desc.height
        slot.pending = true
        .next        = (index + 1) % Slots
        return index
    }

    // Reports whether the copy of `slot` waits to be read.
    mtd const isPending(slot: u32)->bool => .slots[slot].pending

    // Checks whether the copy of `slot` is ready to read, propagating errors from Vulkan.
    mtd const isReady(device: IDevice, slot: u32)->bool fail
    {
        let ticket = .slots[slot].ticket
        if device is VulkanDevice as vulkan
        {
            return try vulkan.waitQueueFor(vulkan.kindQueue[cast(u32, ticket.queue)], ticket.value, 0)
        }

        return device.isComplete(ticket)
    }

    // Frees a completed copy slot without reading its pixels.
    mtd skip(slot: u32)
    {
        .slots[slot].pending = false
    }

    // Reads a completed copy and releases its slot.
    mtd read(device: IDevice, slot: u32)->Pixel.Image fail
    {
        let read = ref .slots[slot]
        Swag.assert(read.pending, "a readback slot is read without a copy")
        .skip(slot)

        let bytes = cast(u64, read.width) * read.height * 4
        try device.invalidateBuffer(read.buffer, 0, bytes)
        let mapped = try device.mapBuffer(read.buffer)

        // The rows come bottom row first, as a Pixel.Image stores them.
        var result = Pixel.Image.create(cast(s32, read.width), cast(s32, read.height), .RGBA8)
        Memory.copy(result.pixels.storage(), mapped.buffer, bytes)
        return result
    }

    // Forgets the copies that wait to be read, and releases the buffers.
    mtd release(device: IDevice)
    {
        for ref slot in .slots
        {
            device.destroyBuffer(slot.buffer)
            deref slot = {}
        }

        .next = 0
    }
}

// Waits only on the graphics timeline. Buffer mapping, error reporting and slot
// retirement remain with the device owner.
#[Swag.NoCopy]
struct ViewFrameNotifier
{
    const Slots = TargetReadback.Slots + View.SharedFrameSlots

    thread:   Threading.Thread
    wake:     Sync.Event
    device:   maybe *VulkanDevice
    view:     maybe *View
    tickets:  [Slots] u64     // Atomic. Last copy or transfer submitted for each slot.
    signaled: u64             // Atomic. Largest ticket that has woken the view.
    failure:  Vulkan.VkResult
    failed:   Swag.AtomicFlag     // Publishes the native error from the wait.
}

impl ViewFrameNotifier
{
    mtd start(view: *View, device: *VulkanDevice) fail
    {
        if .device
        {
            return
        }

        .wake.init()
        defer #fail .wake.release()
        .view   = view
        .device = device
        defer #fail .device = null
        try .thread.init(ref notifyFrames, me)
        try .thread.start()
    }

    mtd close()
    {
        if .device
        {
            .thread.safeForceEnd()
            .wake.signal()
            .thread.wait()
        }
    }

    mtd watch(slot: u32, ticket: SubmitTicket)
    {
        if .device
        {
            Swag.assert(ticket.queue == .Graphics, "view output uses the graphics queue")
            Swag.atomicStore(ref .tickets[slot], ticket.value)
            .wake.signal()
        }
    }

    mtd status()->Vulkan.VkResult => .failed.isRaised() ? .failure : .VK_SUCCESS
}

private func notifyFrames(thread: *const Threading.Thread)
{
    discard Swag.setCurrentThreadName("Prism Presentation")
    let notifier = cast(*ViewFrameNotifier, unwrap thread.userParam)
    let view     = unwrap notifier.view
    let device   = unwrap notifier.device
    var signaled = 0_u64
    while not thread.requestEnd.isRaised()
    {
        var next = Swag.U64.Max
        for index in ViewFrameNotifier.Slots
        {
            let ticket = Swag.atomicLoad(ref notifier.tickets[index])
            if ticket > signaled
            {
                next = Math.min(next, ticket)
            }
        }

        if next == Swag.U64.Max
        {
            notifier.wake.wait()
            continue
        }

        let status = device.waitFrameSignal(next)
        if status != .VK_TIMEOUT
        {
            if status != .VK_SUCCESS
            {
                notifier.failure = status
                notifier.failed.raise()
            }

            signaled = next
            Swag.atomicStore(ref notifier.signaled, signaled)
            view.wake.signal()
            if status != .VK_SUCCESS
            {
                return
            }
        }
    }
}
