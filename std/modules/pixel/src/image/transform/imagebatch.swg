#global #[Swag.StrictSafety]

using Core

private enum ImageBatchOperation
{
    Crop
    Resize
    Gamma
    Contrast
    Invert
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
    colorTable: [256] u8
    hasColor:   bool
    work:       Swag.ComputeWork
}

// Placement and work observed during a completed image batch.
public struct ImageBatchTrace
{
    public readonly
    {
        requested:          Swag.ComputePlacement
        decision:           Swag.ComputeDecision
        deviceName:         String
        fallbackError:      Swag.Error
        uploadBytes:        u64
        readbackBytes:      u64
        dispatches:         u64
        barriers:           u64
        submissions:        u64
        waits:              u64
        pipelinesCreated:   u64
        pipelineReuses:     u64
        deviceMemoryBytes:  u64     // Live device heap usage immediately before submit, including borrowed allocations.
    }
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

    // Appends contrast adjustment as in [[Pixel.Image.contrast]].
    mtd contrast(factor: f32)
        where ends .steps
    {
        .steps.add({operation: .Contrast, level: factor})
    }

    // Appends color inversion with unchanged alpha.
    mtd invert()
        where ends .steps
    {
        .steps.add({operation: .Invert})
    }

    // Removes every step from the batch.
    mtd clear()
        where ends .steps
    {
        .steps.clear()
    }

    // Runs the sequence and returns an owned image and the placement that ran it.
    //
    // Auto uses native execution unless a supplied profile predicts a faster GPU run. Work
    // units for the profile are visited pixels. Gpu requires a compatible hardware
    // device. Crop and nearest resize accept packed images. GPU color adjustments require
    // straight RGBA8 or BGRA8.
    // The input is borrowed for this call and keeps its original pixels and metadata.
    // A supplied device is borrowed. Otherwise Gpu opens a device for the call.
    mtd const run(source: *const Image, placement = Swag.ComputePlacement.Auto,
                  device: maybe *Gpu.VulkanDevice = null, profile: maybe *const Swag.ComputeProfile = null,
                  trace: maybe *ImageBatchTrace = null)->{image: Image, placement: Swag.ComputePlacement} fail
        where waits
        where ends trace
    {
        var result = try .evaluate(source, placement, device, null, profile, trace)
        return {#move result.image, result.placement}
    }

    // Runs the sequence and counts the final image using the same placement.
    //
    // Histogram regions are relative to the final image. Gpu histograms require straight RGBA8
    // or BGRA8. The GPU sequence keeps intermediate
    // pixels resident and publishes both results after the final readback. Cancellation of a
    // GPU histogram returns an error. A native histogram can return a partial count.
    mtd const runWithHistogram(source: *const Image, options: ImageHistogramOptions = {}, placement = Swag.ComputePlacement.Auto,
                               device: maybe *Gpu.VulkanDevice = null, profile: maybe *const Swag.ComputeProfile = null,
                               trace: maybe *ImageBatchTrace = null)->{image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement} fail
        where waits
        where ends trace
    {
        return try .evaluate(source, placement, device, ref options, profile, trace)
    }
}

impl ImageBatch
{
    private mtd const evaluate(source: *const Image, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice,
                               options: maybe *const ImageHistogramOptions, profile: maybe *const Swag.ComputeProfile,
                               trace: maybe *ImageBatchTrace)->{image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement} fail
        where waits
    {
        if placement == .Gpu
        {
            let decision = Swag.chooseCompute(placement, {})
            return try .evaluateHardware(source, device, options, placement, decision, trace)
        }

        let plan = try .preflight(source, false, options != null, placement == .Auto and profile != null)
        var work = plan.work
        work.deviceOpen = device != null
        if work.gpuLegal and device
        {
            work.gpuLegal = device.hasHardwareCompute()
        }
        var decision = Swag.chooseCompute(placement, work, profile)
        var hardwareError: Swag.Error
        if decision.placement == .Gpu
        {
            var accelerated = #move catch .evaluateHardware(source, device, options, placement, decision, trace) into hardwareError orelse {Image{}, ImageHistogram{}, Swag.ComputePlacement.Cpu}
            if hardwareError.isEmpty()
            {
                return #move accelerated
            }
            if Swag.isCancelled()
            {
                try hardwareError.raise()
            }

            // The input was borrowed read-only and the GPU did not publish its output.
            decision.placement = .Cpu
            decision.reason = .GpuFailed
        }

        var image = deref source
        for step in .steps
        {
            switch step.operation
            {
            case .Crop:   image.crop(step.x, step.y, step.width, step.height)
            case .Resize: image.resize(step.width, step.height, step.mode)
            case .Gamma:    image.gamma(step.level)
            case .Contrast: image.contrast(step.level)
            case .Invert:   image.invert()
            }
        }

        var histogram: ImageHistogram
        if let settings = options
        {
            histogram = image.histogram(deref settings)
        }
        if let report = trace
        {
            deref report = {requested: placement, decision: decision, fallbackError: #move hardwareError}
        }
        return {#move image, #move histogram, .Cpu}
    }

    private mtd const evaluateHardware(source: *const Image, device: maybe *Gpu.VulkanDevice,
                                       options: maybe *const ImageHistogramOptions, requested: Swag.ComputePlacement,
                                       decision: Swag.ComputeDecision, trace: maybe *ImageBatchTrace)->{image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement} fail
        where waits
    {
        let plan = try .preflight(source, true, options != null)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image processing batch needs a hardware compute device"}
            }
            return try executeImageBatchPlan(ref plan, source, borrowed, options, requested, decision, trace)
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return try executeImageBatchPlan(ref plan, source, owned, options, requested, decision, trace)
    }

    internal mtd const evaluateOnComputeDevice(source: *const Image, device: Gpu.IDevice,
                                               options: maybe *const ImageHistogramOptions = null,
                                               trace: maybe *ImageBatchTrace = null)->{image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement} fail
        where ends trace
    {
        let plan = try .preflight(source, true, options != null)
        return try executeImageBatchPlan(ref plan, source, device, options, trace: trace)
    }

    private mtd const preflight(source: *const Image, gpu, histogram: bool, estimate = false)->ImageBatchPlan fail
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
        var hasColor = false
        var hasMap = false
        var work: Swag.ComputeWork
        var slots: ImageMapSlots
        let inputBytes = source.byteCount
        if estimate and inputBytes <= ImageMapStorageBytes
        {
            work.gpuLegal = true
            work.uploadBytes = (inputBytes + 3) & ~3_u64
            slots.setInput(inputBytes)
        }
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

            case .Gamma, .Contrast, .Invert:
                hasColor = true
                if not Math.isFinite(step.level)
                {
                    fail ImageProcessingError{Errors.mkString(Format.toString("Image batch color step % needs a finite level", index + 1))}
                }
                if gpu
                {
                    let table = batchColorTable(step)
                    if plan.hasColor
                    {
                        for i in plan.colorTable.count
                        {
                            plan.colorTable[i] = table[plan.colorTable[i]]
                        }
                    }
                    else
                    {
                        plan.colorTable = table
                        plan.hasColor   = true
                    }
                }
            }

            if estimate and work.gpuLegal
            {
                let pixels = cast(u64, width) * cast(u64, height)
                if pixels > ImageMapStorageBytes / source.bytesPerPixel or
                   (step.operation == .Resize and step.mode != .Nearest)
                {
                    work.gpuLegal = false
                    continue
                }
                work.nativeUnits += pixels
                if step.operation == .Crop or step.operation == .Resize
                {
                    hasMap = true
                    work.gpuUnits += pixels
                    slots.addOutput(pixels * source.bytesPerPixel)
                }
            }
        }

        if gpu and (plan.hasColor or histogram)
        {
            try source.checkStraightByteColorFormat()
            if width > 8 * 65535 or height > 8 * 65535
            {
                fail ImageProcessingError{"Image batch color processing exceeds the compute extent"}
            }
        }

        if estimate and work.gpuLegal
        {
            let pixels = cast(u64, width) * cast(u64, height)
            work.downloadBytes = (pixels * source.bytesPerPixel + 3) & ~3_u64
            if hasColor or histogram
            {
                work.gpuLegal = (source.pixelFormat == .RGBA8 or source.pixelFormat == .BGRA8) and
                                source.alphaMode == .Straight and width <= 8 * 65535 and height <= 8 * 65535
            }
            if hasColor
            {
                work.gpuUnits += pixels
                work.uploadBytes += 256
                work.pipelineMisses += 1
            }
            if histogram
            {
                work.nativeUnits += pixels
                work.gpuUnits += pixels
                work.uploadBytes += #sizeof([ByteHistogramCounterCount] u32) + #sizeof(#decltype(byteLumaTies()))
                work.downloadBytes += #sizeof([ByteHistogramCounterCount] u32)
                work.pipelineMisses += 1
            }
            if hasMap
            {
                work.pipelineMisses += 1
            }
            work.deviceBytes = slots.totalBytes() + work.uploadBytes - ((inputBytes + 3) & ~3_u64) + work.downloadBytes
            plan.work = work
        }

        // Every spatial GPU step selects one input pixel. A byte lookup can move after
        // these steps while preserving the ordered, quantized output of each color operation.
        return #move plan
    }
}

private func batchColorTable(step: ImageBatchStep)->[256] u8
{
    switch step.operation
    {
    case .Gamma: return imageGammaColorTable(step.level)
    case .Contrast: return imageContrastColorTable(step.level)
    case .Invert:
        var table: #returntype
        for i in table.count
        {
            table[i] = cast(u8, 255 - i)
        }
        return table
    default: unreachable
    }
}

private func executeImageBatchPlan(plan: *const ImageBatchPlan, source: *const Image, device: Gpu.IDevice,
                                   options: maybe *const ImageHistogramOptions, requested = Swag.ComputePlacement.Gpu,
                                   decision = Swag.ComputeDecision{.Gpu, .RequestedGpu},
                                   trace: maybe *ImageBatchTrace = null)->{image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement} fail
{
    var result: ImageBatchReadback
    if plan.hasColor
    {
        let table = plan.colorTable
        result = try source.rearrangedBatchGpu(plan.maps.toSlice(), device, ref table, options, trace != null)
    }
    else
    {
        result = try source.rearrangedBatchGpu(plan.maps.toSlice(), device, null, options, trace != null)
    }
    if let report = trace
    {
        deref report = {requested: requested, decision: decision, deviceName: String.from(device.features().name),
                        uploadBytes: result.uploadedImageBytes + result.uploadedTableBytes + result.uploadedHistogramStateBytes,
                        readbackBytes: result.downloadedBytes + result.downloadedHistogramBytes,
                        dispatches: result.computeStats.recordedDispatches, barriers: result.barriers,
                        submissions: 1, waits: 1, pipelinesCreated: result.computeStats.pipelinesCreated,
                        pipelineReuses: result.computeStats.pipelineReuses, deviceMemoryBytes: result.deviceMemoryBytes}
    }
    result.image.metadata = source.metadata
    return {#move result.image, #move result.histogram, .Gpu}
}
