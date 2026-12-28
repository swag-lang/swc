#global private

using Core

internal func indexedPngFixture(width, height: s32, entries: u32, alpha, adam7: bool)->Array!{u8} fail
{
    var image = Image.create(width, height, alpha ? .RGBA8 : .RGB8)
    let pixels = image.pixels.toSlice()
    let stride = image.bytesPerPixel
    for i in cast(u64, width) * cast(u64, height)
    {
        let index = cast(u32, i % entries)
        let offset = i * stride
        pixels[offset] = cast(u8, index)
        pixels[offset + 1] = cast(u8, (index * 19 + 27) & 255)
        pixels[offset + 2] = cast(u8, 255 - index)
        if alpha
        {
            pixels[offset + 3] = index % 3 == 0 ? 75 : 255
        }
    }

    return try image.encodeToBytes("indexed.png", Png.EncodeOptions{palette: .Exact, interlace: adam7})
}

internal func assertIndexedPng(actual, native: *const Image)
{
    Swag.require(actual.width == native.width and actual.height == native.height)
    Swag.require(actual.pixelFormat == native.pixelFormat and actual.alphaMode == native.alphaMode)
    Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
}

internal func verifyPngPaletteKernel(device: Gpu.IDevice) fail
{
    var colors: [256] u32
    for index in 256_u32
    {
        colors[index] = index | (((17 * index + 29) & 255) << 8) | ((255 - index) << 16) | (((index ^ 211) & 255) << 24)
    }

    for width in [1_s32, 3, 17, 107]
    {
        var indices: Array!{u8}
        indices.resize(cast(u64, width) * 11)
        for ref index, i in indices
        {
            deref index = cast(u8, (i * 13 + 19) & 255)
        }

        for format in [PixelFormat.RGB8, .RGBA8]
        {
            var image = Image.create(width, 11, format)
            let stride = image.bytesPerPixel
            try Png.expandPaletteOnDevice(ref image, indices.toSlice(), ref colors, device)
            for i in indices.count
            {
                let value = colors[indices[i]]
                for lane in stride
                {
                    Swag.require(image.pixels[i * stride + lane] == cast(u8, (value >> (8 * lane)) & 255))
                }
            }
        }
    }
}
