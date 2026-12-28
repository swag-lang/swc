#global #[Swag.StrictSafety]

using Core

private const FloatSign = 0x8000_0000_u32
private const FloatInfinity = 0x7F80_0000_u32
private const FloatOne = 0x3F80_0000_u32
private const DisplayLevels = 256_u32

private struct InspectFloatPush
{
    source:                      Gpu.Canvas.ConstElements!{u32}
    target:                      Gpu.Canvas.Elements!{u32}
    cutoffs:                     Gpu.Canvas.ConstElements!{u32}
    width, height:               u32
    channels, sampleBits:        u32
    rendition:                   ImageRendition
    displayOffset:               u32
    shadowLimit, highlightLimit: u32
    shadowColor, highlightColor: u32
}

// Both zeroes and undefined samples are inspected as zero. Infinities
// remain at the ends of the unsigned order.
private func floatInspectionOrder(bits: u32)->u32
{
    let magnitude = bits & ~FloatSign
    if magnitude == 0 or magnitude > FloatInfinity
    {
        return FloatSign
    }
    return bits & FloatSign == 0 ? bits | FloatSign : ~bits
}

private func readInspectionSample(push: InspectFloatPush, index: u32)->u32
{
    if push.sampleBits == 32
    {
        return floatInspectionOrder(push.source[index])
    }

    let bits = push.source[index / 2] >> ((index % 2) * 16)
    return floatInspectionOrder(cast #bit(u32, halfBitsToFloat(bits & 0xFFFF)))
}

// All three logical color components read the same stored gray sample.
private func grayInspectionLuminance(sample: f32)->f32 => pixelLuminance({sample, sample, sample, 1})

// Searches the native display curves in positive IEEE encodings, including their rounding
// boundaries. This makes display conversion independent of device floating-point controls.
private func inspectionCutoffs(linear, grayLuminance: bool)->[DisplayLevels * 2] u32
{
    var cutoffs: #returntype
    let curves = linear ? 2_u32 : 1_u32
    for curve in curves
    {
        for level in 1_u32 until DisplayLevels
        {
            var low = 0_u32
            var high = FloatOne
            while low < high
            {
                let middle = low + (high - low) / 2
                let sample = cast #bit(f32, middle)
                let value = grayLuminance ? grayInspectionLuminance(sample) : sample
                let byte = curve == 0 ? normalizedToU8(value) : linearToSrgbByte(value)
                if byte >= level
                {
                    high = middle
                }
                else
                {
                    low = middle + 1
                }
            }
            cutoffs[curve * DisplayLevels + level] = low | FloatSign
        }
    }

    return cutoffs
}

private func floatInspectionByte(push: InspectFloatPush, sample, offset: u32)->u32
{
    var low = 0_u32
    var high = DisplayLevels
    while low + 1 < high
    {
        let middle = (low + high) / 2
        if sample >= push.cutoffs[offset + middle]
        {
            low = middle
        }
        else
        {
            high = middle
        }
    }
    return low
}

#[Swag.Shader.Compute(8, 8)]
private func inspectFloatImage(push: InspectFloatPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let pixel = cell.y * push.width + cell.x
    let first = pixel * push.channels
    let gray = push.channels <= 2
    let red = readInspectionSample(push, first)
    let green = gray ? red : readInspectionSample(push, first + 1)
    let blue = gray ? red : readInspectionSample(push, first + 2)
    let alpha = push.channels % 2 == 0 ? readInspectionSample(push, first + push.channels - 1) : FloatOne | FloatSign
    if push.rendition == .Composite or push.rendition == .Opaque
    {
        let brightest = Swag.max(red, Swag.max(green, blue))
        if brightest >= push.highlightLimit
        {
            push.target[pixel] = push.highlightColor
            return
        }
        if brightest <= push.shadowLimit
        {
            push.target[pixel] = push.shadowColor
            return
        }

        let r = floatInspectionByte(push, red, push.displayOffset)
        let g = floatInspectionByte(push, green, push.displayOffset)
        let b = floatInspectionByte(push, blue, push.displayOffset)
        let a = push.rendition == .Opaque ? 255_u32 : floatInspectionByte(push, alpha, 0)
        push.target[pixel] = r | (g << 8) | (b << 16) | (a << 24)
        return
    }

    var output: u32
    if push.rendition == .Alpha
    {
        output = (floatInspectionByte(push, alpha, 0) * 0x0001_0101_u32) | 0xFF00_0000_u32
    }
    else
    {
        let sample = push.rendition == .Blue ? blue : push.rendition == .Green ? green : red
        if sample >= push.highlightLimit
        {
            output = push.highlightColor
        }
        else if sample <= push.shadowLimit
        {
            output = push.shadowColor
        }
        else
        {
            output = (floatInspectionByte(push, sample, push.displayOffset) * 0x0001_0101_u32) | 0xFF00_0000_u32
        }
    }

    push.target[pixel] = output
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func inspectFloatColorLuminance(push: InspectFloatPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let pixel = cell.y * push.width + cell.x
    let first = pixel * push.channels
    let red = readInspectionSample(push, first)
    let green = readInspectionSample(push, first + 1)
    let blue = readInspectionSample(push, first + 2)
    if Swag.min(red, Swag.min(green, blue)) < FloatSign or
       Swag.max(red, Swag.max(green, blue)) > (FloatOne | FloatSign)
    {
        discard Swag.Shader.atomicOr(ref push.target[push.width * push.height], 1)
        return
    }

    let r = cast #bit(f32, red ^ FloatSign)
    let g = cast #bit(f32, green ^ FloatSign)
    let b = cast #bit(f32, blue ^ FloatSign)
    // With nonnegative normalized components, contraction differences move the
    // luminance by much less than the distance between adjacent display-byte cutoffs.
    let luma = pixelLuminance({r, g, b, 1})
    let sample = floatInspectionOrder(cast #bit(u32, luma))
    let level = floatInspectionByte(push, sample, push.displayOffset)
    push.target[pixel] = (level * 0x0001_0101_u32) | 0xFF00_0000_u32
}

// The tolerance-adjusted limit is compared in f64 on the CPU. Move the
// nearest f32 encoding by one when it rounded to the wrong side of that limit.
private func floatInspectionLimit(limit: f64, upper, grayLuminance: bool)->u32
{
    if Math.isNaN(limit)
    {
        return upper ? 0_u32 : Swag.U32.Max
    }

    if grayLuminance
    {
        // Rec. 709 with equal channels is monotone. Find the stored sample at the
        // marked boundary using the CPU expression, including its rounding.
        var low = ~(FloatSign | FloatInfinity)
        var high = (FloatSign | FloatInfinity) + 1
        while low < high
        {
            let middle = low + (high - low) / 2
            let bits = middle < FloatSign ? ~middle : middle ^ FloatSign
            let luma = cast(f64, grayInspectionLuminance(cast #bit(f32, bits)))
            if upper ? luma <= limit : luma < limit
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }
        return upper ? low - 1 : low
    }

    let rounded = cast(f32, limit)
    let key = floatInspectionOrder(cast #bit(u32, rounded))
    let widened = cast(f64, rounded)
    if upper and widened > limit
    {
        return key - 1
    }
    if not upper and widened < limit
    {
        return key + 1
    }
    return key
}

internal impl Image
{
    mtd const inspectedFloatGpu(inspection: ImageInspection, device: Gpu.IDevice)->Image fail
        where waits
    {
        let luminance = inspection.rendition == .Luminance
        let colorLuminance = luminance and not .pixelFormat.isGrayscale()
        if colorLuminance
        {
            let features = device.features()
            if not (features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve)
            {
                fail ImageProcessingError{"GPU float color luminance needs strict 32-bit floating-point controls"}
            }
        }
        let input = try uploadPackedComputeSource(device, .pixels.toSlice())
        defer releaseImageComputeBuffer(device, input)

        let linear = .colorEncoding == .Linear
        let grayLuminance = luminance and not colorLuminance
        let cutoffs = inspectionCutoffs(linear, grayLuminance)
        let lookup = try createImageComputeBuffer(device, #sizeof(cutoffs), Slice.asBytes(cutoffs))
        defer releaseImageComputeBuffer(device, lookup)

        let shadow = inspection.thresholds.shadowLimit()
        let highlight = inspection.thresholds.highlightLimit()
        let sampleBits = .pixelFormat.bitDepth()
        let push = InspectFloatPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                    cutoffs: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(lookup.descriptor),
                                    width: cast(u32, .width), height: cast(u32, .height),
                                    channels: cast(u32, .bytesPerPixel) * 8 / sampleBits, sampleBits: sampleBits,
                                    rendition: inspection.rendition, displayOffset: linear ? DisplayLevels : 0,
                                    shadowLimit: inspection.markClipping ? floatInspectionLimit(shadow, true, grayLuminance) : 0,
                                    highlightLimit: inspection.markClipping ? floatInspectionLimit(highlight, false, grayLuminance) : Swag.U32.Max,
                                    shadowColor: inspectionColorWord(inspection.shadowColor),
                                    highlightColor: inspectionColorWord(inspection.highlightColor)}

        var image = Image.create(.width, .height, .RGBA8)
        image.setColorEncoding(linear ? .Srgb : .colorEncoding)
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let bind = func|push|(into: Gpu.Canvas.Elements!{u32})->InspectFloatPush
        {
            var result = push
            result.target = into
            return result
        }
        if colorLuminance
        {
            let bytes = image.byteCount
            image.pixels.resize(bytes + 4)
            try compute.dispatchWriteBytes(Swag.Shader.of!{InspectFloatPush, .Compute}(inspectFloatColorLuminance),
                                           image.pixels.toSlice(), bind, push.width, push.height)
            if Slice.loadAt!{u32}(image.pixels.toSlice(), bytes) != 0
            {
                fail ImageProcessingError{"GPU float color luminance requires color samples in [0, 1]"}
            }
            image.pixels.resize(bytes)
        }
        else
        {
            try compute.dispatchWriteBytes(Swag.Shader.of!{InspectFloatPush, .Compute}(inspectFloatImage),
                                           image.pixels.toSlice(), bind, push.width, push.height)
        }
        return #move image
    }
}
