#global #[Swag.StrictSafety]

using Core, Core.Math

impl GpuPaintRecording
{
    // The solid stroke's second draw zeros the alpha written by its first draw.
    mtd drawStroke(renderer: *RenderGpu, draw: *const GpuPaintDraw, reusable: bool) fail
        where ends .list
    {
        let known = .zeroStrokeAlpha
        let clip  = draw.clip
        let contained = known.width and known.height and clip.x >= known.x and clip.y >= known.y and
                        clip.x + clip.width <= known.x + known.width and clip.y + clip.height <= known.y + known.height
        if not reusable or not contained
        {
            try .clearCoverage(renderer, clip)
        }

        try .emitDraw(renderer, draw, .Maximum, .Alpha)
        try .emitDraw(renderer, draw, .ConsumeAlpha, .All)
        .zeroStrokeAlpha = reusable ? (contained ? known : clip) : Gpu.PassRegion{}
    }

    mtd clearCoverage(renderer: *RenderGpu, clip: Gpu.PassRegion) fail
        where ends .list
    {
        .enterPass()
        .setScissor(clip)
        .selectPipeline(try renderer.pipelineFor({.Clear, .Opaque, .Alpha, .surface.format}))
        .list.setPushConstants(DeviceShaders.ClearPush{})
        .list.draw(3)
    }

    mtd const batchScissor(clip: Gpu.PassRegion, batch: TriangleBatch)->Gpu.PassRegion
    {
        if batch.bbMin.x > batch.bbMax.x or batch.bbMin.y > batch.bbMax.y
        {
            return clip
        }

        let transform = .pathTransform()
        let bounds    = transform.transformBounds({batch.bbMin.x, batch.bbMin.y, batch.bbMax.x - batch.bbMin.x, batch.bbMax.y - batch.bbMin.y})
        let left      = Math.max(Math.floor(bounds.x * .scale), cast(f32, clip.x))
        let top       = Math.max(Math.floor(bounds.y * .scale), cast(f32, clip.y))
        let right     = Math.min(Math.ceil(bounds.right() * .scale), cast(f32, clip.x + clip.width))
        let bottom    = Math.min(Math.ceil(bounds.bottom() * .scale), cast(f32, clip.y + clip.height))
        if right <= left or bottom <= top
        {
            return {}
        }

        return {cast(u32, left), cast(u32, top), cast(u32, right - left), cast(u32, bottom - top)}
    }
}
