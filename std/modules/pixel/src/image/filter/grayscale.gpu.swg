#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Converts an image to grayscale with the requested placement and returns the processor used.
    //
    // Cpu and Auto use the eager operation. Gpu supports straight RGB8, BGR8, RGBA8 and BGRA8
    // with the native byte weights and rounding. Nonzero blends on straight RGB16 and RGBA16,
    // or premultiplied RGBA8, BGRA8, RGBA16, GrayAlpha8 and GrayAlpha16, match the native sample
    // codes and require strict float32 controls. Straight RGBF32 and RGBAF32 match the native values
    // for color samples in [-1, 1] and require strict float32 controls for nonzero blends.
    // Straight Gray and GrayAlpha at 8 or 16 bits keep their samples without a dispatch.
    // Alpha samples and metadata are preserved. A zero blend leaves the original samples intact.
    // Gpu requires a hardware compute device. Failure leaves the image unchanged.
    mtd grayscale(factor: f32, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .grayscale(factor)
            return .Cpu
        }

        let amount = try .checkedGrayscaleAmount(factor)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Grayscale conversion needs a hardware compute device"}
            }

            try .grayscaleOnDevice(borrowed, amount)
            return .Gpu
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        try .grayscaleOnDevice(owned, amount)
        return .Gpu
    }
}

internal const ByteGrayscaleMaxSide = 8 * 65535
internal const ByteGrayscaleTableBytes = 256_u64 * 256

private struct GrayscalePush
{
    pixels:  Gpu.Canvas.Elements!{u32}
    source:  Gpu.Canvas.ConstElements!{u32}
    width:   u32
    height:  u32
    weight0: u32
    weight2: u32
    mapped:  u32
    table:   Gpu.Canvas.ConstElements!{u32}
}

private func grayscaleByteColor(word, weight0, weight2, mapped: u32, table: Gpu.Canvas.ConstElements!{u32})->u32
{
    let low   = word & 255
    let mid   = (word >> 8) & 255
    let high  = (word >> 16) & 255
    let gray  = (low * weight0 + mid * GrayGreenWeight + high * weight2) >> 8
    var result = gray * 0x0001_0101_u32
    if mapped != 0
    {
        let first = gray * 256
        let a = first + low
        let b = first + mid
        let c = first + high
        let mappedLow  = (table[a / 4] >> (8 * (a % 4))) & 255
        let mappedMid  = (table[b / 4] >> (8 * (b % 4))) & 255
        let mappedHigh = (table[c / 4] >> (8 * (c % 4))) & 255
        result = mappedLow | (mappedMid << 8) | (mappedHigh << 16)
    }

    return (word & 0xFF00_0000_u32) | result
}

#[Swag.Shader.Compute(8, 8)]
private func grayscaleShader!{SeparateSource: bool = false}(push: GrayscalePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x < push.width and cell.y < push.height
    {
        let index = cell.y * push.width + cell.x
        #static if SeparateSource
        {
            let word = push.source[index]
        }
        else
        {
            let word = push.pixels[index]
        }
        push.pixels[index] = grayscaleByteColor(word, push.weight0, push.weight2, push.mapped, push.table)
    }
}

internal func uploadByteGrayscaleTable(device: Gpu.IDevice, amount: f32)->ImageComputeBuffer fail
{
    if amount == 1
    {
        return ImageComputeBuffer{}
    }

    var data: Array!{u8}
    data.resize(ByteGrayscaleTableBytes)
    for gray in 256_u32
    {
        for sample in 256_u32
        {
            data[gray * 256 + sample] = blendPackedGray(cast(u8, sample), cast(u8, gray), amount)
        }
    }

    return try createImageComputeBuffer(device, data.count, data.toSlice(), .Storage)
}

private func byteGrayscalePush(format: PixelFormat, width, height: u32, table: Gpu.Descriptor)->GrayscalePush fail
{
    let blue = format == .BGR8 or format == .BGRA8
    var push = GrayscalePush{width: width, height: height,
                             weight0: blue ? GrayBlueWeight : GrayRedWeight, weight2: blue ? GrayRedWeight : GrayBlueWeight}
    if table.isValid()
    {
        push.table = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(table)
        push.mapped = 1
    }
    return push
}

internal func recordByteGrayscaleGpu(commands: *Gpu.CommandList, compute: *Gpu.ComputeContext,
                                     source, target, table: Gpu.Descriptor, format: PixelFormat, width, height: u32) fail
    where ends commands.commands
{
    var push = try byteGrayscalePush(format, width, height, table)
    push.source = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(source)
    push.pixels = try Gpu.Canvas.Elements!{u32}.fromDescriptor(target)
    try compute.dispatch(commands, grayscaleShader!{true}, push, width, height)
}

private struct GrayscaleRgbPush
{
    source:                  Gpu.Canvas.ConstElements!{u32}
    target:                  Gpu.Canvas.Elements!{u32}
    pixels, width:           u32
    weight0, weight2, mapped: u32
    table:                   Gpu.Canvas.ConstElements!{u32}
}

#[Swag.Shader.Compute(8, 8)]
private func grayscaleRgbShader(push: GrayscaleRgbPush)
{
    let cell = Swag.Shader.globalInvocationId()
    let group = cell.y * push.width + cell.x
    let first = group * 4
    if cell.x >= push.width or first >= push.pixels
    {
        return
    }

    var colors: [4] u32
    for lane in 4_u32 where first + lane < push.pixels
    {
        let pixel = readPackedRgb24(push.source, first + lane)
        colors[lane] = grayscaleByteColor(pixel, push.weight0, push.weight2, push.mapped, push.table)
    }
    writePackedRgbGroup(push.target, group, push.pixels - first, colors)
}

internal impl Image
{
    private mtd const checkedGrayscaleAmount(factor: f32)->f32 fail
    {
        let format = .pixelFormat
        let floating = format == .RGBF32 or format == .RGBAF32
        let premultiplied = .alphaMode == .Premultiplied and
                            (.hasFastByteAdjustment() or .hasPackedAlpha16() or format == .GrayAlpha8)
        if not (format.isNormalizedInteger() or floating) or (.alphaMode != .Straight and not premultiplied)
        {
            fail ImageProcessingError{"GPU grayscale requires straight packed integers, straight RGBF32 or RGBAF32, or premultiplied RGBA8, BGRA8, RGBA16, GrayAlpha8 or GrayAlpha16"}
        }

        let amount = Math.saturate(factor)
        if (premultiplied or floating or format.isGrayscale() or format.bitDepth() == 16) and not Math.isFinite(amount)
        {
            fail ImageProcessingError{"GPU grayscale requires a finite clamped blend factor"}
        }

        if format.isGrayscale() and not premultiplied
        {
            if not .isValid()
            {
                fail ImageProcessingError{"GPU grayscale requires valid packed pixels"}
            }
            return amount
        }

        try .checkPixelMapCompute()
        if format.bitDepth() == 8 and (.width > ByteGrayscaleMaxSide or .height > ByteGrayscaleMaxSide)
        {
            fail ImageProcessingError{"GPU grayscale exceeds the byte compute extent"}
        }

        if floating and amount != 0
        {
            let bytes = .pixels.toSlice()
            let size  = cast(u64, .bytesPerPixel)
            for pixel in .byteCount / size
            {
                for channel in 3_u64
                {
                    let bits = Slice.loadAt!{u32}(bytes, pixel * size + 4 * channel)
                    if (bits & 0x7FFF_FFFF_u32) > 0x3F80_0000_u32
                    {
                        fail ImageProcessingError{"GPU floating-point grayscale needs finite RGB samples in [-1, 1]"}
                    }
                }
            }
        }

        return amount
    }

    mtd grayscaleGpu(device: Gpu.IDevice, factor: f32 = 1) fail
        where lends me
        where waits
    {
        let amount = try .checkedGrayscaleAmount(factor)
        try .grayscaleOnDevice(device, amount)
    }

    private mtd grayscaleOnDevice(device: Gpu.IDevice, amount: f32) fail
        where lends me
        where waits
    {
        if amount == 0 or (.pixelFormat.isGrayscale() and .alphaMode == .Straight)
        {
            return
        }

        if .pixelFormat.isFloat()
        {
            try .grayscaleFloatGpu(device, amount)
            return
        }

        if .alphaMode == .Premultiplied
        {
            try .grayscalePremultipliedGpu(device, amount)
            return
        }

        if .pixelFormat.bitDepth() == 16
        {
            try .grayscaleWideGpu(device, amount)
            return
        }

        let table = try uploadByteGrayscaleTable(device, amount)
        defer if table.handle.id { releaseImageComputeBuffer(device, table) }
        let push = try byteGrayscalePush(.pixelFormat, cast(u32, .width), cast(u32, .height), table.descriptor)

        if not .pixelFormat.hasAlpha()
        {
            try .grayscaleRgbGpu(device, push)
            return
        }

        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->GrayscalePush
        {
            var parameters = push
            parameters.pixels = target
            return parameters
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{GrayscalePush, .Compute}(grayscaleShader!{false}), .pixels.toSlice(), bind, push.width, push.height)
    }

    private mtd grayscaleRgbGpu(device: Gpu.IDevice, color: GrayscalePush) fail
        where lends me
        where waits
    {
        let input = try uploadPackedComputeSource(device, .pixels.toSlice())
        defer releaseImageComputeBuffer(device, input)
        let pixels = color.width * color.height
        let groups = (pixels + 3) / 4
        let width = Math.min(groups, 4096_u32)
        let height = (groups + width - 1) / width
        let push = GrayscaleRgbPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                     pixels: pixels, width: width, weight0: color.weight0, weight2: color.weight2,
                                    mapped: color.mapped, table: color.table}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->GrayscaleRgbPush
        {
            var parameters = push
            parameters.target = target
            return parameters
        }
        try .writePackedCompute(Swag.Shader.of!{GrayscaleRgbPush, .Compute}(grayscaleRgbShader), bind, width, height, device)
    }
}
