#global #[Swag.StrictSafety]

using Core

// Uploads the packed source without copying the complete image into padded host memory.
internal func uploadPackedComputeSource(device: Gpu.IDevice, source: [..] const u8)->ImageComputeBuffer fail
{
    let aligned = source.count & ~3_u64
    let input = try createImageComputeBuffer(device, (source.count + 3) & ~3_u64, source[until aligned], .Storage)
    defer #fail releaseImageComputeBuffer(device, input)
    if aligned < source.count
    {
        var tail: [4] u8
        Slice.copy(tail[until source.count - aligned], source[aligned to])
        try device.writeBuffer(input.handle, aligned, tail)
    }
    return input
}

private struct PackedCurvePush
{
    source:                 Gpu.Canvas.ConstElements!{u32}
    curve:                  Gpu.Canvas.ConstElements!{u32}
    target:                 Gpu.Canvas.Elements!{u32}
    samples, gridWidth:     u32
    bits, channels, colors: u32
    perChannel:             u32
}

#[Swag.Shader.Compute(8, 8)]
private func packedCurveShader(push: PackedCurvePush)
{
    let id = Swag.Shader.globalInvocationId()
    if id.x >= push.gridWidth
    {
        return
    }

    let word  = id.y * push.gridWidth + id.x
    let lanes = 32 / push.bits
    let first = word * lanes
    if first >= push.samples
    {
        return
    }

    let original = push.source[word]
    let mask     = (1_u32 << push.bits) - 1
    var packed: u32
    for lane in lanes
    {
        let shift     = lane * push.bits
        let sample    = (original >> shift) & mask
        let channel   = (first + lane) % push.channels
        let isColor   = channel < push.colors
        let offset    = isColor and push.perChannel != 0 ? channel * (mask + 1) : 0
        let pair      = push.curve[offset + sample]
        let converted = isColor ? pair & mask : pair >> 16
        packed |= converted << shift
    }

    push.target[word] = packed
}

// One word per input code. The low half is the color result, the high half
// is the alpha result. One curve is shared by all colors, or the curves
// follow the packed color order. The first curve always carries the alpha result.
internal impl Image
{
    mtd applyPackedCurveGpu(table: [..] const u32, device: Gpu.IDevice) fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        var image = try .mappedPackedCurveGpu(table, device)
        .applyWorkingImage(ref image)
    }

    mtd const mappedPackedCurveGpu(table: [..] const u32, device: Gpu.IDevice, perChannel = false)->Image fail
        where waits
    {
        let bits     = .pixelFormat.bitDepth()
        let channels = cast(u32, .pixelFormat.channels())
        let pixels   = .byteCount / .bytesPerPixel
        let colors   = .pixelFormat.isGrayscale() ? 1_u32 : 3_u32
        let curves   = perChannel ? colors : 1_u32
        Swag.assert((bits == 8 or bits == 16) and table.count == cast(u64, curves) << bits)
        let curve = try createImageComputeBuffer(device, table.count * #sizeof(u32), Slice.asBytes(table))
        defer releaseImageComputeBuffer(device, curve)

        let source = .pixels.toSlice()
        let input  = try uploadPackedComputeSource(device, source)
        defer releaseImageComputeBuffer(device, input)

        let words     = cast(u32, (source.count + 3) / 4)
        let gridWidth = Math.min(words, 4096_u32)
        let rows      = (words + gridWidth - 1) / gridWidth
        let push      = PackedCurvePush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                        curve: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(curve.descriptor),
                                        samples: cast(u32, pixels) * channels,
                                        gridWidth: gridWidth, bits: bits, channels: channels, colors: colors,
                                        perChannel: perChannel ? 1 : 0}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->PackedCurvePush
        {
            var args = push
            args.target = target
            return args
        }

        var image = Image.create(.width, .height, .pixelFormat)
        image.colorEncoding = .colorEncoding
        try image.writePackedCompute(Swag.Shader.of!{PackedCurvePush, .Compute}(packedCurveShader), bind, gridWidth, rows, device)
        return #move image
    }
}
