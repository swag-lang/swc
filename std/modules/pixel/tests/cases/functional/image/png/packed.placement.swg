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
    for adam7 in [false, true]
    {
        for depth in [1_u8, 2, 4, 8] where depth != 8 or adam7
        {
            let indexed = expect pngPackedRowsFixture(17, depth, true, true, height: 14, adam7: adam7)
            let gray = expect pngPackedRowsFixture(17, depth, false, false, height: 14, adam7: adam7)
            let indexedInfo = expect Image.decode("indexed.png", indexed.encoded.toSlice(), {palettePlacement: .Gpu, decodePixels: false})
            let grayInfo = expect Image.decode("gray.png", gray.encoded.toSlice(), {samplePlacement: .Gpu, decodePixels: false})
            Swag.require(indexedInfo.width == 17 and indexedInfo.height == 14 and indexedInfo.pixelFormat == .RGBA8)
            Swag.require(grayInfo.width == 17 and grayInfo.height == 14 and grayInfo.pixelFormat == .Gray8)
            Swag.require(not indexedInfo.pixels.count and not grayInfo.pixels.count)

            let corrupt = expect pngPackedRowsFixture(17, depth, true, true, invalid: true, height: 14, adam7: adam7)
            for placement in [Swag.ComputePlacement.Cpu, .Auto, .Gpu]
            {
                var failure: Swag.Error
                discard catch Image.decode("bad-index.png", corrupt.encoded.toSlice(), {palettePlacement: placement}) into failure
                Swag.require(failure.value() is InvalidFormatError)
            }
        }
    }
}

#test
{
    for indexed in [false, true]
    {
        let bytes = expect pngPackedAdam7Animation(2, indexed)
        var native = expect ImageReader.decode("packed.apng", bytes.toSlice())
        let frame = expect native.read(1)
        Swag.require(native.info.frames.count == 2 and native.info.frames[1].width == 9 and native.info.frames[1].height == 7)
        Swag.require(frame.width == 17 and frame.height == 13 and frame.isValid())

        var probe = expect ImageReader.decode("packed.apng", bytes.toSlice(),
                                             {samplePlacement: .Gpu, palettePlacement: .Gpu, decodePixels: false})
        let metadata = expect probe.read(1)
        Swag.require(metadata.width == 17 and metadata.height == 13 and not metadata.pixels.count)
    }
}
