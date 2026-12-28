#global #[Swag.StrictSafety]

using Core

private struct PlanarRgbPush
{
    luma, blue, red, alpha:                  Gpu.Canvas.ConstElements!{u32}
    target:                                 Gpu.Canvas.Elements!{u32}
    width, height, chromaWidth, chromaHeight: u32
    lumaStride, chromaStride, alphaStride:    u32
    gridWidth, bytes, halfWidth, halfHeight:  u32
    factors:                                YuvConversionFactors
}

private func yuvPlaneByte(plane: Gpu.Canvas.ConstElements!{u32}, offset: u32)->s32
{
    return cast(s32, (plane[offset / 4] >> (8 * (offset % 4))) & 255)
}

private func reconstructChroma(plane: Gpu.Canvas.ConstElements!{u32}, x, y: u32, push: PlanarRgbPush)->s32
{
    if push.halfWidth == 0
    {
        return yuvPlaneByte(plane, y * push.chromaStride + x)
    }
    let nearX = x / 2
    let farX  = x & 1 != 0 ? Swag.min(nearX + 1, push.chromaWidth - 1) : nearX - Swag.min(nearX, 1_u32)
    let nearY = push.halfHeight != 0 ? y / 2 : y
    let row   = nearY * push.chromaStride
    let middle = yuvPlaneByte(plane, row + nearX) * 3 + yuvPlaneByte(plane, row + farX)
    if push.halfHeight == 0
    {
        return (middle + 2) >> 2
    }
    let farY   = y & 1 != 0 ? Swag.min(nearY + 1, push.chromaHeight - 1) : nearY - Swag.min(nearY, 1_u32)
    let other  = farY * push.chromaStride
    return (middle * 3 + yuvPlaneByte(plane, other + nearX) * 3 + yuvPlaneByte(plane, other + farX) + 8) >> 4
}

private func planarRgbWord(index: u32, push: PlanarRgbPush)->u32
{
    let x = index % push.width
    let y = push.height - 1 - index / push.width
    let f = push.factors
    let luma = yuvPlaneByte(push.luma, y * push.lumaStride + x)
    let cb   = reconstructChroma(push.blue, x, y, push) - 128
    let cr   = reconstructChroma(push.red, x, y, push) - 128
    let scaled = Swag.max(luma - f.lumaOffset, 0) * f.lumaScale
    let side   = scaled * f.sideLuma + f.sideBias
    let red   = cast(u32, Math.clamp((side + f.redCr * cr) >> 8, 0, 255))
    let green = cast(u32, Math.clamp((scaled + f.greenCb * cb + f.greenCr * cr + 128) >> 8, 0, 255))
    let blue  = cast(u32, Math.clamp((side + f.blueCb * cb) >> 8, 0, 255))
    let alpha = push.alphaStride != 0 ? cast(u32, yuvPlaneByte(push.alpha, y * push.alphaStride + x)) : 0_u32
    return red | (green << 8) | (blue << 16) | (alpha << 24)
}

#[Swag.Shader.Compute(8, 8)]
private func convertPlanarYuvShader(push: PlanarRgbPush)
{
    let cell = Swag.Shader.globalInvocationId()
    let word = cell.y * push.gridWidth + cell.x
    let at = word * 4
    if cell.x >= push.gridWidth or at >= push.bytes
    {
        return
    }
    if push.alphaStride != 0
    {
        push.target[word] = planarRgbWord(word, push)
        return
    }

    // One writer owns the whole output word, even when it crosses two RGB pixels.
    let pixel = at / 3
    let lane = at % 3
    var result = planarRgbWord(pixel, push) >> (lane * 8)
    if at + (3 - lane) < push.bytes
    {
        result |= planarRgbWord(pixel + 1, push) << ((3 - lane) * 8)
    }
    push.target[word] = result
}

public impl YuvPlanarView
{
    // Converts the visible planes to an RGB8 target and returns the processor used.
    // Cpu and Auto use the native conversion. Gpu preserves its exact fixed-point
    // chroma upsampling and color matrix and requires a compatible hardware adapter.
    mtd const convertToRgb(target: *Image, placement: Swag.ComputePlacement,
                           device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where ends target
        where lends target
        where target apart from me
        where waits
    {
        return try .convertPlanarOn(target, false, placement, device)
    }

    // Converts the planes to RGB8 or straight RGBA8 and returns the processor used.
    // A compatible destination retains its storage, encoding and metadata.
    // Failed GPU conversion leaves the destination unchanged.
    mtd const convertToImage(target: *Image, placement: Swag.ComputePlacement,
                             device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where ends target
        where lends target
        where target apart from me
        where waits
    {
        return try .convertPlanarOn(target, true, placement, device)
    }
}

impl YuvPlanarView
{
    private mtd const convertPlanarOn(target: *Image, keepAlpha: bool, placement: Swag.ComputePlacement,
                                     device: maybe *Gpu.VulkanDevice)->Swag.ComputePlacement fail
        where ends target
        where lends target
        where target apart from me
        where waits
    {
        if placement != .Gpu
        {
            if keepAlpha { .convertToImage(target) }
            else { .convertToRgb(target) }
            return .Cpu
        }
        try .checkPlanarYuvGpu(keepAlpha)
        var result: Image
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Planar YUV conversion needs a hardware compute device"}
            }
            result = try .planarImageGpu(keepAlpha, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            result = try .planarImageGpu(keepAlpha, owned)
        }
        if target.isValid() and target.width == result.width and target.height == result.height and
           target.pixelFormat == result.pixelFormat and target.alphaMode == result.alphaMode
        {
            Slice.copy(target.pixels.toSlice(), result.pixels.toSlice())
        }
        else
        {
            deref target = #move result
        }
        return .Gpu
    }

    private mtd const checkPlanarYuvGpu(keepAlpha: bool) fail
    {
        if not .isValidLayout()
        {
            fail ImageProcessingError{"YUV planar view has an invalid layout"}
        }
        let withAlpha = keepAlpha and .alpha != null
        let width  = cast(u64, .width)
        let height = cast(u64, .height)
        let chromaWidth  = cast(u64, .chromaWidth())
        let chromaHeight = cast(u64, .chromaHeight())
        let channels = withAlpha ? 4_u64 : 3_u64
        if width * height > ImageMapStorageBytes / channels or
           .lumaStride > ImageMapStorageBytes or .chromaStride > ImageMapStorageBytes or
           (height - 1) * .lumaStride + width > ImageMapStorageBytes or
           (chromaHeight - 1) * .chromaStride + chromaWidth > ImageMapStorageBytes or
           (withAlpha and (.alphaStride > ImageMapStorageBytes or (height - 1) * .alphaStride + width > ImageMapStorageBytes))
        {
            fail ImageProcessingError{"Planar YUV conversion exceeds the compute buffer limit"}
        }
    }

    internal mtd const planarImageGpu(keepAlpha: bool, device: Gpu.IDevice)->Image fail
        where waits
    {
        try .checkPlanarYuvGpu(keepAlpha)
        let width  = cast(u64, .width)
        let height = cast(u64, .height)
        let chromaWidth  = cast(u64, .chromaWidth())
        let chromaHeight = cast(u64, .chromaHeight())
        let withAlpha = keepAlpha and .alpha != null
        let lumaBytes   = (height - 1) * .lumaStride + width
        let chromaBytes = (chromaHeight - 1) * .chromaStride + chromaWidth
        let luma = try uploadYuvPlane(device, .luma[until lumaBytes])
        defer releaseImageComputeBuffer(device, luma)
        let blue = try uploadYuvPlane(device, .chromaB[until chromaBytes])
        defer releaseImageComputeBuffer(device, blue)
        let red = try uploadYuvPlane(device, .chromaR[until chromaBytes])
        defer releaseImageComputeBuffer(device, red)
        var alpha: ImageComputeBuffer
        defer if alpha.handle.id { releaseImageComputeBuffer(device, alpha) }
        var alphaView: Gpu.Canvas.ConstElements!{u32}
        if withAlpha
        {
            let plane = unwrap .alpha
            alpha = try uploadYuvPlane(device, plane[until (height - 1) * .alphaStride + width])
            alphaView = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(alpha.descriptor)
        }

        var result = Image.create(.width, .height, withAlpha ? .RGBA8 : .RGB8)
        let size = result.byteCount
        let wordCount = cast(u32, (size + 3) / 4)
        let gridWidth  = Swag.min(wordCount, 4096_u32)
        let gridHeight = (wordCount + gridWidth - 1) / gridWidth
        var parameters = PlanarRgbPush{luma: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(luma.descriptor),
                                       blue: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(blue.descriptor),
                                       red: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(red.descriptor), alpha: alphaView,
                                       width: cast(u32, width), height: cast(u32, height), chromaWidth: cast(u32, chromaWidth),
                                       chromaHeight: cast(u32, chromaHeight), lumaStride: cast(u32, .lumaStride),
                                       chromaStride: cast(u32, .chromaStride), alphaStride: withAlpha ? cast(u32, .alphaStride) : 0,
                                       gridWidth: gridWidth, bytes: cast(u32, size), halfWidth: cast(u32, .chromaShift),
                                       halfHeight: .chromaShift != 0 and not .fullHeightChroma ? 1_u32 : 0_u32,
                                       factors: .conversionFactors()}
        let bind = func|ref parameters|(output: Gpu.Canvas.Elements!{u32})->PlanarRgbPush
        {
            var args = parameters
            args.target = output
            return args
        }
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let shader = Swag.Shader.of!{PlanarRgbPush}(convertPlanarYuvShader)
        if size % 4 == 0
        {
            try compute.dispatchWriteBytes(shader, result.pixels.toSlice(), bind, gridWidth, gridHeight)
        }
        else
        {
            var storage: Array!{u32}
            storage.resize(wordCount)
            let bytes = Slice.asMutableBytes(storage.toSlice())
            try compute.dispatchWriteBytes(shader, bytes, bind, gridWidth, gridHeight)
            Slice.copy(result.pixels.toSlice(), bytes[until size])
        }
        return #move result
    }
}

private func uploadYuvPlane(device: Gpu.IDevice, bytes: [..] const u8)->ImageComputeBuffer fail
{
    let full = bytes.count & ~3_u64
    let buffer = try createImageComputeBuffer(device, (bytes.count + 3) & ~3_u64, bytes[until full])
    if full < bytes.count
    {
        var tail: [4] u8
        Slice.copy(tail[until bytes.count - full], bytes[full to])
        catch device.writeBuffer(buffer.handle, full, tail) as error
        {
            releaseImageComputeBuffer(device, buffer)
            fail error
        }
    }
    return buffer
}
