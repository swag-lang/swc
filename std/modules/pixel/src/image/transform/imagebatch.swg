#global #[Swag.StrictSafety]

using Core

private enum ImageBatchOperation
{
    Crop
    Resize
    Gamma
    Contrast
    Invert
    Convolve
    Grayscale
}

private struct ImageBatchStep
{
    operation:          ImageBatchOperation
    x, y, width, height: s32
    mode:               Image.ResizeMode
    level:              f32
    kernel = Image.Kernel.GaussianBlur3x3Light
}

private struct ImageBatchPlan
{
    passes: Array!{ImageComputePass}
    work:   Swag.ComputeWork
    width, height: s32
}

private struct ImageBatchPairPlan
{
    prefix, first, second: ImageBatchPlan
    branchBytes: u64
    hasPrefix: bool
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
        imageUploads:       u32     // Uploads of source pixel data.
        uploadBytes:        u64
        readbackBytes:      u64
        dispatches:         u64
        barriers:           u64     // Recorded barrier commands.
        copies:             u64     // Recorded device buffer copies.
        submissions:        u64
        waits:              u64
        pipelinesCreated:   u64
        pipelineReuses:     u64
        tileCount:          u32     // Completed readbacks in a tiled run, including before an Auto retry.
        peakTileBufferBytes: u64    // Table plus reusable upload, storage and readback buffer capacities.
        deviceMemoryBytes:  u64     // Peak observed live heap usage before submit, including borrowed allocations.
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

    // Appends grayscale blending as in [[Pixel.Image.grayscale]].
    //
    // The factor is clamped to [0, 1]. Resident GPU batches support straight RGBA8 and BGRA8.
    mtd grayscale(factor: f32 = 1.0)
        where ends .steps
    {
        .steps.add({operation: .Grayscale, level: factor})
    }

    // Appends convolution at the current image size, using [[Pixel.Image.applyKernel]].
    mtd applyKernel(kernel: Image.Kernel)
        where ends .steps
    {
        .steps.add({operation: .Convolve, kernel: kernel})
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
    // device. Crop and nearest resize accept packed images. GPU color adjustments, convolution
    // and weighted resize require straight RGBA8 or BGRA8. Weighted resize needs strict float32 controls.
    // The input is borrowed for this call and keeps its original pixels and metadata.
    // A supplied device is borrowed. Otherwise Gpu opens a device for the call.
    mtd const run(source: *const Image, placement = Swag.ComputePlacement.Auto,
                  device: maybe *Gpu.VulkanDevice = null, profile: maybe *const Swag.ComputeProfile = null,
                  trace: maybe *ImageBatchTrace = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
        where ends trace
    {
        var result = try .evaluate(source, placement, device, null, profile, trace)
        return {#move result.image, result.placement}
    }

    // Runs a batch with a bounded set of GPU buffers. The returned image owns
    // all its pixels. The borrowed source remains unchanged even on failure.
    //
    // Straight RGBA8 and BGRA8 can use GPU tiles for a nonempty sequence of gamma, contrast
    // and invert, or a single predefined convolution. Color maps need at least 268 bytes for
    // their table and reusable buffers. Convolution tiles use full rows and include the edge
    // rows needed by the kernel; they have the same precision as [[Pixel.Image.applyKernel]].
    // The budget covers all tile buffers and excludes host images, pipelines and driver
    // allocations. CPU accepts any ordinary batch. Auto retries the whole batch on a GPU failure.
    mtd const runTiled(source: *const Image, budgetBytes: u64, placement = Swag.ComputePlacement.Auto,
                       device: maybe *Gpu.VulkanDevice = null, profile: maybe *const Swag.ComputeProfile = null,
                       trace: maybe *ImageBatchTrace = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
        where ends trace
    {
        if placement != .Cpu and device
        {
            let backend: Gpu.IDevice = device
            return try .evaluateTiled(source, budgetBytes, placement, backend, profile, trace, device.hasHardwareCompute())
        }

        return try .evaluateTiled(source, budgetBytes, placement, null, profile, trace)
    }

    // Tests can supply a software device and interrupt execution after a
    // readback, while the partially written result is still private.
    internal mtd const evaluateTiled(source: *const Image, budgetBytes: u64, placement: Swag.ComputePlacement,
                                     device: maybe Gpu.IDevice, profile: maybe *const Swag.ComputeProfile = null,
                                     trace: maybe *ImageBatchTrace = null, compatible = true,
                                     progress: maybe func||(u32) fail = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
        where ends trace
    {
        if trace
        {
            deref trace = {}
        }
        discard try .preflight(source, false, false)
        let convolution = .steps.count == 1 and .steps[0].operation == .Convolve
        let kernel = convolution ? .steps[0].kernel : Image.Kernel.Laplacian4
        let layout = convolution ? imageConvolutionTileLayout(source, budgetBytes, kernel, device) :
                     imageTileLayout(source.byteCount, budgetBytes, device)
        var legal = compatible and layout.count != 0 and not .steps.isEmpty() and source.alphaMode == .Straight and
                    (source.pixelFormat == .RGBA8 or source.pixelFormat == .BGRA8)
        if not convolution
        {
            for step in .steps
            {
                if step.operation != .Gamma and step.operation != .Contrast and step.operation != .Invert
                {
                    legal = false
                    break
                }
            }
        }
        if placement == .Gpu and not legal
        {
            fail ImageProcessingError{"Tiled GPU batches need straight RGBA8 or BGRA8, a compatible color map or one convolution, and a budget that fits a tile"}
        }

        var decision = imageTileDecision(placement, profile, source.byteCount, .steps.count, layout, legal, device != null)
        var failure: Swag.Error
        var stats: ImageTileStats
        if decision.placement == .Gpu
        {
            var table: [256] u8
            if not convolution
            {
                for step, i in .steps
                {
                    appendBatchColor(ref table, step, i != 0)
                }
            }
            var image = #move catch executeImageTiles(source, layout, ref table, device, ref stats, trace != null, progress, kernel) into failure orelse Image{}
            if failure.isEmpty()
            {
                if trace
                {
                    deref trace = stats.report(placement, decision)
                }
                return {#move image, .Gpu}
            }
            if placement == .Gpu or Swag.isCancelled()
            {
                try failure.raise()
            }
            decision.placement = .Cpu
            decision.reason = .GpuFailed
        }
        if trace
        {
            deref trace = stats.report(placement, decision, ref failure)
        }
        return {.executeNative(source), .Cpu}
    }

    // Runs two independent batches from one source and returns two owned images.
    //
    // Both branches use the reported placement. Gpu uploads one shared source and reuses up to
    // two writable image buffers. An in-place operation at a branch's start copies the shared
    // source into a writable buffer on the device. Both images are read after one submission
    // and one wait. Empty branches return independent copies of the input.
    //
    // Auto without a profile uses the CPU without opening a device. Auto estimates the two
    // branches together; on a GPU failure it can restart both on the CPU from the original source.
    mtd const runPair(source: *const Image, other: *const ImageBatch, placement = Swag.ComputePlacement.Auto,
                      device: maybe *Gpu.VulkanDevice = null, profile: maybe *const Swag.ComputeProfile = null,
                      trace: maybe *ImageBatchTrace = null)->struct { first: Image, second: Image, placement: Swag.ComputePlacement } fail
        where waits
        where ends trace
    {
        return try .evaluatePair(source, other, placement, device, profile, trace, null)
    }

    // Runs the sequence and counts the final image using the same placement.
    //
    // Histogram regions are relative to the final image. Gpu histograms require straight RGBA8
    // or BGRA8. The GPU sequence keeps intermediate
    // pixels resident and publishes both results after the final readback. Cancellation of a
    // GPU histogram returns an error. A native histogram can return a partial count.
    mtd const runWithHistogram(source: *const Image, options: ImageHistogramOptions = {}, placement = Swag.ComputePlacement.Auto,
                               device: maybe *Gpu.VulkanDevice = null, profile: maybe *const Swag.ComputeProfile = null,
                               trace: maybe *ImageBatchTrace = null)->struct { image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement } fail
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
                               trace: maybe *ImageBatchTrace)->struct { image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement } fail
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

        var image = .executeNative(source)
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

    private mtd const executeNative(source: *const Image)->Image
    {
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
            case .Grayscale: image.grayscale(step.level)
            case .Convolve: image.applyKernel(step.kernel)
            }
        }

        return #move image
    }

    internal mtd const evaluatePair(source: *const Image, other: *const ImageBatch, placement: Swag.ComputePlacement,
                                    device: maybe *Gpu.VulkanDevice, profile: maybe *const Swag.ComputeProfile,
                                    trace: maybe *ImageBatchTrace, join: maybe *const ImageGraphJoin,
                                    shared: maybe *const ImageBatch = null)
        ->struct { first: Image, second: Image, placement: Swag.ComputePlacement } fail
        where waits
        where ends trace
    {
        if let report = trace
        {
            deref report = {}
        }
        var gpuJoin = true
        if let composition = join
        {
            if composition.mode == .SourceOver and not source.pixelFormat.hasAlpha()
            {
                fail ImageProcessingError{"SourceOver in an image graph needs an input with alpha"}
            }
            gpuJoin = composition.supportsGpu(source)
        }
        if placement == .Gpu
        {
            if not gpuJoin
            {
                fail ImageProcessingError{"GPU SourceOver in an image graph requires RGBA8 or BGRA8"}
            }
            let decision = Swag.chooseCompute(placement, {})
            return try .evaluatePairHardware(source, other, device, placement, decision, trace, join, shared)
        }

        let estimate = placement == .Auto and profile != null
        let plan = try .preflightPair(source, other, shared, false, estimate)
        var work = pairedImageWork(ref plan, source.bytesPerPixel, device, join != null)
        work.gpuLegal = work.gpuLegal and gpuJoin
        var decision = Swag.chooseCompute(placement, work, profile)
        var hardwareError: Swag.Error
        if decision.placement == .Gpu
        {
            var accelerated = #move catch .evaluatePairHardware(source, other, device, placement, decision, trace, join, shared) into hardwareError orelse
                {Image{}, Image{}, Swag.ComputePlacement.Cpu}
            if hardwareError.isEmpty()
            {
                return #move accelerated
            }
            if Swag.isCancelled()
            {
                try hardwareError.raise()
            }
            decision.placement = .Cpu
            decision.reason = .GpuFailed
        }

        var sharedImage: Image
        var branchInput = source
        if plan.hasPrefix
        {
            sharedImage = #move (unwrap shared).executeNative(source)
            branchInput = ref sharedImage
        }
        var left = .executeNative(branchInput)
        var right = other.executeNative(branchInput)
        if let report = trace
        {
            deref report = {requested: placement, decision: decision, fallbackError: #move hardwareError}
        }
        if let composition = join
        {
            return {left.mixed(right, composition.x, composition.y, composition.mode), Image{}, .Cpu}
        }

        return {#move left, #move right, .Cpu}
    }

    private mtd const evaluatePairHardware(source: *const Image, other: *const ImageBatch, device: maybe *Gpu.VulkanDevice,
                                           requested: Swag.ComputePlacement, decision: Swag.ComputeDecision,
                                           trace: maybe *ImageBatchTrace, join: maybe *const ImageGraphJoin,
                                           shared: maybe *const ImageBatch)
        ->struct { first: Image, second: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        let plan = try .preflightPair(source, other, shared, true)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image processing batch needs a hardware compute device"}
            }
            return try executeImageBatchPairPlans(ref plan, source, borrowed, requested, decision, trace, join)
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return try executeImageBatchPairPlans(ref plan, source, owned, requested, decision, trace, join)
    }

    internal mtd const evaluatePairOnComputeDevice(source: *const Image, other: *const ImageBatch, device: Gpu.IDevice,
                                                    trace: maybe *ImageBatchTrace = null, join: maybe *const ImageGraphJoin = null,
                                                    shared: maybe *const ImageBatch = null)
        ->struct { first: Image, second: Image, placement: Swag.ComputePlacement } fail
        where ends trace
    {
        let plan = try .preflightPair(source, other, shared, true)
        return try executeImageBatchPairPlans(ref plan, source, device, trace: trace, join: join)
    }

    private mtd const evaluateHardware(source: *const Image, device: maybe *Gpu.VulkanDevice,
                                       options: maybe *const ImageHistogramOptions, requested: Swag.ComputePlacement,
                                       decision: Swag.ComputeDecision, trace: maybe *ImageBatchTrace)->struct { image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement } fail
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
                                               trace: maybe *ImageBatchTrace = null)->struct { image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement } fail
        where ends trace
    {
        let plan = try .preflight(source, true, options != null)
        return try executeImageBatchPlan(ref plan, source, device, options, trace: trace)
    }

    private mtd const preflightPair(source: *const Image, other: *const ImageBatch, shared: maybe *const ImageBatch,
                                     gpu: bool, estimate = false)->ImageBatchPairPlan fail
    {
        try checkImageBatchSource(source)
        var plan: ImageBatchPairPlan
        var branchInput = source.geometry()
        if let prefix = shared
        {
            if not prefix.steps.isEmpty()
            {
                plan.prefix = #move try prefix.preflightGeometry(source, gpu, false, estimate)
                branchInput = Image.describe(plan.prefix.width, plan.prefix.height, source.pixelFormat, source.alphaMode)
                plan.hasPrefix = true
            }
        }

        plan.first = #move try .preflightGeometry(ref branchInput, gpu, false, estimate)
        plan.second = #move try other.preflightGeometry(ref branchInput, gpu, false, estimate)
        plan.branchBytes = branchInput.byteCount
        return #move plan
    }

    private mtd const preflight(source: *const Image, gpu, histogram: bool, estimate = false)->ImageBatchPlan fail
    {
        try checkImageBatchSource(source)
        return try .preflightGeometry(source, gpu, histogram, estimate)
    }

    // The input storage has already been checked, or a preceding plan has
    // produced this geometry. No pixels are needed to prepare the passes.
    private mtd const preflightGeometry(source: *const Image, gpu, histogram: bool, estimate: bool)->ImageBatchPlan fail
    {
        if gpu and source.byteCount > ImageMapStorageBytes
        {
            fail ImageProcessingError{"GPU image rearrangement exceeds the compute buffer limit"}
        }

        var plan: ImageBatchPlan
        var width  = source.width
        var height = source.height
        var hasColor = false
        var hasMap = false
        var hasGrayscale = false
        var hasKernel = false
        var hasWeighted = false
        var pendingColor = false
        var table: [256] u8
        var tableCount: u32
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
            let sourceWidth = width
            let sourceHeight = height
            var weighted = false
            var gray: f32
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
                    plan.passes.add({map: {width: bounds.width, height: bounds.height, origin: origin, rowStep: width}})
                }
                width  = bounds.width
                height = bounds.height

            case .Resize:
                if cast(u32, step.mode) > cast(u32, Image.ResizeMode.Area)
                {
                    fail ImageProcessingError{Errors.mkString(Format.toString("Image batch resize % has an unknown filter", index + 1))}
                }
                let extent = try imageResizeExtent(width, height, step.width, step.height)
                weighted = step.mode != .Nearest and (extent.width != width or extent.height != height)
                if weighted
                {
                    hasWeighted = true
                    if pendingColor
                    {
                        if gpu
                        {
                            plan.passes.add({kind: .ColorTable, table: table})
                        }
                        if estimate and work.gpuLegal
                        {
                            work.gpuUnits += cast(u64, width) * cast(u64, height)
                            tableCount += 1
                        }
                        pendingColor = false
                    }
                }
                if gpu
                {
                    if weighted
                    {
                        if not validWeightedResizeExtent(width, height, extent.width, extent.height, source.bytesPerPixel)
                        {
                            fail ImageProcessingError{Errors.mkString(Format.toString("Image batch weighted resize % exceeds the compute extent", index + 1))}
                        }
                        plan.passes.add({kind: .WeightedResize, map: {width: extent.width, height: extent.height}, mode: step.mode})
                    }
                    else
                    {
                        let map = try nearestPixelMapOf(width, height, source.bytesPerPixel, step.width, step.height)
                        plan.passes.add({map: map})
                    }
                }
                else
                {
                    let rowBytes = cast(u64, extent.width) * source.bytesPerPixel
                    let usesFloatRows = weighted and source.pixelFormat.hasAlpha() and source.alphaMode == .Straight
                    if rowBytes > Swag.S32.Max or (usesFloatRows and cast(u64, extent.width) * 16 > Swag.S32.Max)
                    {
                        fail ImageProcessingError{Errors.mkString(Format.toString("Image batch resize % exceeds the supported row size", index + 1))}
                    }
                }
                width  = extent.width
                height = extent.height

            case .Gamma, .Contrast, .Invert:
                hasColor = true
                if not Math.isFinite(step.level)
                {
                    fail ImageProcessingError{Errors.mkString(Format.toString("Image batch color step % needs a finite level", index + 1))}
                }
                if gpu
                {
                    appendBatchColor(ref table, step, pendingColor)
                }
                pendingColor = true

            case .Convolve, .Grayscale:
                if step.operation == .Grayscale
                {
                    hasColor = true
                    gray = Math.saturate(step.level)
                    if not Math.isFinite(gray)
                    {
                        fail ImageProcessingError{Errors.mkString(Format.toString("Image batch grayscale % needs a finite clamped blend factor", index + 1))}
                    }
                    if gray == 0
                    {
                        continue
                    }
                    hasGrayscale = true
                }
                else
                {
                    hasKernel = true
                }
                if pendingColor
                {
                    if gpu
                    {
                        plan.passes.add({kind: .ColorTable, table: table})
                    }
                    if estimate and work.gpuLegal
                    {
                        work.gpuUnits += cast(u64, width) * cast(u64, height)
                        tableCount += 1
                    }
                    pendingColor = false
                }
                if gpu
                {
                    if step.operation == .Convolve
                    {
                        try checkByteKernel(step.kernel, width, height)
                        plan.passes.add({kind: .Convolve, kernel: step.kernel})
                    }
                    else
                    {
                        if width > ByteGrayscaleMaxSide or height > ByteGrayscaleMaxSide
                        {
                            fail ImageProcessingError{Errors.mkString(Format.toString("Image batch grayscale % exceeds the compute extent", index + 1))}
                        }
                        plan.passes.add({kind: .Grayscale, grayAmount: gray})
                    }
                }
            }

            if estimate and work.gpuLegal
            {
                let pixels = cast(u64, width) * cast(u64, height)
                if pixels > ImageMapStorageBytes / source.bytesPerPixel or
                   (weighted and not validWeightedResizeExtent(sourceWidth, sourceHeight, width, height, source.bytesPerPixel))
                {
                    work.gpuLegal = false
                    continue
                }
                var visits = pixels
                if step.operation == .Convolve
                {
                    if width > 8 * 65535 or height > 8 * 65535
                    {
                        work.gpuLegal = false
                        continue
                    }
                    let weights = cast([..] const s32, step.kernel)
                    visits *= weights.count - 2
                    work.gpuUnits += visits
                    slots.addOutput(pixels * source.bytesPerPixel)
                }
                if gray != 0
                {
                    if width > ByteGrayscaleMaxSide or height > ByteGrayscaleMaxSide
                    {
                        work.gpuLegal = false
                        continue
                    }
                    work.gpuUnits += pixels
                    if gray != 1
                    {
                        work.uploadBytes += ByteGrayscaleTableBytes
                    }
                    slots.addOutput(pixels * source.bytesPerPixel)
                }
                if step.operation == .Crop or step.operation == .Resize
                {
                    if weighted
                    {
                        // Bound the separable contribution count and scratch memory in the absence of a cached table.
                        let horizontal = Swag.min(cast(u64, sourceWidth), (cast(u64, sourceWidth) / cast(u64, width) + 1) * 8)
                        let vertical   = Swag.min(cast(u64, sourceHeight), (cast(u64, sourceHeight) / cast(u64, height) + 1) * 8)
                        let scratch = cast(u64, width) * cast(u64, sourceHeight)
                        visits = scratch * horizontal + pixels * vertical
                        work.uploadBytes += cast(u64, width) * (12 + 4 * horizontal) + cast(u64, height) * (12 + 4 * vertical) + 1024
                        work.deviceBytes += scratch * 16
                    }
                    else
                    {
                        hasMap = true
                    }
                    work.gpuUnits += visits
                    slots.addOutput(pixels * source.bytesPerPixel)
                }
                work.nativeUnits += visits
            }
        }

        if gpu and (hasColor or hasKernel or hasWeighted or histogram)
        {
            try source.checkStraightByteColorFormat()
            if (pendingColor or histogram) and (width > 8 * 65535 or height > 8 * 65535)
            {
                fail ImageProcessingError{"Image batch color processing exceeds the compute extent"}
            }
            if pendingColor
            {
                plan.passes.add({kind: .ColorTable, table: table})
            }
        }
        if estimate and work.gpuLegal
        {
            let pixels = cast(u64, width) * cast(u64, height)
            work.downloadBytes = (pixels * source.bytesPerPixel + 3) & ~3_u64
            if hasColor or hasKernel or hasWeighted or histogram
            {
                work.gpuLegal = (source.pixelFormat == .RGBA8 or source.pixelFormat == .BGRA8) and source.alphaMode == .Straight
                if pendingColor or histogram
                {
                    work.gpuLegal = work.gpuLegal and width <= 8 * 65535 and height <= 8 * 65535
                }
            }
            if pendingColor
            {
                work.gpuUnits += pixels
                tableCount += 1
            }
            if tableCount != 0
            {
                work.uploadBytes += cast(u64, tableCount) * 256
                work.pipelineMisses += 1
            }
            if hasKernel
            {
                work.pipelineMisses += 1
            }
            if hasGrayscale
            {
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
            if hasWeighted
            {
                work.pipelineMisses += 2
            }
            work.deviceBytes += slots.totalBytes() + work.uploadBytes - ((inputBytes + 3) & ~3_u64) + work.downloadBytes
            plan.work = work
        }

        // A byte lookup can move past a map that selects one pixel. Grayscale combines channels,
        // and convolution and weighted sampling combine neighbors. Each ends the lookup group.
        plan.width = width
        plan.height = height
        return #move plan
    }
}

private func checkImageBatchSource(source: *const Image) fail
{
    if not source.isValid()
    {
        fail ImageProcessingError{"Image processing batch needs valid packed pixels"}
    }
}

private func appendBatchColor(table: *([256] u8), step: ImageBatchStep, pending: bool)
{
    let next = batchColorTable(step)
    if pending
    {
        for i in 256
        {
            (deref table)[i] = next[(deref table)[i]]
        }
    }
    else
    {
        deref table = next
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
                                   trace: maybe *ImageBatchTrace = null)->struct { image: Image, histogram: ImageHistogram, placement: Swag.ComputePlacement } fail
{
    var result = try source.executeImagePassesGpu(plan.passes.toSlice(), device, options, trace != null)
    if let report = trace
    {
        deref report = {requested: requested, decision: decision, deviceName: String.from(device.features().name),
                        imageUploads: result.imageUploads,
                        uploadBytes: result.uploadedImageBytes + result.uploadedTableBytes + result.uploadedHistogramStateBytes,
                        readbackBytes: result.downloadedBytes + result.downloadedHistogramBytes,
                        dispatches: result.computeStats.recordedDispatches, barriers: result.barriers, copies: result.copies,
                        submissions: 1, waits: 1, pipelinesCreated: result.computeStats.pipelinesCreated,
                        pipelineReuses: result.computeStats.pipelineReuses, deviceMemoryBytes: result.deviceMemoryBytes}
    }
    result.image.metadata = source.metadata
    return {#move result.image, #move result.histogram, .Gpu}
}


private func pairedImageWork(plan: *const ImageBatchPairPlan, pixelBytes: u8,
                             device: maybe *Gpu.VulkanDevice, joined: bool)->Swag.ComputeWork
{
    let first = plan.first.work
    let second = plan.second.work
    let prefix = plan.prefix.work
    if not first.gpuLegal or not second.gpuLegal or (plan.hasPrefix and not prefix.gpuLegal)
    {
        return {}
    }
    let input = (plan.branchBytes + 3) & ~3_u64
    var legal = true
    if let borrowed = device
    {
        legal = borrowed.hasHardwareCompute()
    }

    // The branch estimates already include their scratch slots and auxiliary data.
    // Include a separate shared input as an upper bound on paired residency.
    var work = Swag.ComputeWork{nativeUnits: first.nativeUnits + second.nativeUnits, gpuUnits: first.gpuUnits + second.gpuUnits,
                                uploadBytes: first.uploadBytes + second.uploadBytes - input,
                                downloadBytes: first.downloadBytes + second.downloadBytes,
                                deviceBytes: input + first.deviceBytes + second.deviceBytes,
                                pipelineMisses: first.pipelineMisses + second.pipelineMisses, deviceOpen: device != null, gpuLegal: legal}
    if joined
    {
        let pixels = first.downloadBytes / pixelBytes
        work.nativeUnits += pixels
        work.gpuUnits += pixels
        work.downloadBytes = first.downloadBytes
        work.pipelineMisses += 1
        // The discarded right readback leaves the pair's device estimate
        // conservative. Also allow a distinct target for the join.
        work.deviceBytes += first.downloadBytes
    }

    if plan.hasPrefix
    {
        work.nativeUnits += prefix.nativeUnits
        work.gpuUnits += prefix.gpuUnits
        work.uploadBytes = work.uploadBytes - input + prefix.uploadBytes
        work.pipelineMisses += prefix.pipelineMisses
        work.deviceBytes += prefix.deviceBytes - prefix.downloadBytes
    }

    return work
}

private func executeImageBatchPairPlans(plan: *const ImageBatchPairPlan, source: *const Image, device: Gpu.IDevice,
                                        requested = Swag.ComputePlacement.Gpu,
                                        decision = Swag.ComputeDecision{.Gpu, .RequestedGpu},
                                        trace: maybe *ImageBatchTrace = null, join: maybe *const ImageGraphJoin = null)
    ->struct { first: Image, second: Image, placement: Swag.ComputePlacement } fail
{
    var result = try source.executeImagePassPairGpu(plan.first.passes.toSlice(), plan.second.passes.toSlice(), device,
                                                    trace != null, join, plan.prefix.passes.toSlice())
    if let report = trace
    {
        deref report = {requested: requested, decision: decision, deviceName: String.from(device.features().name),
                        imageUploads: 1, uploadBytes: result.uploadedBytes, readbackBytes: result.downloadedBytes,
                        dispatches: result.computeStats.recordedDispatches, barriers: result.barriers, copies: result.copies,
                        submissions: 1, waits: 1, pipelinesCreated: result.computeStats.pipelinesCreated,
                        pipelineReuses: result.computeStats.pipelineReuses, deviceMemoryBytes: result.deviceMemoryBytes}
    }
    return {#move result.first, #move result.second, .Gpu}
}

impl ImageTileStats
{
    mtd const report(requested: Swag.ComputePlacement, decision: Swag.ComputeDecision, failure: maybe *Swag.Error = null)->ImageBatchTrace
    {
        var result = ImageBatchTrace{requested: requested, decision: decision, deviceName: .name,
                       tileCount: .tiles, imageUploads: .uploads, uploadBytes: .uploaded, readbackBytes: .downloaded,
                       dispatches: .dispatches, barriers: .barriers, copies: .copies, submissions: .submitted,
                       waits: .waited, pipelinesCreated: .pipelines, pipelineReuses: .reuses,
                       deviceMemoryBytes: .memory, peakTileBufferBytes: .peak}
        if failure
        {
            result.fallbackError = #move deref failure
        }
        return #move result
    }
}
