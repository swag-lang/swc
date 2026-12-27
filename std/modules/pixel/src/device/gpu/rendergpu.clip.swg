using Core

struct GpuTargetClip
{
    image:   GpuTexture
    blend:   Gpu.BlendMode
    writing: bool
}

impl GpuPaintRecording
{
    mtd restoreClip(clip: GpuTargetClip)
    {
        if clip.writing
        {
            .maskParent  = .surface
            .surface     = clip.image
            .maskBlend   = clip.blend
            .maskWriting = true
        }
        else
        {
            .clipMask = clip.image
        }
    }

    mtd const savedClip()->GpuTargetClip
    {
        return {.maskWriting ? .surface : .clipMask, .maskBlend, .maskWriting}
    }

    mtd resetMask()
    {
        if .maskWriting
        {
            .switchSurface(.maskParent)
            .maskParent  = {}
            .maskWriting = false
        }

        .clipMask = {}
    }
}

internal impl RenderGpu
{
    mtd retainMask(image: Gpu.TextureHandle, retain: bool)
    {
        for ref entry in .masks where entry.image.handle == image
        {
            entry.retained = retain
            return
        }
    }

    mtd forgetTargetClip(target: u64)
    {
        if let clip = .targetClips.tryFind(target)
        {
            .retainMask(clip.value.image.handle, false)
            .targetClips.remove(target)
        }
    }

    mtd saveTargetClip(target: u64, clip: GpuTargetClip)
    {
        if not clip.image.handle.isValid()
        {
            .forgetTargetClip(target)
            return
        }

        if let existing = .targetClips.tryFind(target)
        {
            if existing.value.image.handle != clip.image.handle
            {
                .retainMask(existing.value.image.handle, false)
                .retainMask(clip.image.handle, true)
            }

            existing.value = clip
        }
        else
        {
            .retainMask(clip.image.handle, true)
            .targetClips.add(target, clip)
        }
    }
}
