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
    discard catch image.cover(5, 7, .Bicubic, .Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
    discard catch image.fitInside(-1, 1, .Nearest, .Auto) into failure
    Swag.require(failure.value() is ImageProcessingError)
    assertRearrangedImage(ref image, ref source)
}
