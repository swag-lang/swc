#global #[Swag.StrictSafety]

using Core

internal func createStraightAlphaComputeBuffer(device: Gpu.IDevice)->ImageComputeBuffer fail
{
    let data = Slice.asBytes(PackedPixel.StraightAlpha8Table)
    return try createImageComputeBuffer(device, data.count, data)
}

private struct AssociateAlphaPush
{
    pixels:        Gpu.Canvas.Elements!{u32}
    width, height: u32
    table:         u32
}

internal func convertAlphaByte(sample, alpha: u32, table: u32)->u32
{
    if table == 0
    {
        return (sample * alpha + 127) / 255
    }
    let index = alpha * 256 + sample
    let values = Swag.Shader.readBuffer!{u32}(0, 2, table)
    #[Swag.Trusted("Two byte samples address the uploaded 256 by 256 table")]
    {
        return (values[index / 4] >> (8 * (index % 4))) & 255
    }
}

#[Swag.Shader.Compute(8, 8)]
private func convertAlphaImageShader(push: AssociateAlphaPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }
    let index = cell.y * push.width + cell.x
    let pixel = push.pixels[index]
    let alpha = pixel >> 24
    let first  = convertAlphaByte(pixel & 255, alpha, push.table)
    let second = convertAlphaByte((pixel >> 8) & 255, alpha, push.table)
    let third  = convertAlphaByte((pixel >> 16) & 255, alpha, push.table)
    push.pixels[index] = first | (second << 8) | (third << 16) | (alpha << 24)
}

// Gray storage applies native luminance after unassociation. Build the map from
// the same logical read and write, including the native tie rules.
private func makeStraightGrayAlphaTable()->[65_536] u8
{
    var table: #returntype
    for index in table.count
    {
        var pixel = [cast(u8, index % 256), cast(u8, index / 256)]
        let logical = readLogicalPixelValue(pixel, .GrayAlpha8, .Premultiplied)
        writeLogicalPixelValue(pixel, .GrayAlpha8, .Straight, logical)
        table[index] = pixel[0]
    }
    return table
}

private const StraightGrayAlphaTable = #run makeStraightGrayAlphaTable()

private struct AssociateGrayAlphaPush
{
    source:                    Gpu.Canvas.ConstElements!{u32}
    target:                    Gpu.Canvas.Elements!{u32}
    words, width, table:       u32
    replaceZero, replacement:  u32
}

#[Swag.Shader.Compute(8, 8)]
private func convertGrayAlphaImageShader(push: AssociateGrayAlphaPush)
{
    let cell = Swag.Shader.globalInvocationId()
    let word = cell.y * push.width + cell.x
    if cell.x >= push.width or word >= push.words
    {
        return
    }

    let source = push.source[word]
    var target = source & 0xFF00_FF00_u32
    for lane in 2_u32
    {
        let shift = 16 * lane
        let gray = (source >> shift) & 255
        let alpha = (source >> (shift + 8)) & 255
        let result = alpha == 0 and push.replaceZero != 0 ? push.replacement : convertAlphaByte(gray, alpha, push.table)
        target |= result << shift
    }
    push.target[word] = target
}

public impl Image
{
    // Converts alpha association and returns the processor used.
    //
    // Gpu accepts RGBA8, BGRA8, GrayAlpha8, RGBA16 and GrayAlpha16. The 16-bit formats
    // require strict 32-bit floating-point controls for an association change. The alpha
    // samples and metadata are preserved. Failed processing leaves the image intact.
    mtd convertAlphaTo(newMode: AlphaMode, placement: Swag.ComputePlacement,
                       device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .convertAlphaTo(newMode)
            return .Cpu
        }
        try .checkAlphaGpu()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Alpha conversion needs a hardware compute device"}
            }
            try .convertPackedAlpha(newMode, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .convertPackedAlpha(newMode, owned)
        }
        return .Gpu
    }

    // Returns a copy with the requested alpha association and the processor used.
    mtd const convertedAlphaTo(newMode: AlphaMode, placement: Swag.ComputePlacement,
                                device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement == .Gpu
        {
            try .checkAlphaGpu()
        }
        var image = deref me
        let actual = try image.convertAlphaTo(newMode, placement, device)
        return {#move image, actual}
    }
}

impl Image
{
    internal mtd const checkAlphaGpu() fail
    {
        try .checkPixelMapCompute()
        if .hasPackedAlpha16()
        {
            return
        }

        if (not .hasFastByteAdjustment() and .pixelFormat != .GrayAlpha8) or .width > 8 * 65535 or .height > 8 * 65535
        {
            fail ImageProcessingError{"GPU alpha conversion needs RGBA8, BGRA8, GrayAlpha8, RGBA16 or GrayAlpha16 within the compute extent"}
        }
    }

    internal mtd convertAlphaGpu(newMode: AlphaMode, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkAlphaGpu()
        try .convertPackedAlpha(newMode, device)
    }

    private mtd convertPackedAlpha(newMode: AlphaMode, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        if newMode == .alphaMode
        {
            return
        }

        if .hasPackedAlpha16()
        {
            try .transformPackedAlpha16Gpu(newMode == .Straight ? .Unassociate : .Associate, device)
            .alphaMode = newMode
            return
        }

        if .pixelFormat == .GrayAlpha8
        {
            try .convertGrayAlphaGpu(newMode, device)
            .alphaMode = newMode
            return
        }

        var table: ImageComputeBuffer
        defer if table.handle.id { releaseImageComputeBuffer(device, table) }
        if newMode == .Straight
        {
            table = try createStraightAlphaComputeBuffer(device)
        }
        let width  = cast(u32, .width)
        let height = cast(u32, .height)
        let index  = table.descriptor.index
        let bind = func|width, height, index|(pixels: Gpu.Canvas.Elements!{u32})->AssociateAlphaPush => {pixels, width, height, index}
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{AssociateAlphaPush}(convertAlphaImageShader), .pixels.toSlice(), bind, width, height)
        .alphaMode = newMode
    }

    internal mtd convertGrayAlphaGpu(newMode: AlphaMode, device: Gpu.IDevice, zeroColor: maybe *const u8 = null) fail
        where lends me
        where waits
    {
        let input = try uploadPackedComputeSource(device, .pixels.toSlice())
        defer releaseImageComputeBuffer(device, input)
        var table: ImageComputeBuffer
        defer if table.handle.id { releaseImageComputeBuffer(device, table) }
        if newMode == .Straight
        {
            let data = Slice.asBytes(StraightGrayAlphaTable)
            table = try createImageComputeBuffer(device, data.count, data)
        }

        let words = cast(u32, (.byteCount + 3) / 4)
        let width = Math.min(words, 4096_u32)
        let height = (words + width - 1) / width
        let replacement = zeroColor ? cast(u32, deref zeroColor) : 0_u32
        let push = AssociateGrayAlphaPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                         words: words, width: width, table: table.descriptor.index,
                                         replaceZero: zeroColor ? 1 : 0, replacement: replacement}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->AssociateGrayAlphaPush
        {
            var parameters = push
            parameters.target = target
            return parameters
        }
        try .writePackedCompute(Swag.Shader.of!{AssociateGrayAlphaPush, .Compute}(convertGrayAlphaImageShader),
                               bind, width, height, device)
    }
}
