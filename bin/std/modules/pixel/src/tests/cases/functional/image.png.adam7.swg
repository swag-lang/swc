#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Strided placement of one-byte pixels preserves neighboring samples at every batch and tail size.
#test
{
    const Pixels   = 15
    const Capacity = Pixels * 8 + 8
    var source:   [Pixels + 3] u8
    var target:   [Capacity] u8
    var expected: [Capacity] u8
    for i in source.count
    {
        source[i] = cast(u8, ((i * 43 + 17) & 255))
    }

    for step in [2, 4, 8]
    {
        for width in Pixels + 1
        {
            for i in Capacity
            {
                target[i]   = 0xA5
                expected[i] = 0xA5
            }

            for x in width
            {
                expected[3 + x * step] = source[1 + x]
            }

            Png.scatterAdam7Row!{1}(ref source[1], ref target[3], cast(u32, width), cast(u64, step))
            Swag.require(target == expected)
        }
    }
}

// Every source layout preserves its channels and native-depth samples across the odd pass edges.
#test
{
    const Formats: [10] PixelFormat = [.Gray8, .GrayAlpha8, .BGR8, .RGB8, .BGRA8, .RGBA8,
                                       .Gray16, .GrayAlpha16, .RGB16, .RGBA16]
    for format in Formats
    {
        var image = Image.create(37, 19, format)
        for i in image.byteCount
        {
            image.pixels[i] = cast(u8, (i * 73 + i / 7 * 17) & 255)
        }

        let ordinary   = expect image.encodeToBytes("image.png")
        let interlaced = expect image.encodeToBytes("image.png", Png.EncodeOptions{interlace: true})
        Swag.require(ordinary[28] == 0 and interlaced[28] == 1)

        let expected = expect Image.decode("image.png", ordinary.toSlice())
        let actual   = expect Image.decode("image.png", interlaced.toSlice())
        Swag.require(actual.width == 37 and actual.height == 19)
        Swag.require(actual.pixelFormat == expected.pixelFormat and actual.byteCount == expected.byteCount)
        Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
    }
}
