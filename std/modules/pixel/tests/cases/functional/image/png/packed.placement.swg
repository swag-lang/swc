#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPngPackedKernel(device)
}

#test
{
    for depth in [1_u8, 2, 4]
    {
        let indexed = expect pngPackedRowsFixture(17, depth, true, true)
        let gray = expect pngPackedRowsFixture(17, depth, false, false)
        let indexedInfo = expect Image.decode("indexed.png", indexed.encoded.toSlice(), {palettePlacement: .Gpu, decodePixels: false})
        let grayInfo = expect Image.decode("gray.png", gray.encoded.toSlice(), {samplePlacement: .Gpu, decodePixels: false})
        Swag.require(indexedInfo.width == 17 and indexedInfo.height == 5 and indexedInfo.pixelFormat == .RGBA8)
        Swag.require(grayInfo.width == 17 and grayInfo.height == 5 and grayInfo.pixelFormat == .Gray8)
        Swag.require(not indexedInfo.pixels.count and not grayInfo.pixels.count)

        let corrupt = expect pngPackedRowsFixture(17, depth, true, true, invalid: true)
        for placement in [Swag.ComputePlacement.Cpu, .Auto, .Gpu]
        {
            var failure: Swag.Error
            discard catch Image.decode("bad-index.png", corrupt.encoded.toSlice(), {palettePlacement: placement}) into failure
            Swag.require(failure.value() is InvalidFormatError)
        }
    }
}
