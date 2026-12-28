using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in [PixelFormat.RGBA8, .RGBAF32]
    {
        let input = weightedResizeInput(format)
        for size in NearestTestExtents
        {
            let map = expect input.nearestPixelMap(size[0], size[1])
            let result = expect input.bilinearGpu(map.width, map.height, device)
            let expected = input.resized(size[0], size[1], .Bilinear)
            assertWeightedResize(ref result, ref expected)
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    let input = Image.create(2, 1, .RGBA8, [220_u8, 201, 74, 0, 7, 255, 0, 1])
    let actual = expect input.bilinearGpu(4, 1, device)
    let expected = input.resized(4, 1, .Bilinear)
    assertWeightedResize(ref actual, ref expected)
    Swag.require(actual.pixels[7] == 1)
}

#test
{
    var input = Image.create(2, 2, .RGBAF32)
    input.fill(Color.fromRgb(255, 0, 0))
    Slice.storeAt(input.pixels.toSlice(), 0, 1.1_f32)
    var error: Swag.Error
    catch input.checkBilinearGpu(3, 5) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(Slice.loadAt!{f32}(input.pixels.toSlice(), 0) == 1.1_f32)
}
