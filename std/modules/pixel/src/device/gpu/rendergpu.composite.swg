#global #[Swag.StrictSafety]

using Core, Core.Math

struct GpuBlendScratch
{
    source:   GpuTexture
    backdrop: GpuTexture
    frame:    u64
}

internal impl RenderGpu
{
    mtd blendScratchFor(width, height: s32)->GpuBlendScratch fail
        where ends .blendScratch
    {
        let frame = .frames.frameCount()
        for ref entry in .blendScratch where entry.source.width == width and entry.source.height == height
        {
            entry.frame = frame
            return deref entry
        }

        let source = try .createNativeTexture(width, height, [], true, false, .Rgba8)
        defer #fail .dropNativeTexture(source)
        let backdrop = try .createNativeTexture(width, height, [], true, false, .Rgba8)
        let entry    = GpuBlendScratch{source, backdrop, frame}
        #[Swag.Trusted("The device is borrowed from the caller of 'create' and never lives in the storage of this array")]
        {
            .blendScratch.add(entry)
        }
        return entry
    }

    mtd retireBlendScratch()
        where ends .blendScratch
    {
        let frame = .frames.frameCount()
        for index in reversed(.blendScratch.count)
        {
            let entry = ref .blendScratch[index]
            if frame - entry.frame > .frames.count()
            {
                .dropNativeTexture(entry.source)
                .dropNativeTexture(entry.backdrop)
                #[Swag.Trusted("The device is borrowed from the caller of 'create' and never lives in the storage of this array")]
                {
                    .blendScratch.removeAt(index)
                }
            }
        }
    }
}

impl GpuPaintRecording
{
    mtd drawComposite(renderer: *RenderGpu, painter: *const Painter, batch: TriangleBatch, draw: *GpuPaintDraw, mask: Gpu.ColorWriteMask) fail
        where ends renderer.blendScratch
        where ends .list
    {
        let scratch = try renderer.blendScratchFor(.surface.width, .surface.height)
        if batch.count == 6 and (batch.fullCoverageRect or batch.fullCoverageTexture)
        {
            var rect = deref draw
            rect.clip = .batchScissor(draw.clip, batch)
            try .compositeRegion(renderer, scratch, ref rect, mask)
            return
        }

        // The next triangle reads the previous triangle's result when they overlap.
        for var start = batch.start; start < batch.start + batch.count; start += 3
        {
            let p0     = painter.vertexBuffer[start].pos
            let p1     = painter.vertexBuffer[start + 1].pos
            let p2     = painter.vertexBuffer[start + 2].pos
            let bounds = TriangleBatch{bbMin: {Math.min(p0.x, p1.x, p2.x), Math.min(p0.y, p1.y, p2.y)},
                                       bbMax: {Math.max(p0.x, p1.x, p2.x), Math.max(p0.y, p1.y, p2.y)}}
            var triangle = deref draw
            triangle.first = start
            triangle.count = 3
            triangle.clip  = .batchScissor(draw.clip, bounds)
            try .compositeRegion(renderer, scratch, ref triangle, mask)
        }
    }

    mtd compositeRegion(renderer: *RenderGpu, scratch: GpuBlendScratch, draw: *const GpuPaintDraw, mask: Gpu.ColorWriteMask) fail
        where ends .list
    {
        let clip = draw.clip
        if not clip.width or not clip.height
        {
            return
        }

        let output = .surface
        try .captureBackdrop(renderer, scratch.backdrop, {clip.x, clip.y, clip.width, clip.height})

        .switchSurface(scratch.source)
        .enterPass()
        .setScissor(clip)
        .selectPipeline(try renderer.pipelineFor({.Clear, .Opaque, .All, scratch.source.format}))
        .list.setPushConstants(DeviceShaders.ClearPush{})
        .list.draw(3)
        try .emitDraw(renderer, draw, .Opaque, .All)

        .switchSurface(output)
        .enterPass()
        .setScissor(clip)
        .selectPipeline(try renderer.pipelineFor({.Composite, .Opaque, mask, output.format}))
        .list.setPushConstants(DeviceShaders.CompositePush{
            source: scratch.source.descriptor.index, backdrop: scratch.backdrop.descriptor.index,
            origin: [cast(s32, clip.x), cast(s32, clip.y)], mode: .blend, writeAlpha: mask.has(.Alpha) ? 1 : 0})
        .list.draw(3)
    }
}
