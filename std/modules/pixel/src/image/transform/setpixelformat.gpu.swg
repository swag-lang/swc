#global #[Swag.StrictSafety]

using Core

private struct ConvertByteFormatPush
{
    source:            Gpu.Canvas.ConstElements!{u32}
    ties:              Gpu.Canvas.ConstElements!{u32}
    target:            Gpu.Canvas.Elements!{u32}
    straightTable:     u32
    sourcePixelBytes:  u32
    targetPixelBytes:  u32
    byteCount:         u32
    gridWidth:         u32
    sourceBlueFirst:   u32
    targetBlueFirst:   u32
    premultipliedGray: u32
    identity:          u32
}

private func readByteFormatPixel(push: ConvertByteFormatPush, pixel: u32)->u32
{
    let at = pixel * push.sourcePixelBytes
    let shift = (at % 4) * 8
    let first = push.source[at / 4]
    var word = first >> shift
    if at % 4 + push.sourcePixelBytes > 4
    {
        word |= push.source[at / 4 + 1] << (32 - shift)
    }
    return word
}

private func convertByteFormatPixel(push: ConvertByteFormatPush, pixel: u32)->u32
{
    let word = readByteFormatPixel(push, pixel)
    let sourceGray = push.sourcePixelBytes <= 2
    var alpha = 255_u32
    var red, green, blue: u32
    if sourceGray
    {
        red = word & 255
        green, blue = red
        if push.sourcePixelBytes == 2
        {
            alpha = (word >> 8) & 255
        }
    }
    else
    {
        red   = word & 255
        green = (word >> 8) & 255
        blue  = (word >> 16) & 255
        if push.sourceBlueFirst != 0
        {
            let first = red
            red  = blue
            blue = first
        }
        if push.sourcePixelBytes == 4
        {
            alpha = word >> 24
        }
    }

    if push.straightTable != 0
    {
        red = convertAlphaByte(red, alpha, push.straightTable)
        green = sourceGray ? red : convertAlphaByte(green, alpha, push.straightTable)
        blue  = sourceGray ? red : convertAlphaByte(blue, alpha, push.straightTable)
    }
    else if push.premultipliedGray != 0 and alpha == 0
    {
        // The native logical conversion writes zero for an uncovered associated gray sample.
        red, green, blue = 0
    }

    if push.targetPixelBytes <= 2
    {
        let gray = sourceGray ? red : byteLuminanceLevel(red, green, blue, push.ties)
        return gray | (alpha << 8)
    }

    if push.targetBlueFirst != 0
    {
        let first = red
        red  = blue
        blue = first
    }
    return red | (green << 8) | (blue << 16) | (alpha << 24)
}

#[Swag.Shader.Compute(8, 8)]
private func convertByteFormatShader(push: ConvertByteFormatPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let word   = cell.y * push.gridWidth + cell.x
    let offset = word * 4
    if offset >= push.byteCount
    {
        return
    }
    if push.identity != 0
    {
        push.target[word] = push.source[word]
        return
    }
    if push.targetPixelBytes == 4
    {
        push.target[word] = convertByteFormatPixel(push, word)
        return
    }

    // A word can contain samples from several destination pixels. Only this
    // invocation writes the word, even when a 24-bit pixel spans two words.
    var result: u32
    var lastPixel = Swag.U32.Max
    var converted: u32
    for lane in 4_u32
    {
        let at = offset + lane
        if at >= push.byteCount
        {
            break
        }
        let pixel = at / push.targetPixelBytes
        if pixel != lastPixel
        {
            converted = convertByteFormatPixel(push, pixel)
            lastPixel = pixel
        }
        let byte = (converted >> (8 * (at % push.targetPixelBytes))) & 255
        result |= byte << (8 * lane)
    }
    push.target[word] = result
}

private func buildStraightGray8Table()->[65536] u8
{
    var result: #returntype
    for alpha in 1 until 256
    {
        let opacity = cast(f32, alpha) / 255.0
        for gray in 256
        {
            // The native gray store evaluates luminance even for equal channels.
            // That can round differently from the RGB association lookup at a tie.
            let light = (cast(f32, gray) / 255.0) / opacity
            var stored: [1] u8
            writePixelValue(stored, .Gray8, {light, light, light, opacity})
            result[(alpha << 8) | gray] = stored[0]
        }
    }
    return result
}

private const StraightGray8Table = #run buildStraightGray8Table()

private func byteConversionBlueFirst(format: PixelFormat)->u32
{
    return format == .BGR8 or format == .BGRA8 ? 1 : 0
}

public impl Image
{
    // Converts the packed format and returns the compute placement used.
    //
    // Cpu and Auto use the eager implementation. Gpu supports the packed byte color matrix
    // and straight 8/16-bit conversion between RGB formats or from a gray source. It preserves
    // native integer rounding and the source encoding. Premultiplied color reduction to gray
    // and conversion of non-gray 16-bit samples to gray need CPU placement.
    // The hardware compute device is borrowed when supplied. Failure preserves the input.
    mtd convertTo(newPf: PixelFormat, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .convertTo(newPf)
            return .Cpu
        }

        var result = try .convertedIntegerOnHardware(newPf, device)
        .applyWorkingImage(ref result)
        return .Gpu
    }

    // Returns a converted copy and the compute placement used, with source metadata.
    mtd const convertedTo(newPf: PixelFormat, placement: Swag.ComputePlacement,
                          device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu
        {
            return {.convertedTo(newPf), .Cpu}
        }

        var result = try .convertedIntegerOnHardware(newPf, device)
        result.metadata = .metadata
        return {#move result, .Gpu}
    }

    // Returns a sample-converted copy and the compute placement used.
    // The GPU supports the same integer formats as the fallible [[Pixel.Image.convertedTo]].
    mtd const convertedSamplesTo(newPf: PixelFormat, placement: Swag.ComputePlacement,
                                 device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu
        {
            return {.convertedSamplesTo(newPf), .Cpu}
        }

        return try .convertedTo(newPf, placement, device)
    }
}

impl Image
{
    private mtd const checkByteFormatConversion(newPf: PixelFormat) fail
    {
        try .checkPixelMapCompute()
        if .pixelFormat.bitDepth() != 8 or not newPf.isPacked() or newPf.bitDepth() != 8
        {
            fail ImageProcessingError{"GPU format conversion needs packed RGB or gray byte formats"}
        }
        if .alphaMode == .Premultiplied and not .pixelFormat.isGrayscale() and newPf.isGrayscale()
        {
            fail ImageProcessingError{"Premultiplied RGB reduction to gray needs CPU placement"}
        }

        let targetBytes = .byteCount / .bytesPerPixel * (newPf.bitsPerPixel() / 8)
        if targetBytes > ImageMapStorageBytes
        {
            fail ImageProcessingError{"GPU format conversion exceeds the compute storage limit"}
        }
    }

    private mtd const checkIntegerFormatConversion(newPf: PixelFormat) fail
    {
        if .pixelFormat.bitDepth() == 8 and newPf.bitDepth() == 8
        {
            try .checkByteFormatConversion(newPf)
            return
        }

        try .checkPixelMapCompute()
        if not newPf.isPacked() or .pixelFormat.isFloat() or newPf.isFloat() or .alphaMode != .Straight
        {
            fail ImageProcessingError{"GPU 16-bit integer conversion needs straight packed integer formats"}
        }
        if not .pixelFormat.isGrayscale() and newPf.isGrayscale()
        {
            fail ImageProcessingError{"GPU conversion to gray from wider color needs CPU placement"}
        }

        let targetBytes = .byteCount / .bytesPerPixel * (newPf.bitsPerPixel() / 8)
        if targetBytes > ImageMapStorageBytes
        {
            fail ImageProcessingError{"GPU format conversion exceeds the compute storage limit"}
        }
    }

    private mtd const convertedIntegerOnHardware(newPf: PixelFormat, device: maybe *Gpu.VulkanDevice)->Image fail
        where waits
    {
        try .checkIntegerFormatConversion(newPf)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image format conversion needs a hardware compute device"}
            }
            return try .convertIntegerOnDevice(newPf, borrowed)
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return try .convertIntegerOnDevice(newPf, owned)
    }

    internal mtd const convertedIntegerFormatGpu(newPf: PixelFormat, device: Gpu.IDevice)->Image fail
        where waits
    {
        try .checkIntegerFormatConversion(newPf)
        var result = try .convertIntegerOnDevice(newPf, device)
        result.metadata = .metadata
        return #move result
    }

    private mtd const convertIntegerOnDevice(newPf: PixelFormat, device: Gpu.IDevice)->Image fail
        where waits
    {
        var result = Image.create(.width, .height, newPf, alphaMode: .convertedAlphaAssociation(newPf))
        result.colorEncoding = .colorEncoding

        let size      = .byteCount
        let fullWords = size & ~3_u64
        let source    = .pixels.toSlice()
        let input     = try createImageComputeBuffer(device, (size + 3) & ~3_u64, source[until fullWords])
        defer releaseImageComputeBuffer(device, input)
        if fullWords < size
        {
            var tail: [4] u8
            Slice.copy(tail[until size - fullWords], source[fullWords to])
            try device.writeBuffer(input.handle, fullWords, tail)
        }

        if .pixelFormat.bitDepth() == 16 or newPf.bitDepth() == 16
        {
            try result.writeIntegerFormatGpu(me, input.descriptor, device)
            return #move result
        }

        let words = cast(u32, (result.byteCount + 3) / 4)
        var push = ConvertByteFormatPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                         sourcePixelBytes: .bytesPerPixel, targetPixelBytes: result.bytesPerPixel,
                                         byteCount: cast(u32, result.byteCount), gridWidth: Math.min(words, 4096_u32),
                                         sourceBlueFirst: byteConversionBlueFirst(.pixelFormat), targetBlueFirst: byteConversionBlueFirst(newPf),
                                         premultipliedGray: .alphaMode == .Premultiplied and .pixelFormat.isGrayscale() ? 1_u32 : 0_u32,
                                         identity: newPf == .pixelFormat ? 1_u32 : 0_u32}
        var ties, table: ImageComputeBuffer
        defer if ties.handle.id { releaseImageComputeBuffer(device, ties) }
        defer if table.handle.id { releaseImageComputeBuffer(device, table) }
        if newPf.isGrayscale() and not .pixelFormat.isGrayscale()
        {
            let nativeTies = byteLumaTies(forGrayStorage: true)
            let bytes = Slice.asBytes(nativeTies)
            ties = try createImageComputeBuffer(device, bytes.count, bytes)
            push.ties = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(ties.descriptor)
        }
        if .alphaMode == .Premultiplied and not newPf.hasAlpha()
        {
            if newPf == .Gray8
            {
                let gray = Slice.asBytes(StraightGray8Table)
                table = try createImageComputeBuffer(device, gray.count, gray)
            }
            else
            {
                table = try createStraightAlphaComputeBuffer(device)
            }
            push.straightTable = table.descriptor.index
        }

        let rows = (words + push.gridWidth - 1) / push.gridWidth
        let bind = func|ref push|(target: Gpu.Canvas.Elements!{u32})->ConvertByteFormatPush
        {
            var args = push
            args.target = target
            return args
        }

        try result.writePackedCompute(Swag.Shader.of!{ConvertByteFormatPush}(convertByteFormatShader), bind, push.gridWidth, rows, device)
        return #move result
    }
}
