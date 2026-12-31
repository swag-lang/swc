#global internal

using Core, Swag

// The two textures of a history, kept between frames: one is written each frame, the other holds
// what the previous frame wrote.
struct GraphHistory
{
    name:        String
    descs:       [2] TextureDesc
    textures:    [2] TextureHandle
    descriptors: [2] GraphDescriptors
    states:      [2] GraphState     // State the last frame left each texture in.
    current:     u32                // Texture written this frame; the other holds the previous frame.
    valid:       bool               // Whether the other texture holds what the previous frame wrote.
    lastUsed:    u64                // Frame that last declared the history.
    resources:   [2] u32            // Resources of the current and previous images in this frame, one more than their index.
}

// A texture of a resized history, destroyed once no frame in flight can read it.
struct RetiredTexture
{
    texture:     TextureHandle
    descriptors: GraphDescriptors
    uses:        [3] SubmitTicket
}

// The textures whose contents follow one view, including retired sizes still in flight.
#[Swag.NoCopy]
internal struct RenderGraphHistories
{
    histories: Array!{GraphHistory}
    retired:   Array!{RetiredTexture}
    frame:     u64
    uses:      [3] SubmitTicket     // Last work accepted on each queue for this view.
}

internal impl RenderGraphHistories
{
    mtd reset()
    {
        for ref history in .histories
        {
            history.valid = false
        }
    }

    // A replacement may need memory before the next submission. Poll without waiting.
    mtd collectResized(device: IDevice)
    {
        let before = .retired.count
        var index = 0_u64
        while index < .retired.count
        {
            let retired = ref .retired[index]
            var ready = true
            for ticket in retired.uses where ticket.isValid() and not device.isComplete(ticket)
            {
                ready = false
                break
            }

            if not ready
            {
                index += 1
                continue
            }

            retired.descriptors.release(device)
            device.destroyTexture(retired.texture)
            .retired.removeAt(index)
        }

        if device is VulkanDevice as native where .retired.count < before
        {
            native.collectCompletedResources()
        }
    }

    mtd release(device: IDevice)
    {
        for ref history in .histories
        {
            for i in 2
            {
                history.descriptors[i].release(device)
                device.destroyTexture(history.textures[i])
            }
        }

        for ref retired in .retired
        {
            retired.descriptors.release(device)
            device.destroyTexture(retired.texture)
        }

        .histories.clear()
        .retired.clear()
        .uses = [SubmitTicket{}, SubmitTicket{}, SubmitTicket{}]
    }
}
