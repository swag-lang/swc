#global namespace Webp
#global #[Swag.StrictSafety]

using Core, Core.Errors

private struct Vp8RgbaPush
{
    luma, cb, cr, alpha: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    width, height, yStride, cStride, hasAlpha: u32
}

private func readVp8Byte(source: Gpu.Canvas.ConstElements!{u32}, offset: u32)->s32
{
    return cast(s32, (source[offset / 4] >> ((offset % 4) * 8)) & 255)
}

#[Swag.Shader.Compute(8, 8)]
private func convertVp8Rgba(push: Vp8RgbaPush)
{
    let id = Swag.Shader.globalInvocationId()
    if id.x >= push.width or id.y >= push.height
    {
        return
    }

    let y = readVp8Byte(push.luma, id.y * push.yStride + id.x)
    let chroma = id.y / 2 * push.cStride + id.x / 2
    let cb = readVp8Byte(push.cb, chroma)
    let cr = readVp8Byte(push.cr, chroma)
    var alpha = 255_u32
    if push.hasAlpha != 0
    {
        alpha = cast(u32, readVp8Byte(push.alpha, id.y * push.width + id.x))
    }

    let rgba = cast(u32, vp8YuvToR(y, cr)) |
               (cast(u32, vp8YuvToG(y, cb, cr)) << 8) |
               (cast(u32, vp8YuvToB(y, cb)) << 16) |
               (alpha << 24)
    push.target[(push.height - 1 - id.y) * push.width + id.x] = rgba
}

internal func convertVp8RgbaOnDevice(decoder: *const Vp8Decoder, alpha: [..] const u8, result: *Image, device: Gpu.IDevice) fail
    where lends result
    where waits
{
    try result.checkPixelMapCompute()
    if result.pixelFormat != .RGBA8 or result.width != decoder.header.width or result.height != decoder.header.height or
       (alpha.count and alpha.count != result.byteCount / 4)
    {
        fail InvalidFormatError{"invalid WebP GPU output extent"}
    }

    let lumaBytes = cast(u64, decoder.yStride) * cast(u64, result.height)
    let chromaBytes = cast(u64, decoder.cStride) * cast(u64, (result.height + 1) / 2)
    if lumaBytes > decoder.y.count or chromaBytes > decoder.cb.count or chromaBytes > decoder.cr.count
    {
        fail InvalidFormatError{"incomplete WebP sample planes"}
    }

    let luma = try createImageComputeBuffer(device, lumaBytes, decoder.y.toSlice()[until lumaBytes])
    defer releaseImageComputeBuffer(device, luma)
    let blue = try createImageComputeBuffer(device, chromaBytes, decoder.cb.toSlice()[until chromaBytes])
    defer releaseImageComputeBuffer(device, blue)
    let red = try createImageComputeBuffer(device, chromaBytes, decoder.cr.toSlice()[until chromaBytes])
    defer releaseImageComputeBuffer(device, red)

    var opacity: ImageComputeBuffer
    defer
    {
        if opacity.handle.id
        {
            releaseImageComputeBuffer(device, opacity)
        }
    }

    var push = Vp8RgbaPush{luma: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(luma.descriptor),
                           cb: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(blue.descriptor),
                           cr: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(red.descriptor),
                           width: cast(u32, result.width), height: cast(u32, result.height),
                           yStride: cast(u32, decoder.yStride), cStride: cast(u32, decoder.cStride)}
    if alpha.count
    {
        let aligned = alpha.count & ~3_u64
        opacity = try createImageComputeBuffer(device, (alpha.count + 3) & ~3_u64, alpha[until aligned])
        if aligned < alpha.count
        {
            var tail: [4] u8
            Slice.copy(tail[until alpha.count - aligned], alpha[aligned to])
            try device.writeBuffer(opacity.handle, aligned, tail)
        }

        push.alpha = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(opacity.descriptor)
        push.hasAlpha = 1
    }

    let bind = func|ref push|(target: Gpu.Canvas.Elements!{u32})->Vp8RgbaPush
    {
        var record = push
        record.target = target
        return record
    }

    try result.writePackedCompute(Swag.Shader.of!{Vp8RgbaPush}(convertVp8Rgba), bind, push.width, push.height, device)
}

func decodeVp8ColorsOnHardware(decoder: *Vp8Decoder, alpha: [..] const u8, result: *Image) fail
    where ends decoder.planes
    where lends result
    where ends result.pixels
    where waits
{
    let luma = cast(u64, decoder.mbWidth) * cast(u64, decoder.mbHeight) * 256
    if result.byteCount > ImageMapStorageBytes or luma > ImageMapStorageBytes
    {
        fail ImageProcessingError{"WebP chroma reconstruction exceeds the GPU storage limit"}
    }

    try vp8DecodeRows(decoder, alpha, result, 1, keepPlanes: true)
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
    defer Gpu.VulkanDevice.close(device)
    result.allocPixels()
    try convertVp8RgbaOnDevice(decoder, alpha, result, device)
}
