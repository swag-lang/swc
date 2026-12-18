#global internal

using Core

impl ImageStreaming
{
    // Leave time in the streaming budget for the loader, geometry and the traced scene. Test
    // both limits between operations since a Vulkan call already in progress cannot be paused.
    const ImageAdmissionMicros  = 800_u64
    const ImageHeadersPerFrame  = 32_u32
    const ImageRequestsPerFrame = 48_u32
    const ImageUpdateMicros = 1_000_u64
    const ImageUpdatesPerFrame = 24_u32

    mtd const canUpdateImages()->bool
    {
        return not .uploads.device or (.updates < ImageUpdatesPerFrame and .updateMicros < ImageUpdateMicros)
    }

    mtd cancelPreparation(image: *StreamedImage)
    {
        if let job = image.preparation
        {
            job.cancelled = true
            image.preparation = null
        }
    }

    // Makes the empty textures for this change available, borrowing no bytes from the loader
    // while the Vulkan worker runs. An earlier set stays bound until the new levels are written.
    mtd prepareReplacement(image: *StreamedImage, first: u32, dropping: bool, desc: TextureDesc,
                           normalZ: bool, replacements: *[2] ImageReplacement)->bool fail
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

        if image.preparingFirst != first or image.preparingFrom != image.resident or image.preparingDrop != dropping
        {
            .cancelPreparation(image)
        }

        image.preparingFrame = .frame
        if let job = image.preparation
        {
            if job.work.isPending()
            {
                return false
            }

            .updates += 1
            defer #fail .cancelPreparation(image)
            if not (try vk.advanceStreamedImage(job))
            {
                return false
            }

            for index in 2 where job.descs[index].width
            {
                (deref replacements)[index].texture = vk.takeStreamedTexture(job, cast(u32, index))
            }

            if job.descs[2].width
            {
                (deref replacements)[1].normalZ.texture = vk.takeStreamedTexture(job, 2)
            }

            .cancelPreparation(image)
            return true
        }

        var descs: [3] TextureDesc
        if image.colorUse
        {
            descs[0] = desc
            descs[0].format = desc.format.srgbVariant()
        }

        if image.dataUse
        {
            descs[1] = desc
        }

        if normalZ
        {
            descs[2] = desc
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
