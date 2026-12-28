#global private

using Core, Core.Math.Simd

private func patternForEntropy(width, height: s32, format: PixelFormat)->Image
{
    var image = Image.create(width, height, format, alphaMode: format == .RGBAF32 ? .Premultiplied : .Straight)
    if format == .RGBAF32
    {
        image.setColorEncoding(.Linear)
        for i in image.byteCount / 16
        {
            let alpha = cast(f32, i % 255) / 255
            let red   = cast(f32, (17 * i) % 31) / 15
            let green = cast(f32, (5 * i) % 23) / 22
            let blue  = cast(f32, (31 * i) % 71) / 35
            let value: F32x4 = [red * alpha, green * alpha, blue * alpha, alpha]
            Slice.storeAt(image.pixels.toSlice(), i * 16, value)
        }
    }
    else
    {
        for i in image.byteCount
        {
            let row = i / cast(u64, image.rowStride)
            let value = (i * 13 + row * 17) % 256
            image.pixels[i] = cast(u8, row % 5 == 0 ? 100 : value)
        }
    }
    return #move image
}

private func stripReference(sample: *const Image, start, strip: s32, across: bool)->[256] u32
{
    var bins: #returntype
    let breadth = across ? sample.height : sample.width
    for line in start until start + strip
    {
        for at in breadth
        {
            let color = across ? sample.pixelColor(line, at) : sample.pixelColor(at, line)
            let luma = (77_u32 * color.r + 150_u32 * color.g + 29_u32 * color.b) / 256
            bins[luma * color.a / 255] += 1
        }
    }
    return bins
}

private func entropyReference(image: *const Image, aspect: f32)->Math.Rectangle
{
    let width  = cast(f32, image.width)
    let height = cast(f32, image.height)
    let cropWidth  = Math.min(width, height * aspect)
    let cropHeight = Math.min(height, width / aspect)
    let widthFraction  = cropWidth / width
    let heightFraction = cropHeight / height
    let across = widthFraction < heightFraction
    let scale  = Math.min(1.0_f32, 160.0_f32 / Math.max(image.width, image.height))
    let sample = image.resized(Math.max(1, Math.roundS32(image.width * scale)),
                               Math.max(1, Math.roundS32(image.height * scale)), .Bilinear)
    let length  = across ? sample.width : sample.height
    let breadth = across ? sample.height : sample.width
    let keep    = Math.max(1, Math.roundS32(length * Math.min(widthFraction, heightFraction)))
    let step    = (length - keep + 7) / 8
    var first   = 0
    var last    = length
    while last - first > keep
    {
        let span = Math.min(step, last - first - keep)
        let leading = stripReference(ref sample, first, span, across)
        let trailing = stripReference(ref sample, last - span, span, across)
        let denominator = cast(f32, span * breadth)
        var a, b: f32
        for frequency in leading where frequency != 0
        {
            let p = cast(f32, frequency) / denominator
            a -= p * Math.log2(p)
        }
        for frequency in trailing where frequency != 0
        {
            let p = cast(f32, frequency) / denominator
            b -= p * Math.log2(p)
        }

        if a < b or (a == b and first < length - last)
        {
            first += span
        }
        else
        {
            last -= span
        }
    }
    let position = cast(f32, first + last) * 0.5 / length
    let cx = across ? position * width : width * 0.5
    let cy = across ? height * 0.5 : position * height
    return {Math.clamp(cx - cropWidth * 0.5, 0, width - cropWidth),
            Math.clamp(cy - cropHeight * 0.5, 0, height - cropHeight), cropWidth, cropHeight}
}

internal func verifyEntropySmartCropDevice(device: Gpu.IDevice) fail
{
    var flat = Image.create(39, 13, .Gray8)
    flat.fill(Color.fromRgb(74, 74, 74))
    let horizontal = patternForEntropy(39, 13, .RGBA8)
    let vertical = patternForEntropy(17, 35, .BGRA8)
    let scaled = patternForEntropy(59, 181, .RGBAF32)
    for source in [flat, horizontal, vertical, scaled]
    {
        let saved = source.pixels
        let ratio = 1.0_f32
        let reference = entropyReference(source, ratio)
        Swag.require(source.smartCropRect(ratio, .Entropy) == reference)
        let window = source.smartCropWindow(ratio)
        let plan   = planEntropyCrop(source.width, source.height, window)
        var trace: Gpu.ComputeDispatchTrace
        try verifyEntropyBins(device, source, plan, ref trace)
        let result = try source.smartEntropyCropGpu(window, plan, device, ref trace)
        Swag.require(result == reference and Slice.equals(source.pixels.toSlice(), saved.toSlice()))
        Swag.require(trace.stage == .Complete and trace.stats.recordedDispatches == 1 and trace.copies == 1)
        Swag.require(trace.stats.submissions == 1 and trace.stats.waits == 1)
    }
}

private func verifyEntropyBins(device: Gpu.IDevice, source: *const Image, plan: EntropyCropPlan,
                               trace: *Gpu.ComputeDispatchTrace) fail
{
    let sample = source.resized(plan.width, plan.height, .Bilinear)
    let counts = try entropyStripHistogramsOn(ref sample, plan, device, trace)
    var row = 0
    for strip in [plan.step, plan.tail]
    {
        let short = strip != plan.step
        let rounds = plan.rounds - (not short and plan.tail < plan.step ? 1 : 0)
        for fromEnd in [false, true]
        {
            for candidate in rounds
            {
                let trim = candidate * plan.step
                let start = fromEnd ? plan.length - trim - strip : trim
                let reference = stripReference(ref sample, start, strip, plan.across)
                let actual = counts.toSlice()[row * 256 until (row + 1) * 256]
                Swag.require(Slice.equals(actual, reference))
                row += 1
            }
        }
        if plan.step == plan.tail
        {
            break
        }
    }
    Swag.require(counts.count == cast(u64, row * 256) and row <= 30)
    Swag.require(trace.stats.uploadBytes == cast(u64, 4 * plan.width * plan.height))
    Swag.require(trace.stats.readbackBytes == 4 * counts.count)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let gpu: Gpu.IDevice = device
    let before = gpu.memoryStatus().heaps[0].usage
    expect verifyEntropySmartCropDevice(device)
    let stats = device.stats()
    Swag.require(stats.submissions == 8 and stats.dispatches == 8 and stats.copies == 8)
    Swag.require(gpu.memoryStatus().heaps[0].usage == before)
}

#test
{
    var source = Image.create(39, 13, .Gray8)
    source.fill(Color.fromRgb(41, 41, 41))
    let reference = entropyReference(ref source, 1)
    Swag.require(reference == Math.Rectangle{12, 0, 13, 13})
    var trace: Gpu.ComputeDispatchTrace
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        let outcome = expect source.smartCropRect(1, .Entropy, placement, trace: ref trace)
        Swag.require(outcome.rect == reference and outcome.placement == .Cpu and trace.stage == .None)
    }

    let centered = expect source.smartCropRect(1, .Center, .Gpu)
    let kept = expect source.smartCropRect(1, .None, .Gpu)
    let sameAspect = expect source.smartCropRect(3, .Attention, .Gpu)
    let roundTrim = expect source.smartCropRect(2.99, .Entropy, .Gpu)
    Swag.require(centered.rect == Math.Rectangle{13, 0, 13, 13} and centered.placement == .Cpu)
    Swag.require(kept.rect == Math.Rectangle{0, 0, 39, 13} and kept.placement == .Cpu)
    Swag.require(sameAspect.rect == kept.rect and sameAspect.placement == .Cpu)
    Swag.require(roundTrim.rect == source.smartCropRect(2.99, .Entropy) and roundTrim.placement == .Cpu)

    var failure: Swag.Error
    discard catch source.smartCropRect(1, .Attention, .Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
    for aspect in [0_f32, -1, Swag.F32.NaN, Swag.F32.Inf]
    {
        discard catch source.smartCropRect(aspect, .Entropy, .Gpu) into failure
        Swag.require(failure.value() is ImageProcessingError)
    }
    let invalid = Image{}
    discard catch invalid.smartCropRect(1, .Entropy, .Cpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
}
