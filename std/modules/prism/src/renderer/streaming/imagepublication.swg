#global internal

using Core

impl ImageStreaming
{
    // Fixed pacing replays deterministic batches. Interactive pacing measures the actual
    // cost of header reads, level requests and texture publication between operations.
    const ImageHeadersPerFrame  = 32_u32
    const ImageRequestsPerFrame = 48_u32
    const ImageRequestAttemptsPerFrame = 96_u32
    const ImageUpdatesPerFrame  = 24_u32

    mtd const stageMicros()->u64
        => .sliceMicros ? .sliceMicros : cast(u64, RenderSettings.DefaultTargetMs * 1000 * StreamingFrameBudget.GpuFrameShare / 3)

    // Bytes of image levels a frame writes under `budget`. A slow frame writes more, or a scene that draws slowly would also
    // load slowly. A device that copies faster than the budget asks for writes what it can.
    mtd const frameUpload(budget: u64)->u64 => Math.max(cast(u64, cast(f64, budget) * .pace), .copyBytes)

    mtd const canRequestImages()->bool
    {
        return not .uploads.device or (.untimed ?
               .requestsMade < ImageRequestsPerFrame and .requestAttempts < ImageRequestAttemptsPerFrame :
               .requestMicros < .stageMicros())
    }

    mtd const canUpdateImages()->bool
    {
        return not .uploads.device or (.untimed ? .updates < ImageUpdatesPerFrame : .updateMicros < .stageMicros())
    }

    mtd cancelPreparation(image: *StreamedImage)
        where me keeps image
        where ends any ImagePlanner.cancelled
    {
        if let job = image.preparation
        {
            if let planner = .planner where planner.planning
            {
                planner.cancelled.add(job)
            }
            else
            {
                job.cancel()
            }

            image.preparation = null
        }
    }

    // Makes the empty textures for this change available, borrowing no bytes from the loader
    // while the Vulkan worker runs. An earlier set stays bound until the new levels are written.
    mtd prepareReplacement(image: *StreamedImage, first: u32, dropping: bool, desc: TextureDesc, normalZ: bool, replacements: *[2] ImageReplacement)->bool fail
    {
        let vk = .uploads.device
        if not vk
        {
            return true
        }

        if not .canUpdateImages()
        {
            return false
        }

        if image.preparingFirst != first or
           image.preparingFrom != image.resident or
           image.preparingDrop != dropping
        {
            .cancelPreparation(image)
        }

        image.preparingFrame = .frame
        if let job = image.preparation
        {
            if job.isPending()
            {
                return false
            }

            // Advance native preparation while transfers are busy, but keep completed images
            // in their job until the device thread can record their copies.
            if job.needsViews() and vk.capturesTransfers() and not vk.canQueueStreamTransfer()
            {
                return false
            }

            .updates += 1
            defer #fail .cancelPreparation(image)
            if not (try vk.advanceStreamedImage(job))
            {
                return false
            }

            for index in 2 where job.hasTexture(index)
            {
                (deref replacements)[index].texture = try vk.takeStreamedTexture(job, cast(u32, index))
            }

            if job.hasTexture(2)
            {
                (deref replacements)[1].normalZ.texture = try vk.takeStreamedTexture(job, 2)
            }

            .cancelPreparation(image)
            return true
        }

        var descs: [3] TextureDesc
        if image.colorUse
        {
            descs[0]        = desc
            descs[0].format = desc.format.srgbVariant()
        }

        if image.dataUse
        {
            descs[1] = desc
        }

        if normalZ
        {
            descs[2]        = desc
            descs[2].format = .Bc4
        }

        .updates += 1
        image.preparation    = vk.prepareStreamedImage(descs)
        image.preparingFirst = first
        image.preparingFrom  = image.resident
        image.preparingDrop  = dropping
        return false
    }
}

// Replacement textures stay unpublished while the transfer is recorded or in flight.
struct ImageTransfer
{
    sequence: u64
    from:     u32
    first:    u32
    dropping: bool
    source:   Streaming.Request
    format:   TextureFormat
    textures: [2] ImageReplacement
}

impl ImageTransfer
{
    mtd const serves(image: *const StreamedImage)->bool
    {
        if .from != image.resident
        {
            return false
        }

        if .dropping
        {
            return .first == image.dropTo and .format == image.format and
                   .textures[1].normalZ.texture.isValid() == image.normalZ.texture.isValid()
        }

        if image.stage == .Whole
        {
            return .source == image.whole
        }

        return image.stage == .Levels and .first >= image.target and .first < image.requests.count and
               .source == image.requests[.first]
    }
}

impl Renderer
{
    mtd discardImageTransfer(image: *StreamedImage)
    {
        if image.transfer.sequence
        {
            .releaseImageReplacements(image.transfer.textures)
            image.transfer = {}
        }
    }

    mtd takeImageTransfer(image: *StreamedImage, first: u32, dropping: bool, format: TextureFormat, normalZ: bool,
                          result: *[2] ImageReplacement)->bool fail
    {
        let pending = ref image.transfer
        if not pending.sequence
        {
            return false
        }

        if not pending.serves(image) or pending.first != first or pending.dropping != dropping or
           pending.format != format or pending.textures[1].normalZ.texture.isValid() != normalZ
        {
            .discardImageTransfer(image)
            return false
        }

        let device = try cast(*VulkanDevice, .device)
        if not device.streamDone(pending.sequence)
        {
            return false
        }

        deref result  = pending.textures
        deref pending = {}
        return true
    }

    mtd describeImageReplacements(replacements: *[2] ImageReplacement) fail
    {
        for ref texture in deref replacements where texture.texture.isValid()
        {
            texture.entry = try .device.createTextureDescriptor(texture.texture)
            if texture.normalZ.texture.isValid()
            {
                texture.normalZ.entry = try .device.createTextureDescriptor(texture.normalZ.texture)
            }
        }
    }
}
