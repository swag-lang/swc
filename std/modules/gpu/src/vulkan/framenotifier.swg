#global internal

using Core, Vulkan

// Wakes the owner of a device when work it submitted on the graphics queue completes.
//
// Its thread waits only on the graphics timeline. Buffer mapping, error reporting and slot
// retirement remain with the device owner.
#[Swag.NoCopy]
public struct VulkanFrameNotifier
{
    const MaxSlots = 8_u32

    thread:   Threading.Thread
    wake:     Sync.Event
    device:   maybe *VulkanDevice
    owner:    maybe *Sync.Event     // Signaled when a ticket completes.
    tickets:  [MaxSlots] u64        // Atomic. Last copy or transfer submitted for each slot.
    signaled: u64     // Atomic. Largest ticket that has woken the owner.
    failure:  VkResult
    failed:   Swag.AtomicFlag     // Publishes the native error from the wait.
}

impl VulkanFrameNotifier
{
    // Publishes a native wait failure to the device owner.
    public mtd indicateFailure(status: VkResult)
    {
        .failure = status
        .failed.raise()
    }

    // Returns the last graphics ticket that woke the owner.
    public mtd signaledTicket()->u64 => Swag.atomicLoad(ref .signaled)

    public mtd start(owner: *Sync.Event, device: *VulkanDevice) fail
        where .device keeps device
        where .owner keeps owner
        where ends .thread
    {
        if .device
        {
            return
        }

        .wake.init()
        defer #fail .wake.release()
        .owner  = owner
        .device = device
        defer #fail .device = null
        try .thread.init(ref notifyFrames, me)
        try .thread.start()
    }

    public mtd close()
        where ends .thread
    {
        if .device
        {
            .thread.safeForceEnd()
            .wake.signal()
            .thread.wait()
        }
    }

    public mtd watch(slot: u32, ticket: SubmitTicket)
    {
        if .device
        {
            Swag.assert(ticket.queue == .Graphics, "a frame notifier waits on the graphics queue")
            Swag.atomicStore(ref .tickets[slot], ticket.value)
            .wake.signal()
        }
    }

    // Propagates the error the wait met, if any, and reports a lost device. `operation` names what
    // `ticket` of the graphics queue was waited for.
    public mtd check(operation: string, ticket: u64 = 0) fail
    {
        if .failed.isRaised()
        {
            if let device = .device
            {
                device.observeStatus(.failure, operation, 0, ticket)
            }

            try Vulkan.check(.failure, operation)
        }
    }
}

private func notifyFrames(thread: *const Threading.Thread)
{
    discard Swag.setCurrentThreadName("Prism Presentation")
    let notifier = cast(*VulkanFrameNotifier, unwrap thread.userParam)
    let owner    = unwrap notifier.owner
    let device   = unwrap notifier.device
    var signaled = 0_u64
    while not thread.requestEnd.isRaised()
    {
        var next = Swag.U64.Max
        for index in VulkanFrameNotifier.MaxSlots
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
                notifier.indicateFailure(status)
            }

            signaled = next
            Swag.atomicStore(ref notifier.signaled, signaled)
            owner.signal()
            if status != .VK_SUCCESS
            {
                return
            }
        }
    }
}
