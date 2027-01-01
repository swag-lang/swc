#global #[Swag.StrictSafety]
#global private

using Core

// Refit endpoints on multicolored blocks; the extreme-texel fit exceeds this error bound.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    let image   = noisyBlocksImage()
    let blocks  = expect encoder.encodeBc7(image)
    let decoded = expect blocks.decode()
    var error   = 0_u64
    for sample, index in image.pixels
    {
        let delta = cast(s32, sample) - cast(s32, decoded.pixels[index])
        error += cast(u64, delta * delta)
        if index % 4 == 3
        {
            Swag.require(decoded.pixels[index] == 255)
        }
    }

    Swag.require(error < 2_500_000)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    for size in [[1, 1], [3, 5], [9, 7], [37, 30], [64, 40]]
    {
        let image  = lineBlocksImage(size[0], size[1])
        let blocks = expect encoder.encodeBc7(image)
        requireLineBlocks(ref image, ref blocks)
    }
}

// Another sample order gives the blocks of its RGBA8 conversion.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    let image     = lineBlocksImage(17, 12)
    let swizzled  = image.convertedSamplesTo(.BGRA8)
    let expected  = expect encoder.encodeBc7(image)
    let converted = expect encoder.encodeBc7(swizzled)
    Swag.require(Slice.equals(expected.data(), converted.data()))
}

// A closed encoder and an empty image fail, and an encoder opens again after a close.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    let image = lineBlocksImage(4, 4)
    var closedError, emptyError: Swag.Error
    catch
    {
        discard try encoder.encodeBc7(image)
    } into closedError
    Swag.require(closedError.value() is ImageProcessingError)

    expect encoder.open(device)
    catch
    {
        discard try encoder.encodeBc7(Image{})
    } into emptyError
    Swag.require(emptyError.value() is Errors.InvalidFormatError)

    encoder.close()
    expect encoder.open(device)
    defer encoder.close()
    let blocks = expect encoder.encodeBc7(image)
    requireLineBlocks(ref image, ref blocks)
}
