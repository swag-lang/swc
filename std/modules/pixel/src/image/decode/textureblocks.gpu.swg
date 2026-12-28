#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Errors, Core.Math, Core.Math.Simd

struct RgbaBlockPush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    format: Format
    width, height, columns, rows, wordsPerBlock, topDown: u32
}

private func expandBcEndpoint(endpoint: u32)->U32x3
{
    let red   = (endpoint >> 11) & 31
    let green = (endpoint >> 5) & 63
    let blue  = endpoint & 31
    return cast(U32x3, [(red << 3) | (red >> 2),
                        (green << 2) | (green >> 4),
                        (blue << 3) | (blue >> 2)])
}

private func packBcColor(rgb: U32x3)->u32 =>
    rgb[0] | (rgb[1] << 8) | (rgb[2] << 16) | 0xFF000000

private func bcColors(pair: u32, forceFourColors: bool)->U32x4
{
    let first  = expandBcEndpoint(pair)
    let second = expandBcEndpoint(pair >> 16)
    if forceFourColors or (pair & 65535) > (pair >> 16)
    {
        return cast(U32x4, [packBcColor(first), packBcColor(second),
                            packBcColor((first * 2_u32 + second) / 3_u32),
                            packBcColor((first + second * 2_u32) / 3_u32)])
    }

    return cast(U32x4, [packBcColor(first), packBcColor(second),
                        packBcColor((first + second) >> 1), 0_u32])
}

// Three-bit alpha selectors can straddle the two packed words.
func bcBlockBits(words: U32x2, start, mask: u32)->u32
{
    if start >= 32
    {
        return (words[1] >> (start - 32)) & mask
    }

    var value = words[0] >> start
    if start != 0
    {
        value |= words[1] << (32 - start)
    }
    return value & mask
}

private func bcAlphaValue(words: U32x2, pixel: u32)->u32
{
    let first  = words[0] & 255
    let second = (words[0] >> 8) & 255
    let index  = bcBlockBits(words, 16 + pixel * 3, 7)
    if index == 0
    {
        return first
    }
    if index == 1
    {
        return second
    }
    if first > second
    {
        return ((8 - index) * first + (index - 1) * second) / 7
    }
    if index < 6
    {
        return ((6 - index) * first + (index - 1) * second) / 5
    }
    return index == 6 ? 0_u32 : 255_u32
}

#[Swag.Shader.Compute(8, 8)]
private func decodeBcBlocks(push: RgbaBlockPush)
{
    let tid = Swag.Shader.globalInvocationId()
    if tid[0] >= push.columns or tid[1] >= push.rows
    {
        return
    }

    let at = (tid[1] * push.columns + tid[0]) * push.wordsPerBlock
    let firstWords = cast(U32x2, [push.source[at], push.source[at + 1]])
    var lastWords = firstWords
    if push.wordsPerBlock == 4
    {
        lastWords = cast(U32x2, [push.source[at + 2], push.source[at + 3]])
    }

    var colors: U32x4
    if push.format == .BC1 or push.format == .BC2 or push.format == .BC3
    {
        colors = bcColors(lastWords[0], push.format != .BC1)
    }

    let x = tid[0] * 4
    let y = tid[1] * 4
    for row in Math.min(4_u32, push.height - y)
    {
        let sourceY = y + row
        let targetY = push.topDown != 0 ? push.height - sourceY - 1 : sourceY
        for column in Math.min(4_u32, push.width - x)
        {
            let pixel = row * 4 + column
            var rgba: u32
            if push.format == .BC4
            {
                rgba = 0xFF000000 | (bcAlphaValue(firstWords, pixel) * 0x010101)
            }
            else if push.format == .BC5
            {
                rgba = 0xFF000000 | bcAlphaValue(firstWords, pixel) | (bcAlphaValue(lastWords, pixel) << 8)
            }
            else
            {
                rgba = colors[(lastWords[1] >> (pixel * 2)) & 3]
                if push.format == .BC2 or push.format == .BC3
                {
                    let alpha = push.format == .BC2 ? bcBlockBits(firstWords, pixel * 4, 15) * 17 :
                                                      bcAlphaValue(firstWords, pixel)
                    rgba = (rgba & 0x00FFFFFF) | (alpha << 24)
                }
            }

            push.target[targetY * push.width + x + column] = rgba
        }
    }
}

private func isEtc2Color(format: Format)->bool =>
    format == .ETC2RGB or format == .ETC2PunchThrough or format == .ETC2RGBA

internal func checkBlockDecodeGpu(image: *const Image, sourceSize: u64, format: Format, footprint: Footprint = {})->u64 fail
{
    let variableAstc = format == .ASTC or format == .AstcHdr
    if (not variableAstc and (footprint.width != 4 or footprint.height != 4)) or
       (not variableAstc and format != .ASTC4x4 and format != .UASTC and format != .BC1 and format != .BC2 and format != .BC3 and format != .BC4 and format != .BC5 and
        format != .BC7 and format != .BC6HUnsigned and format != .BC6HSigned and
        not isPvrtc(format) and not isSampleFormat(format) and not isEtc2Color(format))
    {
        fail ImageProcessingError{"GPU block decoding supports BC1 through BC7, ETC2, EAC R11/RG11, first-generation PVRTC, ASTC and UASTC LDR"}
    }
    if image.pixelFormat != decodedFormat(format) or image.width <= 0 or image.height <= 0 or image.byteCount > ImageMapStorageBytes
    {
        fail ImageProcessingError{"GPU block decoding needs matching output within the compute storage limit"}
    }

    if (format == .BC6HUnsigned or format == .BC6HSigned) and image.width % 2 != 0 and
       image.byteCount + cast(u64, image.height) * 6 > ImageMapStorageBytes
    {
        fail ImageProcessingError{"GPU BC6H output with packed row padding exceeds the compute storage limit"}
    }

    if variableAstc and not isKnownAstcFootprint(footprint)
    {
        fail ImageProcessingError{"GPU ASTC decoding needs a supported two-dimensional footprint"}
    }

    if isPvrtc(format)
    {
        try checkPvrtcShape(cast(u32, image.width), cast(u32, image.height))
    }

    let size = encodedBytes(format, cast(u32, image.width), cast(u32, image.height), footprint)
    if size > sourceSize
    {
        fail InvalidFormatError{"block-compressed texture data is truncated"}
    }

    return size
}

internal func decodeBlocksGpu(image: *Image, source: [..] const u8, format: Format, device: Gpu.IDevice,
                          sourceTopDown = true, footprint: Footprint = {}) fail
    where lends image
    where waits
{
    let size = try checkBlockDecodeGpu(image, source.count, format, footprint)
    if not image.isValid()
    {
        fail ImageProcessingError{"GPU block decoding needs allocated pixel storage"}
    }

    let width   = cast(u32, image.width)
    let height  = cast(u32, image.height)
    let columns = (width + 3) / 4
    let rows    = (height + 3) / 4
    let words   = cast(u32, blockBytes(format) / 4)
    let topDown = sourceTopDown ? 1_u32 : 0_u32
    var compute: Gpu.ComputeContext
    try compute.open(device)
    defer compute.close()
    if format == .UASTC
    {
        // This transcode preserves native UASTC texels across all defined modes.
        let astc = try Uastc.transcodeBlocksAstc(source[until size], size / Uastc.BlockBytes)
        try decodeAstcGpu(ref compute, astc.toSlice(), image.pixels.toSlice(), width, height, topDown, footprint, false)
        return
    }

    if format == .ASTC or format == .ASTC4x4 or format == .AstcHdr
    {
        try decodeAstcGpu(ref compute, source[until size], image.pixels.toSlice(), width, height,
                          topDown, footprint, format == .AstcHdr)
        return
    }

    if format == .BC6HUnsigned or format == .BC6HSigned
    {
        try decodeBc6hGpu(ref compute, source[until size], image.pixels.toSlice(), width, height,
                          format == .BC6HSigned ? 1_u32 : 0_u32, topDown)
        return
    }

    if isPvrtc(format)
    {
        let opaque = format == .PVRTC2RGB or format == .PVRTC4RGB
        try decodePvrtcGpu(ref compute, source[until size], image.pixels.toSlice(), width, height,
                           pvrtcBlockWidth(format), cast(u32, opaque), topDown)
        return
    }

    if isSampleFormat(format)
    {
        try decodeBlockSamplesGpu(ref compute, source[until size], image.pixels.toSlice(), format, width, height, words, topDown)
        return
    }

    var shader = Swag.Shader.of!{RgbaBlockPush}(decodeBcBlocks)
    if format == .BC7
    {
        shader = Swag.Shader.of!{RgbaBlockPush}(decodeBc7Blocks)
    }
    else if isEtc2Color(format)
    {
        shader = Swag.Shader.of!{RgbaBlockPush}(decodeEtcBlocks)
    }

    try compute.dispatchTransformBytes(shader,
                                       source[until size], image.pixels.toSlice(),
                                       func |format, width, height, columns, rows, words, topDown|
                                            (src: Gpu.Canvas.ConstElements!{u32}, dst: Gpu.Canvas.Elements!{u32})->RgbaBlockPush
                                       {
                                           return {src, dst, format, width, height, columns, rows, words, topDown}
                                       },
                                       columns, rows)
}

internal func decode(image: *Image, source: [..] const u8, format: Format, placement: Swag.ComputePlacement,
                     sourceTopDown = true, footprint: Footprint = {})->Swag.ComputePlacement fail
    where lends image
    where waits
{
    if placement != .Gpu
    {
        try decode(image, source, format, sourceTopDown, footprint)
        return .Cpu
    }

    discard try checkBlockDecodeGpu(image, source.count, format, footprint)
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
    defer Gpu.VulkanDevice.close(device)
    try decodeBlocksGpu(image, source, format, device, sourceTopDown, footprint)
    return .Gpu
}
