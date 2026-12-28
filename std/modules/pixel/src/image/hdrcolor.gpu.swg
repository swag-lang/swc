#global #[Swag.StrictSafety]

using Core, Core.Errors

private struct HdrPackedPush
{
    source, table: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    samples, gridWidth: u32
    bits, blueFirst: u32
    matrix: Math.Matrix3x3
    scale: f32
}

private func readHdrPackedSample(push: HdrPackedPush, at: u32)->u32
{
    let slots = 32 / push.bits
    let mask  = (1_u32 << push.bits) - 1
    return (push.source[at / slots] >> ((at % slots) * push.bits)) & mask
}

#[Swag.Shader.Compute(8, 8)]
private func decodeHdrGrayImage(push: HdrPackedPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let word = cell.y * push.gridWidth + cell.x
    let first = word * 2
    if first >= push.samples
    {
        return
    }

    let low = push.table[readHdrPackedSample(push, first)]
    let high = first + 1 < push.samples ? push.table[readHdrPackedSample(push, first + 1)] : 0_u32
    push.target[word] = low | (high << 16)
}

private func decodeHdrColorSample(push: HdrPackedPush, index: u32)->u32
{
    let pixel = index / 3 * 3
    let red   = readHdrPackedSample(push, pixel + push.blueFirst * 2)
    let green = readHdrPackedSample(push, pixel + 1)
    let blue  = readHdrPackedSample(push, pixel + (1 - push.blueFirst) * 2)
    let r = cast #bit(f32, push.table[red])
    let g = cast #bit(f32, push.table[green])
    let b = cast #bit(f32, push.table[blue])
    let channel = index % 3
    let light = push.matrix.m[0, channel] * r + push.matrix.m[1, channel] * g + push.matrix.m[2, channel] * b
    return floatToHalfBits(light * push.scale)
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func decodeHdrPqImage(push: HdrPackedPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let word = cell.y * push.gridWidth + cell.x
    let first = word * 2
    if first >= push.samples
    {
        return
    }

    let low = decodeHdrColorSample(push, first)
    let high = first + 1 < push.samples ? decodeHdrColorSample(push, first + 1) : 0_u32
    push.target[word] = low | (high << 16)
}

public impl HdrColor
{
    // Converts a packed integer image with the selected processor and reports the placement used.
    // GPU grayscale accepts PQ and HLG. RGB and BGR accept PQ and require strict float32 controls.
    // Both keep native linear half-float samples and the source metadata. Failure keeps the source.
    mtd const convert(image: *Image, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends image
        where ends image
        where waits
    {
        if placement != .Gpu
        {
            .convert(image)
            return .Cpu
        }

        try .checkHdrPackedGpu(image)
        var result: Image
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"HDR conversion needs a hardware compute device"}
            }
            result = try .convertHdrPackedGpu(image, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            result = try .convertHdrPackedGpu(image, owned)
        }
        result.metadata = #move image.metadata
        deref image = #move result
        return .Gpu
    }
}

internal impl HdrColor
{
    mtd const checkHdrPackedGpu(image: *const Image) fail
    {
        try image.checkPixelMapCompute()
        let channels = cast(u64, image.pixelFormat.channels())
        if not image.pixelFormat.isNormalizedInteger() or image.pixelFormat.hasAlpha() or
           (not image.pixelFormat.isGrayscale() and .transfer != .Pq)
        {
            fail UnsupportedFormatError{"GPU HDR conversion accepts integer grayscale and PQ RGB without alpha"}
        }
        if cast(u64, image.width) * cast(u64, image.height) > ImageMapStorageBytes / (2 * channels)
        {
            fail ImageProcessingError{"The linear HDR output exceeds the compute storage limit"}
        }
    }

    mtd const convertHdrPackedGpu(image: *const Image, device: Gpu.IDevice)->Image fail
        where waits
    {
        try .checkHdrPackedGpu(image)
        let gray = image.pixelFormat.isGrayscale()
        if not gray and not supportsWeightedResizeFloat(device)
        {
            fail ImageProcessingError{"PQ RGB conversion requires strict 32-bit floating-point controls"}
        }

        let bits = image.pixelFormat.bitDepth()
        var table: Array!{u32}
        table.resize(1_u32 << bits)
        for ref entry, index in table
        {
            let code = bits == 8 ? index * 257 : index
            let value = cast(f32, code) / 65535.0
            deref entry = gray ? cast(u32, floatToHalf(.toLinear({value, value, value}).y)) : cast #bit(u32, .lightOf(value))
        }
        let lut = try createImageComputeBuffer(device, table.count * #sizeof(u32), Slice.asBytes(table.toSlice()))
        defer releaseImageComputeBuffer(device, lut)

        let source = image.pixels.toSlice()
        let aligned = source.count & ~3_u64
        let input = try createImageComputeBuffer(device, (source.count + 3) & ~3_u64, source[until aligned])
        defer releaseImageComputeBuffer(device, input)
        if aligned < source.count
        {
            var tail: [4] u8
            Slice.copy(tail[until source.count - aligned], source[aligned to])
            try device.writeBuffer(input.handle, aligned, tail)
        }

        var result = Image.create(image.width, image.height, gray ? .GrayF16 : .RGBF16)
        let words = cast(u32, (result.byteCount + 3) / 4)
        let gridWidth = Math.min(words, 4096_u32)
        let rows = (words + gridWidth - 1) / gridWidth
        var push = HdrPackedPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                 table: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(lut.descriptor),
                                 samples: cast(u32, result.byteCount / 2), gridWidth: gridWidth,
                                 bits: bits, blueFirst: image.pixelFormat == .BGR8 ? 1 : 0,
                                 matrix: .toSrgb, scale: .scale}
        let bind = func|ref push|(target: Gpu.Canvas.Elements!{u32})->HdrPackedPush
        {
            var args = push
            args.target = target
            return args
        }

        let shader = gray ? Swag.Shader.of!{HdrPackedPush}(decodeHdrGrayImage) : Swag.Shader.of!{HdrPackedPush}(decodeHdrPqImage)
        try result.writePackedCompute(shader, bind, gridWidth, rows, device)
        result.setColorEncoding(.Linear)
        return #move result
    }
}
