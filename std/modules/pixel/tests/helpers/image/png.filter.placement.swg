using Core

private func referencePngPredictor(filter, left, above, corner: u8)->u8
{
    switch filter
    {
    case 1: return left
    case 2: return above
    case 3: return cast(u8, (cast(u32, left) + above) / 2)
    case 4:
        let predicted = cast(s32, left) + above - corner
        let leftDistance = Math.abs(predicted - left)
        let aboveDistance = Math.abs(predicted - above)
        let cornerDistance = Math.abs(predicted - corner)
        if leftDistance <= aboveDistance and leftDistance <= cornerDistance
        {
            return left
        }
        return aboveDistance <= cornerDistance ? above : corner
    default: return 0
    }
}

private func verifyPngFilterBytes(device: Gpu.IDevice, width, pixelBytes: u32, swap16: bool) fail
    where waits
{
    const Filters: [9] u8 = [4, 3, 1, 2, 0, 4, 3, 2, 1]
    let stride = width * pixelBytes
    var source: Array!{u8}
    source.resize(stride * Filters.count)
    for i in source.count
    {
        source[i] = cast(u8, (i * 43 + (i / 9) * 127 + 18) & 255)
    }

    let actual = try Png.filterRowsOnDevice(source.toSlice(), Filters, {stride, pixelBytes, cast(u32, swap16)}, device)
    Swag.require(actual.count == (stride + 1) * Filters.count)
    for filter, row in Filters
    {
        let start = (Filters.count - row - 1) * stride
        let output = row * (stride + 1)
        Swag.require(actual[output] == filter)
        for column in stride
        {
            let at = start + column
            let left = column >= pixelBytes ? source[at - pixelBytes] : 0_u8
            let above = row ? source[at + stride] : 0_u8
            let corner = row and column >= pixelBytes ? source[at + stride - pixelBytes] : 0_u8
            let expected = source[at] - #wrap referencePngPredictor(filter, left, above, corner)
            let wire = swap16 ? (column ^ 1) : column
            let item = actual[output + 1 + wire]
            if item != expected
            {
                Swag.require(false, Format.toString("PNG row %, column %, pixel bytes %, swap %, filter %: expected %, got %",
                                                    row, column, pixelBytes, swap16, filter, expected, item).toString())
            }
        }
    }
}

internal func pngFilterPlacementImage(format: PixelFormat, width, height: s32)->Image
{
    var image = Image.create(width, height, format)
    for i in image.byteCount
    {
        image.pixels[i] = cast(u8, (i * 19 + (i / 17) * 91 + 7) & 255)
    }

    return image
}

internal func verifyPngFilteredFile(image: Image, options: Png.EncodeOptions, device: maybe Gpu.IDevice) fail
    where waits
{
    var nativeOptions = options
    nativeOptions.filterPlacement = .Cpu
    let expected = try Png.encodeToBytes(image, nativeOptions)
    var actual = device ? try Png.encodeWithFilterDevice(image, options, device) : try Png.encodeWithPlacement(image, options)
    let bytes = actual.moveToArray()
    Swag.require(Slice.equals(bytes.toSlice(), expected.toSlice()),
                 Format.toString("PNG encoded bytes differ for %, % x %, filtering %", image.pixelFormat, image.width, image.height, options.filtering).toString())
}

internal func verifyPngEncodeFilterDevice(device: Gpu.IDevice) fail
    where waits
{
    try verifyPngFilterBytes(device, 1, 1, false)
    try verifyPngFilterBytes(device, 17, 3, false)
    try verifyPngFilterBytes(device, 13, 6, true)
    try verifyPngFilterBytes(device, 255, 8, true)

    let formats = [PixelFormat.Gray8, .GrayAlpha8, .RGB8, .RGBA8, .Gray16, .GrayAlpha16, .RGB16, .RGBA16]
    for format in formats
    {
        let image = pngFilterPlacementImage(format, 17, 19)
        try verifyPngFilteredFile(image, {filterPlacement: .Gpu}, device)
    }

    let pixel = pngFilterPlacementImage(.Gray16, 1, 1)
    try verifyPngFilteredFile(pixel, {filterPlacement: .Gpu}, device)

    var wide = pngFilterPlacementImage(.RGBA16, 159, 19)
    wide.metadata.add({tag: "Comment", value: "16-bit PNG filter placement"})
    try verifyPngFilteredFile(wide, {filterPlacement: .Gpu}, device)
    try verifyPngFilteredFile(wide, {filterPlacement: .Gpu, filtering: false}, device)
    try verifyPngFilteredFile(wide, {filterPlacement: .Gpu, compressionLevel: .NoCompression}, device)

    let alpha = pngFilterPlacementImage(.RGBA8, 41, 5).convertedAlphaTo(.Premultiplied)
    try verifyPngFilteredFile(alpha, {filterPlacement: .Gpu}, device)
    try verifyPngFilteredFile(alpha, {filterPlacement: .Gpu, palette: .Exact, paletteColors: 2}, device)
}
