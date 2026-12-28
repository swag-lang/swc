#global #[Swag.StrictSafety]

internal struct ImageCopyJoin
{
    x, y: s32
}

// Two immutable image batches that share one input and rejoin in one Copy output.
// The graph owns its steps and borrows the source only while it runs.
#[Swag.Opaque]
public struct ImageGraph
{
    base, overlay: ImageBatch
    join: ImageCopyJoin
}

public impl ImageGraph
{
    // Creates a graph that runs both batches on the same input, then copies the
    // overlay onto the base. The position and clipping match [[Pixel.Image.mixed]].
    // Later edits to either original batch do not affect the graph.
    func copy(base, overlay: ImageBatch, x = 0, y = 0)->ImageGraph
        where result from nothing
    {
        return {base: base, overlay: overlay, join: {x, y}}
    }

    // Evaluates both branches and the join using one placement. The result has
    // independent pixels and retains metadata from the source image.
    //
    // Auto defaults to Cpu and may retry there after a failed profiled GPU run.
    // Gpu uses one shared input upload and reads back only the final image.
    // Both branches must support the requested placement. Branch precision
    // follows [[Pixel.ImageBatch.run]]. The final Copy join is byte-exact.
    mtd const run(source: *const Image, placement = Swag.ComputePlacement.Auto,
                  device: maybe *Gpu.VulkanDevice = null, profile: maybe *const Swag.ComputeProfile = null,
                  trace: maybe *ImageBatchTrace = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
        where ends trace
        where result from nothing
    {
        var result = try .base.evaluatePair(source, ref .overlay, placement, device, profile, trace, ref .join)
        return {#move result.first, result.placement}
    }
}

internal impl ImageGraph
{
    mtd const runOnComputeDevice(source: *const Image, device: Gpu.IDevice,
                                 trace: maybe *ImageBatchTrace = null)->Image fail
        where ends trace
    {
        var result = try .base.evaluatePairOnComputeDevice(source, ref .overlay, device, trace, ref .join)
        return #move result.first
    }
}
