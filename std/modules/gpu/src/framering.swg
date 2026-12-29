#global #[Swag.StrictSafety]
#global public

using Core

// Keeps a bounded number of frames in flight on a device.
//
// The CPU records frame N while the GPU still runs frames N - 1 and before. Each frame takes the
// next of `framesInFlight` slots; per-frame resources, such as a region of an [[Gpu.UploadRing]]
// or a range of timestamp queries, are indexed by that slot. [[Gpu.FrameRing.begin]] waits until
// the GPU has finished the frame that last used the slot, so its resources can be written again,
// and [[Gpu.FrameRing.track]] records the tickets the frame's submissions return.
//
// ```swag
// var frames = Gpu.FrameRing.create(2)
// for
// {
//     let slot = try frames.begin(device)
//     // Write the per-frame resources of `slot`, record, then submit.
//     frames.track(try device.submit(desc))
// }
// ```
struct FrameRing
{
    public readonly tickets:        [MaxFramesInFlight * QueueCount] SubmitTicket     // Last ticket of each queue, by slot.
    framesInFlight: u32
    current:        u32     // Slot of the frame being recorded.
    frames:         u64     // Frames begun.
}

impl FrameRing
{
    // Largest number of frames a ring keeps in flight.
    const MaxFramesInFlight  = 4_u32
    private const QueueCount = 3_u32

    // Returns a ring of `framesInFlight` slots, clamped between one and [[Gpu.FrameRing.MaxFramesInFlight]].
    func create(framesInFlight: u32 = 2)->FrameRing => {framesInFlight: Math.clamp(framesInFlight, 1, MaxFramesInFlight)}

    // Starts a frame on the next slot, once the GPU has finished the frame that last used it, and
    // returns the slot.
    //
    // Fails when the device is lost while waiting.
    mtd begin(device: IDevice)->u32 fail
    {
        .current = cast(u32, .frames % .framesInFlight)
        .frames  += 1
        for queue in QueueCount
        {
            let ticket = ref .tickets[.current * QueueCount + queue]
            try device.wait(deref ticket)
            deref ticket = {}
        }

        return .current
    }

    // Records that the current frame submitted the work of `ticket`.
    mtd track(ticket: SubmitTicket)
    {
        let held = ref .tickets[.current * QueueCount + cast(u32, ticket.queue)]
        if ticket.value > held.value
        {
            deref held = ticket
        }
    }

    // Returns the slot of the frame being recorded.
    mtd const slot()->u32 => .current

    // Returns the number of slots.
    mtd const count()->u32 => .framesInFlight

    // Returns the number of frames begun.
    mtd const frameCount()->u64 => .frames

    // Waits for every frame in flight, as before releasing the resources they use.
    mtd waitIdle(device: IDevice) fail
    {
        for ref ticket in .tickets
        {
            try device.wait(deref ticket)
            deref ticket = {}
        }
    }
}
