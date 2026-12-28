using Core

private func expectWeightedMode(mode: Image.ResizeMode)
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for input in [weightedResizeInput(.RGBA8), weightedResizeInput(.BGRA8), weightedResizeInput(.RGBAF32),
                  weightedResizeInput(.RGBAF32, .Premultiplied), weightedResizeInput(.RGBF32)]
    {
        for size in NearestTestExtents
        {
            let map = expect input.nearestPixelMap(size[0], size[1])
            let result = expect input.weightedResizeGpu(map.width, map.height, mode, device)
            let expected = input.resized(size[0], size[1], mode)
            assertWeightedResize(ref result, ref expected)
        }

        let thin = input.cropped(0, 0, 1, input.height)
        let result = expect thin.weightedResizeGpu(9, 5, mode, device)
        let expected = thin.resized(9, 5, mode)
        assertWeightedResize(ref result, ref expected)
    }
}

#test { expectWeightedMode(.Bilinear) }
#test { expectWeightedMode(.Bicubic) }
#test { expectWeightedMode(.Gaussian) }
#test { expectWeightedMode(.Quadratic) }
#test { expectWeightedMode(.Hermite) }
#test { expectWeightedMode(.Hamming) }
#test { expectWeightedMode(.CatmullRom) }
#test { expectWeightedMode(.Area) }

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    let input = Image.create(2, 1, .RGBA8, [220_u8, 201, 74, 0, 7, 255, 0, 1])
    let actual = expect input.weightedResizeGpu(4, 1, .Bilinear, device)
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
    catch input.checkWeightedResizeGpu(3, 5) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(Slice.loadAt!{f32}(input.pixels.toSlice(), 0) == 1.1_f32)

    var rgb = weightedResizeInput(.RGBF32)
    Slice.storeAt(rgb.pixels.toSlice(), 0, 0x7FC00001_u32)
    catch rgb.checkWeightedResizeGpu(3, 5) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(Slice.loadAt!{u32}(rgb.pixels.toSlice(), 0) == 0x7FC00001_u32)

    var premul = Image.create(2, 2, .RGBAF32, alphaMode: .Premultiplied)
    premul.fill(Color.fromRgb(255, 0, 0))
    Slice.storeAt(premul.pixels.toSlice(), 0, 65504.0_f32)
    expect premul.checkWeightedResizeGpu(3, 5)
    Slice.storeAt(premul.pixels.toSlice(), 0, 65505.0_f32)
    catch premul.checkWeightedResizeGpu(3, 5) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(Slice.loadAt!{f32}(premul.pixels.toSlice(), 0) == 65505.0_f32)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    let input = weightedResizeInput(.RGBF32)
    let region = WeightedResizeRegion{left: 3, bottom: 1, width: 7, height: 5}
    let actual = expect input.weightedResizeGpu(19, 11, .Gaussian, device, region)
    let expected = input.resized(19, 11, .Gaussian).cropped(3, 5, 7, 5)
    assertWeightedResize(ref actual, ref expected)
}
