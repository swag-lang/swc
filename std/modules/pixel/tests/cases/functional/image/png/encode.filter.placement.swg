#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPngEncodeFilterDevice(device)
}

#test
{
    let image = pngFilterPlacementImage(.RGBA8, 17, 5)
    let native = expect Png.encodeToBytes(image)
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        var encoded = expect Png.encodeWithPlacement(image, {filterPlacement: placement})
        let bytes = encoded.moveToArray()
        Swag.require(Slice.equals(bytes.toSlice(), native.toSlice()))
    }

    let forced = Png.EncodeOptions{filterPlacement: .Gpu}
    requireError(try Png.encodeToBytes(image, forced), UnsupportedFormatError)
    requireError(try image.encode("test.png", forced), UnsupportedFormatError)
    requireError(try Png.encodeWithPlacement(Image{}, forced), InvalidFormatError)
    requireError(try Png.encodeWithPlacement(image, {filterPlacement: .Gpu, interlace: true}), UnsupportedFormatError)
    requireError(try Png.AnimationWriter.create("missing-pixel-directory/unsupported.apng", 2, 2, {png: forced}), UnsupportedFormatError)

    let swapped = pngFilterPlacementImage(.BGRA8, 2, 2)
    requireError(try Png.encodeWithPlacement(swapped, forced), UnsupportedFormatError)
    let palette = Image.create(2, 2, .RGBA8)
    requireError(try Png.encodeWithPlacement(palette, {filterPlacement: .Gpu, palette: .Exact}), UnsupportedFormatError)
}
