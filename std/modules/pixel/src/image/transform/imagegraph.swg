#global #[Swag.StrictSafety]

internal struct ImageGraphJoin
{
    x, y: s32
    mode: Image.MixMode
}

internal impl ImageGraphJoin
{
    // Both branches keep the source format and alpha association.
    mtd const supportsGpu(source: *const Image)->bool
        => .mode == .Copy or source.hasFastByteAdjustment()
}

// Two immutable image branches that share one input and rejoin by compositing their results.
// An optional shared batch runs once before both branches.
// The graph owns its steps and borrows the source only while it runs.
#[Swag.Opaque]
public struct ImageGraph
{
    shared, base, overlay: ImageBatch
    join: ImageGraphJoin
}

public impl ImageGraph
{
    // Creates a graph that runs both batches on the same input, then draws the
    // overlay onto the base. The position and clipping match [[Pixel.Image.mixed]].
    // Later edits to either original batch do not affect the graph.
    func mix(base, overlay: ImageBatch, x = 0, y = 0, mode = Image.MixMode.Copy)->ImageGraph
        where result from nothing
    {
        return mix(ImageBatch{}, base, overlay, x, y, mode)
    }

    // Runs the shared batch once before both branches. Each branch takes that
    // batch's result as its input. The position and clipping match [[Pixel.Image.mixed]].
    // The graph owns all three batches.
    func mix(shared, base, overlay: ImageBatch, x = 0, y = 0, mode = Image.MixMode.Copy)->ImageGraph
        where result from nothing
    {
        return {shared: shared, base: base, overlay: overlay, join: {x, y, mode}}
    }

    // Evaluates the shared batch, both branches and the join using one placement. The result has
    // independent pixels and retains metadata from the source image.
    //
    // Auto defaults to Cpu and may retry there after a failed profiled GPU run.
    // Gpu uploads the input once, keeps the shared result on the device and reads back only the final image.
    // All stages must support the requested placement. Batch precision
    // follows [[Pixel.ImageBatch.run]]. Copy is byte-exact. GPU SourceOver supports straight
    // or premultiplied RGBA8 and BGRA8, with exact alpha and at most one byte of color deviation.
    mtd const run(source: *const Image, placement = Swag.ComputePlacement.Auto,
                  device: maybe *Gpu.VulkanDevice = null, profile: maybe *const Swag.ComputeProfile = null,
                  trace: maybe *ImageBatchTrace = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
        where ends trace
        where result from nothing
    {
        var result = try .base.evaluatePair(source, ref .overlay, placement, device, profile, trace, ref .join, ref .shared)
        return {#move result.first, result.placement}
    }
}

internal impl ImageGraph
{
    mtd const runOnComputeDevice(source: *const Image, device: Gpu.IDevice,
                                 trace: maybe *ImageBatchTrace = null)->Image fail
        where ends trace
    {
        if not .join.supportsGpu(source)
        {
            fail ImageProcessingError{"GPU SourceOver in an image graph requires RGBA8 or BGRA8"}
        }
        var result = try .base.evaluatePairOnComputeDevice(source, ref .overlay, device, trace, ref .join, ref .shared)
        return #move result.first
    }
}
