#global internal
#global namespace Streaming

using Core

const SwagVirtualTextureSampling = #run kept(String.join(
    swagFile("virtualtexturefeedback.swg", #include("shaders/virtualtexturefeedback.swg")),
    swagFile("virtualtexture.swg", #include("shaders/virtualtexture.swg"))))

struct VirtualTextureDemand
{
    page:        u32
    hits:        u32
    partition:   u32
}

struct VirtualTextureFeedbackBatch
{
    pages:   Array!{VirtualTextureDemand}
    dropped: [2] u64
}

struct VirtualTextureFeedbackSlot
{
    output:      BufferHandle
    readback:    BufferHandle
    descriptor:  Descriptor
    tickets:     [3] SubmitTicket
    viewEpoch:   u64
    packEpoch:   u64
    captured:    bool
    published:   bool
}

impl VirtualTextureFeedbackSlot
{
    const Bytes = cast(u64, Shading.VirtualFeedbackWords) * #sizeof(u32)

    mtd capture(device: IDevice, viewEpoch, packEpoch: u64) fail
    {
        Swag.assert(not .captured)
        var empty: [Shading.VirtualFeedbackWords] u32

        if not .output.isValid()
        {
            let buffer = try device.createBuffer({size: Bytes, usage: .Storage | .CopySource}, cast([..] const u8, empty))
            defer #fail device.destroyBuffer(buffer)
            let readback = try device.createBuffer({size: Bytes, usage: .CopyDest, memory: .Readback}, [])
            defer #fail device.destroyBuffer(readback)
            let descriptor = try device.createBufferDescriptor(buffer, 0, Bytes)
            .output     = buffer
            .readback   = readback
            .descriptor = descriptor
        }
        else
        {
            try device.writeBuffer(.output, 0, cast([..] const u8, empty))
        }

        .viewEpoch = viewEpoch
        .packEpoch = packEpoch
        .captured  = true
    }

    mtd submit(tickets: [..] const SubmitTicket, published: bool)
    {
        Swag.assert(.captured)
        for ticket in tickets
        {
            .tickets[cast(u32, ticket.queue)] = ticket
        }

        .published = published
    }

    // Retires all queue users of the slot before considering its generation or reading bytes.
    mtd poll(device: IDevice, viewEpoch, packEpoch: u64, batch: *VirtualTextureFeedbackBatch) fail
    {
        if not .captured
        {
            return
        }

        for ticket in .tickets where not device.isComplete(ticket)
        {
            return
        }

        defer .clearCapture()
        if not .published or .viewEpoch != viewEpoch or .packEpoch != packEpoch
        {
            return
        }

        try device.invalidateBuffer(.readback, 0, Bytes)
        let bytes = try device.mapBuffer(.readback)
        let words = Swag.makeSlice(cast([*] const u32, bytes.buffer), Shading.VirtualFeedbackWords)
        for partition in 2_u32
        {
            let base = partition * Shading.VirtualFeedbackPartitionWords
            batch.dropped[partition] += words[base]
            for i in Shading.VirtualFeedbackCapacity
            {
                let key = base + 1 + i * 2
                if words[key] and words[key + 1]
                {
                    batch.pages.add({words[key], words[key + 1], partition})
                }
            }
        }
    }

    mtd release(device: IDevice)
    {
        for ticket in .tickets
        {
            discard catch device.wait(ticket)
        }

        device.destroyDescriptor(.descriptor)
        device.destroyBuffer(.readback)
        device.destroyBuffer(.output)
        deref me = {}
    }

    private mtd clearCapture()
    {
        for ref ticket in .tickets
        {
            deref ticket = {}
        }

        .published = false
        .captured  = false
    }
}

// One ring belongs to one camera. A busy view drops its newest capture rather than stalling.
struct VirtualTextureFeedback
{
    slots: [3] VirtualTextureFeedbackSlot
    epoch: u64
    view: StreamingDemandView
}

impl VirtualTextureFeedback
{
    mtd reset()
    {
        .epoch += 1
        .view = {}
    }

    mtd observe(view: StreamingDemandView)
    {
        if .view.width and not view.matches(ref .view)
        {
            .reset()
        }

        .view = view
    }

    mtd release(device: IDevice)
    {
        .reset()
        for ref slot in .slots
        {
            slot.release(device)
        }
    }

    mtd capture(device: IDevice, packEpoch: u64)->maybe *VirtualTextureFeedbackSlot fail
        where result from me
    {
        for ref slot in .slots where not slot.captured
        {
            try slot.capture(device, .epoch, packEpoch)
            return slot
        }

        return null
    }

    mtd poll(device: IDevice, packEpoch: u64, batch: *VirtualTextureFeedbackBatch) fail
    {
        for ref slot in .slots
        {
            try slot.poll(device, .epoch, packEpoch, batch)
        }
    }
}

struct VirtualTextureFeedbackCopy
{
    output: GraphResource
    readback: GraphResource
    slot: maybe *VirtualTextureFeedbackSlot
}

impl IRenderPass for VirtualTextureFeedbackCopy
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.copyBuffer(graph.buffer(.output), 0, graph.buffer(.readback), 0, VirtualTextureFeedbackSlot.Bytes)
    }
}
