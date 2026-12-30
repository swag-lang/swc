#global #[Swag.StrictSafety]
#global private

using Core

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
