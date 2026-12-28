#global #[Swag.StrictSafety]

using Core

private const IntegerShadowMark    = 0x100_u32
private const IntegerHighlightMark = 0x200_u32

private struct InspectIntegerPush
{
    source, lookup: Gpu.Canvas.ConstElements!{u32}
    target:         Gpu.Canvas.Elements!{u32}
    width, height:  u32
    bits, channels: u32
    blueFirst, associated: u32
    rendition:      ImageRendition
    shadowColor, highlightColor: u32
}

private func integerInspectionSample(push: InspectIntegerPush, index, slots, mask: u32)->u32
{
    let packed = push.source[index / slots]
    return (packed >> ((index % slots) * push.bits)) & mask
}

private func integerInspectionLookup(push: InspectIntegerPush, sample, alpha: u32)->u32
{
    let offset = push.associated != 0 ? alpha * 256 : 0_u32
    return push.lookup[offset + sample]
}

private func integerInspectionGray(push: InspectIntegerPush, sample: u32)->u32
{
    if sample & IntegerHighlightMark
    {
        return push.highlightColor
    }
    if sample & IntegerShadowMark
    {
        return push.shadowColor
    }
    return ((sample & 255) * 0x0001_0101_u32) | 0xFF00_0000_u32
}

#[Swag.Shader.Compute(8, 8)]
private func inspectPackedIntegerImage(push: InspectIntegerPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let pixel = cell.y * push.width + cell.x
    let at = pixel * push.channels
    let slots = 32 / push.bits
    let mask = (1_u32 << push.bits) - 1
    let first = integerInspectionSample(push, at, slots, mask)
    let gray = push.channels <= 2
    let second = gray ? first : integerInspectionSample(push, at + 1, slots, mask)
    let third  = gray ? first : integerInspectionSample(push, at + 2, slots, mask)
    let alpha = push.channels % 2 == 0 ? integerInspectionSample(push, at + push.channels - 1, slots, mask) : mask
    let displayedAlpha = push.bits == 8 ? alpha : (alpha + 128) / 257

    if push.rendition == .Alpha
    {
        push.target[pixel] = integerInspectionGray(push, displayedAlpha)
        return
    }

    let red = push.blueFirst != 0 ? third : first
    let blue = push.blueFirst != 0 ? first : third
    if push.rendition == .Luminance and not gray
    {
        push.target[pixel] = integerInspectionGray(push, byteLuminanceLevel(red, second, blue, push.lookup))
        return
    }

    let r = integerInspectionLookup(push, red, alpha)
    let g = integerInspectionLookup(push, second, alpha)
    let b = integerInspectionLookup(push, blue, alpha)
    if push.rendition == .Composite or push.rendition == .Opaque
    {
        if (r | g | b) & IntegerHighlightMark
        {
            push.target[pixel] = push.highlightColor
        }
        else if (r & g & b) & IntegerShadowMark
        {
            push.target[pixel] = push.shadowColor
        }
        else
        {
            let a = push.rendition == .Opaque ? 255_u32 : displayedAlpha
            push.target[pixel] = (r & 255) | ((g & 255) << 8) | ((b & 255) << 16) | (a << 24)
        }
        return
    }

    let shown = push.rendition == .Blue ? b : push.rendition == .Green ? g : r
    push.target[pixel] = integerInspectionGray(push, shown)
}

private func integerInspectionTable(inspection: ImageInspection, bits: u32, associated: bool)->Array!{u32}
{
    let levels = 1_u32 << bits
    let alphaLevels = associated ? 256_u32 : 1_u32
    let denominator = cast(f32, levels - 1)
    var table: Array!{u32}
    table.resize(levels * alphaLevels)
    for alpha in alphaLevels
    {
        let coverage = cast(f32, alpha) / 255.0
        for stored in levels
        {
            var value = cast(f32, stored) / denominator
            if associated
            {
                value = coverage > 0 ? value / coverage : 0
            }
            if inspection.rendition == .Luminance
            {
                // In the grayscale path all three logical components hold this sample.
                value = pixelLuminance({value, value, value, 1})
            }
            let shadow = inspection.markClipping and inspection.thresholds.isShadow(value) ? IntegerShadowMark : 0
            let highlight = inspection.markClipping and inspection.thresholds.isHighlight(value) ? IntegerHighlightMark : 0
            table[alpha * levels + stored] = cast(u32, normalizedToU8(value)) | shadow | highlight
        }
    }
    return table
}

internal impl Image
{
    mtd const inspectedPackedIntegerGpu(inspection: ImageInspection, device: Gpu.IDevice)->Image fail
        where waits
    {
        let source = .pixels.toSlice()
        let aligned = source.count & ~3_u64
        let input = try createImageComputeBuffer(device, (source.count + 3) & ~3_u64, source[until aligned])
        defer releaseImageComputeBuffer(device, input)
        if aligned < source.count
        {
            var tail: [4] u8
            Slice.copy(tail[until source.count - aligned], source[aligned to])
            try device.writeBuffer(input.handle, aligned, tail)
        }

        let bits = .pixelFormat.bitDepth()
        let associated = .alphaMode == .Premultiplied and inspection.rendition != .Alpha
        var table: Array!{u32}
        if inspection.rendition == .Luminance and not .pixelFormat.isGrayscale()
        {
            table.add(byteLumaTies(forGrayStorage: true))
        }
        else
        {
            table = integerInspectionTable(inspection, bits, associated)
        }
        let bytes = Slice.asBytes(table.toSlice())
        let lookup = try createImageComputeBuffer(device, bytes.count, bytes)
        defer releaseImageComputeBuffer(device, lookup)

        let extent = [cast(u32, .width), cast(u32, .height)]
        let push = InspectIntegerPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                      lookup: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(lookup.descriptor),
                                      width: extent[0], height: extent[1], bits: bits,
                                      channels: cast(u32, .pixelFormat.channels()), blueFirst: .pixelFormat == .BGR8 ? 1 : 0,
                                      associated: associated ? 1 : 0,
                                      rendition: inspection.rendition, shadowColor: inspectionColorWord(inspection.shadowColor),
                                      highlightColor: inspectionColorWord(inspection.highlightColor)}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->InspectIntegerPush
        {
            var args = push
            args.target = target
            return args
        }

        var result = Image.create(.width, .height, .RGBA8)
        result.setColorEncoding(.colorEncoding)
        try result.writePackedCompute(Swag.Shader.of!{InspectIntegerPush, .Compute}(inspectPackedIntegerImage), bind, extent[0], extent[1], device)
        return #move result
    }
}
