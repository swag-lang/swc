#global #[Swag.StrictSafety]

using Core

private struct PlanarGpuRows
{
    firstY, endY:                      s32
    firstChroma:                       u32
    lumaBytes, chromaBytes, alphaBytes: u64
}

private struct PlanarRgbPush
{
    luma, blue, red, alpha:                  Gpu.Canvas.ConstElements!{u32}
    target:                                 Gpu.Canvas.Elements!{u32}
    width, firstY, endY:                      u32
    chromaWidth, chromaHeight, firstChroma:   u32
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
        return yuvPlaneByte(plane, (y - push.firstChroma) * push.chromaStride + x)
    }
    let nearX = x / 2
    let farX  = x & 1 != 0 ? Swag.min(nearX + 1, push.chromaWidth - 1) : nearX - Swag.min(nearX, 1_u32)
    let nearY = push.halfHeight != 0 ? y / 2 : y
    let row   = (nearY - push.firstChroma) * push.chromaStride
    let middle = yuvPlaneByte(plane, row + nearX) * 3 + yuvPlaneByte(plane, row + farX)
    if push.halfHeight == 0
    {
        return (middle + 2) >> 2
    }
    let farY   = y & 1 != 0 ? Swag.min(nearY + 1, push.chromaHeight - 1) : nearY - Swag.min(nearY, 1_u32)
    let other  = (farY - push.firstChroma) * push.chromaStride
    return (middle * 3 + yuvPlaneByte(plane, other + nearX) * 3 + yuvPlaneByte(plane, other + farX) + 8) >> 4
}

private func planarRgbWord(index: u32, push: PlanarRgbPush)->u32
{
    let x = index % push.width
    let y = push.endY - 1 - index / push.width
    let row = y - push.firstY
    let f = push.factors
    let luma = yuvPlaneByte(push.luma, row * push.lumaStride + x)
    let cb   = reconstructChroma(push.blue, x, y, push) - 128
    let cr   = reconstructChroma(push.red, x, y, push) - 128
    let scaled = Swag.max(luma - f.lumaOffset, 0) * f.lumaScale
    let side   = scaled * f.sideLuma + f.sideBias
    let red   = cast(u32, Math.clamp((side + f.redCr * cr) >> 8, 0, 255))
    let green = cast(u32, Math.clamp((scaled + f.greenCb * cb + f.greenCr * cr + 128) >> 8, 0, 255))
    let blue  = cast(u32, Math.clamp((side + f.blueCb * cb) >> 8, 0, 255))
    let alpha = push.alphaStride != 0 ? cast(u32, yuvPlaneByte(push.alpha, row * push.alphaStride + x)) : 0_u32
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

    // Converts a half-open range of top-down rows in an existing matching RGB8 target.
    // Gpu uploads only the selected luma rows and the chroma rows needed to interpolate them.
    // The target is updated after successful readback. An empty range returns Cpu without work.
    mtd const convertRowsToRgb(target: *Image, firstY, endY: s32, placement: Swag.ComputePlacement,
                               device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends target
        where waits
    {
        if not .isValidLayout() or not target.isValid() or target.pixelFormat != .RGB8 or
           target.width != .width or target.height != .height
        {
            fail ImageProcessingError{"YUV row conversion requires valid planes and a matching RGB8 target"}
        }
        if firstY < 0 or endY < firstY or endY > .height
        {
            fail ImageProcessingError{"YUV conversion row range is outside the image"}
        }
        if firstY == endY
        {
            return .Cpu
        }
        if placement != .Gpu
        {
            .convertRowsToRgb(target, firstY, endY)
            return .Cpu
        }

        let result = try .planarRowsOnHardware(false, firstY, endY, device)
        let at = cast(u64, .height - endY) * cast(u64, target.rowStride)
        Slice.copy(target.pixels.toSlice()[at until at + result.byteCount], result.pixels.toSlice())
        return .Gpu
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
        var result = try .planarRowsOnHardware(keepAlpha, 0, .height, device)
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

    private mtd const planarRowsOnHardware(keepAlpha: bool, firstY, endY: s32, device: maybe *Gpu.VulkanDevice)->Image fail
        where waits
    {
        let rows = try .planPlanarRows(keepAlpha, firstY, endY)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Planar YUV conversion needs a hardware compute device"}
            }
            return try .renderPlanarRows(ref rows, borrowed)
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return try .renderPlanarRows(ref rows, owned)
    }

    private mtd const planPlanarRows(keepAlpha: bool, firstY, endY: s32)->PlanarGpuRows fail
    {
        if not .isValidLayout()
        {
            fail ImageProcessingError{"YUV planar view has an invalid layout"}
        }
        if firstY < 0 or endY <= firstY or endY > .height
        {
            fail ImageProcessingError{"YUV conversion row range is outside the image"}
        }

        let withAlpha = keepAlpha and .alpha != null
        if .lumaStride > ImageMapStorageBytes or .chromaStride > ImageMapStorageBytes or
           (withAlpha and .alphaStride > ImageMapStorageBytes)
        {
            fail ImageProcessingError{"Planar YUV conversion exceeds the compute buffer limit"}
        }

        let halfHeight = .chromaShift != 0 and not .fullHeightChroma
        let first = cast(u64, firstY)
        let last = cast(u64, endY - 1)
        let width = cast(u64, .width)
        let chromaWidth = cast(u64, .chromaWidth())
        let chromaHeight = cast(u64, .chromaHeight())
        // Subsampled rows use the nearest chroma row and one neighbor. Include the
        // neighbors at both edges of the requested band, clamped to the original view.
        let chromaFirst = halfHeight ? (first == 0 ? 0_u64 : (first - 1) / 2) : first
        let chromaLast = halfHeight ? Math.min((last + 1) / 2, chromaHeight - 1) : last
        let lumaBytes = (last - first) * .lumaStride + width
        let chromaBytes = (chromaLast - chromaFirst) * .chromaStride + chromaWidth
        let alphaBytes = withAlpha ? (last - first) * .alphaStride + width : 0_u64
        let channels = withAlpha ? 4_u64 : 3_u64
        if (last - first + 1) * width > ImageMapStorageBytes / channels or
           Math.max(lumaBytes, chromaBytes, alphaBytes) > ImageMapStorageBytes
        {
            fail ImageProcessingError{"Planar YUV conversion exceeds the compute buffer limit"}
        }
        return {firstY: firstY, endY: endY, firstChroma: cast(u32, chromaFirst),
                lumaBytes: lumaBytes, chromaBytes: chromaBytes, alphaBytes: alphaBytes}
    }

    internal mtd const planarImageGpu(keepAlpha: bool, device: Gpu.IDevice)->Image fail
        where waits
    {
        return try .planarRowsGpu(keepAlpha, 0, .height, device)
    }

    internal mtd const planarRowsGpu(keepAlpha: bool, firstY, endY: s32, device: Gpu.IDevice)->Image fail
        where waits
    {
        let rows = try .planPlanarRows(keepAlpha, firstY, endY)
        return try .renderPlanarRows(ref rows, device)
    }

    private mtd const renderPlanarRows(rows: *const PlanarGpuRows, device: Gpu.IDevice)->Image fail
        where waits
    {
        let first = cast(u64, rows.firstY)
        let lumaStart = first * .lumaStride
        let chromaStart = cast(u64, rows.firstChroma) * .chromaStride
        let luma = try uploadPackedComputeSource(device, .luma[lumaStart until lumaStart + rows.lumaBytes])
        defer releaseImageComputeBuffer(device, luma)
        let blue = try uploadPackedComputeSource(device, .chromaB[chromaStart until chromaStart + rows.chromaBytes])
        defer releaseImageComputeBuffer(device, blue)
        let red = try uploadPackedComputeSource(device, .chromaR[chromaStart until chromaStart + rows.chromaBytes])
        defer releaseImageComputeBuffer(device, red)
        let withAlpha = rows.alphaBytes != 0
        var alpha: ImageComputeBuffer
        defer if alpha.handle.id { releaseImageComputeBuffer(device, alpha) }
        var alphaView: Gpu.Canvas.ConstElements!{u32}
        if withAlpha
        {
            let plane = unwrap .alpha
            let start = first * .alphaStride
            alpha = try uploadPackedComputeSource(device, plane[start until start + rows.alphaBytes])
            alphaView = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(alpha.descriptor)
        }

        var result = Image.create(.width, rows.endY - rows.firstY, withAlpha ? .RGBA8 : .RGB8)
        let size = result.byteCount
        let wordCount = cast(u32, (size + 3) / 4)
        let gridWidth  = Swag.min(wordCount, 4096_u32)
        let gridHeight = (wordCount + gridWidth - 1) / gridWidth
        var parameters = PlanarRgbPush{luma: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(luma.descriptor),
                                       blue: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(blue.descriptor),
                                       red: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(red.descriptor), alpha: alphaView,
                                       width: cast(u32, .width), firstY: cast(u32, rows.firstY), endY: cast(u32, rows.endY),
                                       chromaWidth: cast(u32, .chromaWidth()), chromaHeight: cast(u32, .chromaHeight()),
                                       firstChroma: rows.firstChroma, lumaStride: cast(u32, .lumaStride),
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
        try result.writePackedCompute(Swag.Shader.of!{PlanarRgbPush, .Compute}(convertPlanarYuvShader),
                                      bind, gridWidth, gridHeight, device)
        return #move result
    }
}
