using Core, Core.Math

impl GpuPaintRecording
{
    mtd clearCoverage(renderer: *RenderGpu, clip: Gpu.PassRegion) fail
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
