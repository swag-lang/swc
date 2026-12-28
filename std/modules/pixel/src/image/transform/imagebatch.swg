#global #[Swag.StrictSafety]

using Core

private enum ImageBatchOperation
{
    Crop
    Resize
    Gamma
}

private struct ImageBatchStep
{
    operation:          ImageBatchOperation
    x, y, width, height: s32
    mode:               Image.ResizeMode
    level:              f32
}

private struct ImageBatchPlan
{
    maps:       Array!{ImagePixelMap}
    gammaTable: [256] u8
    hasGamma:   bool
}

// A reusable sequence of image operations.
//
// The batch owns its steps and borrows images and devices only while it runs.
// A default value is an empty batch. Its result has independent pixel storage.
#[Swag.Opaque]
public struct ImageBatch
{
    steps: Array!{ImageBatchStep}
}

public impl ImageBatch
{
    // Appends a crop in top-left pixel coordinates.
    //
    // The rectangle is clamped against the image produced by the preceding step.
    mtd crop(x, y, width, height: s32)
        where ends .steps
    {
        .steps.add({operation: .Crop, x: x, y: y, width: width, height: height})
    }

    // Appends a resize. A zero width or height preserves the preceding image's aspect ratio.
    mtd resize(width, height: s32, mode = Image.ResizeMode.Nearest)
        where ends .steps
    {
        .steps.add({operation: .Resize, width: width, height: height, mode: mode})
    }

    // Appends gamma correction with the same level interpretation as [[Pixel.Image.gamma]].
    mtd gamma(level: f32 = 2.2)
        where ends .steps
    {
        .steps.add({operation: .Gamma, level: level})
    }

    // Removes every step from the batch.
    mtd clear()
        where ends .steps
    {
        .steps.clear()
    }

    // Runs the sequence and returns an owned image and the placement that ran it.
    //
    // Auto currently uses the native CPU implementation. Gpu requires a compatible hardware
    // device. Crop and nearest resize accept packed images. Batches that contain gamma require
    // straight RGBA8 or BGRA8.
    // The input is borrowed for this call and keeps its original pixels and metadata.
    // A supplied device is borrowed. Otherwise Gpu opens a device for the call.
    mtd const run(source: *const Image, placement = Swag.ComputePlacement.Auto,
                  device: maybe *Gpu.VulkanDevice = null)->{image: Image, placement: Swag.ComputePlacement} fail
        where waits
    {
        var result = try .evaluate(source, placement, device, null)
        return {#move result.image, result.placement}
    }

    // Runs the sequence and counts the final image using the same placement.
    //
    // Histogram regions are relative to the final image. Gpu histograms require straight RGBA8
    // or BGRA8. The GPU sequence keeps intermediate
    // pixels resident and publishes both results after the final readback. Cancellation of a
    // GPU histogram returns an error. A native histogram can return a partial count.
    mtd const runWithHistogram(source: *const Image, options: ImageHistogramOptions = {}, placement = Swag.ComputePlacement.Auto,
                               device: maybe *Gpu.VulkanDevice = null)->{image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement} fail
        where waits
    {
        return try .evaluate(source, placement, device, ref options)
    }
}

impl ImageBatch
{
    private mtd const evaluate(source: *const Image, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice,
                               options: maybe *const ImageHistogramOptions)->{image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement} fail
        where waits
    {
        let plan = try .preflight(source, placement == .Gpu, options != null)
        if placement != .Gpu
        {
            var image = deref source
            for step in .steps
            {
                switch step.operation
                {
                case .Crop:   image.crop(step.x, step.y, step.width, step.height)
                case .Resize: image.resize(step.width, step.height, step.mode)
                case .Gamma:  image.gamma(step.level)
                }
            }

            var histogram: ImageHistogram
            if let settings = options
            {
                histogram = image.histogram(deref settings)
            }
            return {#move image, #move histogram, .Cpu}
        }

        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image processing batch needs a hardware compute device"}
            }
            return try executeImageBatchPlan(ref plan, source, borrowed, options)
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return try executeImageBatchPlan(ref plan, source, owned, options)
    }

    internal mtd const evaluateOnComputeDevice(source: *const Image, device: Gpu.IDevice,
                                               options: maybe *const ImageHistogramOptions = null)->{image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement} fail
    {
        let plan = try .preflight(source, true, options != null)
        return try executeImageBatchPlan(ref plan, source, device, options)
    }

    private mtd const preflight(source: *const Image, gpu, histogram: bool)->ImageBatchPlan fail
    {
        if not source.isValid()
        {
            fail ImageProcessingError{"Image processing batch needs valid packed pixels"}
        }
        if gpu
        {
            try source.checkPixelMapCompute()
        }

        var plan: ImageBatchPlan
        var width  = source.width
        var height = source.height
        for step, index in .steps
        {
            switch step.operation
            {
            case .Crop:
                let bounds = clampedImageCrop(width, height, step.x, step.y, step.width, step.height)
                if bounds.width <= 0 or bounds.height <= 0
                {
                    fail ImageProcessingError{Errors.mkString(Format.toString("Image batch crop % needs a positive clamped extent", index + 1))}
                }
                if gpu
                {
                    let origin = (height - bounds.y - bounds.height) * width + bounds.x
                    plan.maps.add({width: bounds.width, height: bounds.height, origin: origin, rowStep: width})
                }
                width  = bounds.width
                height = bounds.height

            case .Resize:
                if cast(u32, step.mode) > cast(u32, Image.ResizeMode.Area)
                {
                    fail ImageProcessingError{Errors.mkString(Format.toString("Image batch resize % has an unknown filter", index + 1))}
                }
                if gpu
                {
                    if step.mode != .Nearest
                    {
                        fail ImageProcessingError{Errors.mkString(Format.toString("GPU image batch resize % needs nearest sampling", index + 1))}
                    }
                    let map = try nearestPixelMapOf(width, height, source.bytesPerPixel, step.width, step.height)
                    plan.maps.add(map)
                    width  = map.width
                    height = map.height
                }
                else
                {
                    let extent = try imageResizeExtent(width, height, step.width, step.height)
                    let rowBytes = cast(u64, extent.width) * source.bytesPerPixel
                    let usesFloatRows = step.mode != .Nearest and source.pixelFormat.hasAlpha() and source.alphaMode == .Straight
                    if rowBytes > Swag.S32.Max or (usesFloatRows and cast(u64, extent.width) * 16 > Swag.S32.Max)
                    {
                        fail ImageProcessingError{Errors.mkString(Format.toString("Image batch resize % exceeds the supported row size", index + 1))}
                    }
                    width  = extent.width
                    height = extent.height
                }

            case .Gamma:
                if not Math.isFinite(step.level)
                {
                    fail ImageProcessingError{Errors.mkString(Format.toString("Image batch gamma % needs a finite level", index + 1))}
                }
                if gpu
                {
                    let table = imageGammaColorTable(step.level)
                    if plan.hasGamma
                    {
                        for i in plan.gammaTable.count
                        {
                            plan.gammaTable[i] = table[plan.gammaTable[i]]
                        }
                    }
                    else
                    {
                        plan.gammaTable = table
                        plan.hasGamma   = true
                    }
                }
            }
        }

        if gpu and (plan.hasGamma or histogram)
        {
            try source.checkStraightByteColorFormat()
            if width > 8 * 65535 or height > 8 * 65535
            {
                fail ImageProcessingError{"Image batch color processing exceeds the compute extent"}
            }
        }

        // Every spatial GPU step selects one input pixel. A byte lookup can move after
        // these steps while preserving the ordered, quantized output of each gamma call.
        return #move plan
    }
}

private func executeImageBatchPlan(plan: *const ImageBatchPlan, source: *const Image, device: Gpu.IDevice,
                                   options: maybe *const ImageHistogramOptions)->{image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement} fail
{
    var result: ImageBatchReadback
    if plan.hasGamma
    {
        let table = plan.gammaTable
        result = try source.rearrangedBatchGpu(plan.maps.toSlice(), device, ref table, options)
    }
    else
    {
        result = try source.rearrangedBatchGpu(plan.maps.toSlice(), device, null, options)
    }
    result.image.metadata = source.metadata
    return {#move result.image, #move result.histogram, .Gpu}
}
