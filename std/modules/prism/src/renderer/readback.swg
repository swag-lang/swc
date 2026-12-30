#global public

using Core, Core.Math

// Reads one level of one face, layer or slice into an RGBAF32 image.
//
// Waits for the GPU. Channels missing from the texture read as zero, and missing alpha
// reads as one. The top of the image is the first row of the texture view.
// Fails as [[Gpu.IDevice.readTextureTexels]] does.
func readTexture(device: IDevice, view: TextureView)->Pixel.Image fail
{
    var readback = try device.readTextureTexels(view)
    if readback.format == .Rgba32Float
    {
        return try Pixel.Image.fromTexelReadback(#move readback, bottomUp: false)
    }

    let width  = cast(u64, readback.width)
    let height = cast(u64, readback.height)
    let source = readback.bytes.storage()
    var result = Pixel.Image.create(cast(s32, width), cast(s32, height), .RGBAF32)
    let pixels = cast([*] f32, result.pixels.storage())

    // Pixel stores the bottom row first.
    for row in height
    {
        let sourceRow = (height - row - 1) * width
        let outputRow = row * width
        for column in width
        {
            let value = Gpu.readTexel(readback.format, source, sourceRow + column)
            for channel in 4_u32
            {
                pixels[(outputRow + column) * 4 + channel] = value[channel]
            }
        }
    }

    return result
}

// Reads color image zero of a target, resolved to one sample, into an RGBA8 image.
//
// Waits for the GPU. Floating-point colors are clamped to the range from zero to one.
// Fails as [[Gpu.IDevice.readTargetTexels]] does.
func readTarget(device: IDevice, target: TargetHandle)->Pixel.Image fail
{
    var readback = try device.readTargetTexels(target)
    let width    = cast(s32, readback.width)
    let height   = cast(s32, readback.height)
    if readback.format == .Rgba8 or readback.format == .Rgba8Srgb
    {
        return try Pixel.Image.fromTexelReadback(#move readback, bottomUp: true)
    }

    var result = Pixel.Image.create(width, height, .RGBA8)
    let pixels = result.pixels.storage()

    // Preserve the rounding of the CPU and Vulkan image readbacks.
    if device is CpuDevice
    {
        convertTargetTexels!{true}(readback, pixels)
    }
    else
    {
        convertTargetTexels!{false}(readback, pixels)
    }

    return result
}

private func convertTargetTexels!{RoundToEven: bool}(readback: TexelReadback, pixels: [*] u8)
{
    let source = readback.bytes.storage()
    for texel in cast(u64, readback.width) * readback.height
    {
        let value = Gpu.readTexel(readback.format, source, texel)
        for channel in 4_u32
        {
            #static if RoundToEven
            {
                pixels[texel * 4 + channel] = cast(u8, Gpu.CpuTexel.unorm(value[channel], 255))
            }
            else
            {
                pixels[texel * 4 + channel] = cast(u8, Math.round(Math.clamp(value[channel], 0, 1) * 255))
            }
        }
    }
}
