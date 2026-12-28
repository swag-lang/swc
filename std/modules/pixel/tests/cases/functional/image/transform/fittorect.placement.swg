#test
{
    for format in [PixelFormat.RGBA8, .GrayF16, .RGB16]
    {
        let source = rearrangeInput(format, 17, 9)
        for size in [[1, 1], [1, 9], [17, 1], [17, 9], [13, 7], [9, 17]]
        {
            for mode in [Image.ResizeMode.Nearest, .Bilinear]
            {
                let expectedFit = source.fittedInside(size[0], size[1], mode)
                let expectedCover = source.covered(size[0], size[1], mode)
                let fitResult = expect source.fittedInside(size[0], size[1], mode, .Auto)
                let coverResult = expect source.covered(size[0], size[1], mode, .Cpu)
                Swag.require(fitResult.placement == .Cpu and coverResult.placement == .Cpu)
                assertRearrangedImage(ref fitResult.image, ref expectedFit)
                assertRearrangedImage(ref coverResult.image, ref expectedCover)
                var image = source
                Swag.require((expect image.fitInside(size[0], size[1], mode, .Cpu)) == .Cpu)
                assertRearrangedImage(ref image, ref expectedFit)
                image = source
                Swag.require((expect image.cover(size[0], size[1], mode, .Auto)) == .Cpu)
                assertRearrangedImage(ref image, ref expectedCover)
            }
        }
    }
}

#test
{
    let source = rearrangeInput(.RGBA8, 17, 9)
    var image = source
    var failure: Swag.Error
    discard catch image.cover(5, 0, .Nearest, .Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
    discard catch image.fitInside(-1, 1, .Nearest, .Auto) into failure
    Swag.require(failure.value() is ImageProcessingError)
    assertRearrangedImage(ref image, ref source)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let inputs = [weightedResizeInput(.RGBA8), weightedResizeInput(.BGRA8),
                  weightedResizeInput(.RGBAF32), weightedResizeInput(.RGBAF32, .Premultiplied)]
    for input in inputs
    {
        for size in [[1, 1], [1, 8], [19, 1], [13, 14], [18, 8], [input.width, input.height]]
        {
            let extent = fitImageExtent(input.aspectRatio(), size[0], size[1], true)
            let width = extent.scaleWidth ? cast(s32, extent.scaled) : size[0]
            let height = extent.scaleWidth ? size[1] : cast(s32, extent.scaled)
            let region = WeightedResizeRegion{left: (width - size[0]) / 2,
                                               bottom: height - size[1] - (height - size[1]) / 2,
                                               width: size[0], height: size[1]}
            for mode in [Image.ResizeMode.Bilinear, .Bicubic, .Gaussian, .Quadratic, .Hermite, .Hamming, .CatmullRom, .Area]
            {
                let expected = input.covered(size[0], size[1], mode)
                let before = device.stats()
                let actual = expect input.weightedResizeGpu(width, height, mode, device, region)
                assertWeightedResize(ref actual, ref expected)
                let after = device.stats()
                let identity = width == input.width and height == input.height
                Swag.require(after.dispatches - before.dispatches == (identity ? 1 : 2))
                Swag.require(after.submissions - before.submissions == 1 and after.copies - before.copies == 1)
            }
        }
    }
}
