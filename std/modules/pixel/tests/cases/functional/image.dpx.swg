#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

func putDpx16(bytes: [..] u8, value: u16, big: bool)
{
    Slice.storeAt(bytes, 0, cast(u16, big ? Math.nativeToBigEndian(value) : Math.nativeToLittleEndian(value)))
}

func putDpx32(bytes: [..] u8, value: u32, big: bool)
{
    Slice.storeAt(bytes, 0, cast(u32, big ? Math.nativeToBigEndian(value) : Math.nativeToLittleEndian(value)))
}

func makeDpx(raster: [..] const u8, columns, rows: u32, descriptor, depth: u8, packing, orientation: u16, big: bool, padding: u32 = 0)->Array!{u8}
{
    const HeaderSize = 2048
    var result: Array!{u8}
    result.resize(HeaderSize)
    let header = result.toSlice()
    Slice.copy(header[0 until 4], Slice.asBytes(big ? "SDPX" : "XPDS")[0 until 4])
    Slice.copy(header[8 until 8 + 4], Slice.asBytes("V2.0")[0 until 4])
    putDpx32(header[4 until header.count], HeaderSize, big)
    putDpx32(header[16 until header.count], HeaderSize + cast(u32, raster.count), big)
    putDpx16(header[768 until header.count], orientation, big)
    putDpx16(header[770 until header.count], 1, big)
    putDpx32(header[772 until header.count], columns, big)
    putDpx32(header[776 until header.count], rows, big)
    header[800] = descriptor
    header[803] = depth
    putDpx16(header[804 until header.count], packing, big)
    putDpx32(header[808 until header.count], HeaderSize, big)
    putDpx32(header[812 until header.count], padding, big)
    result.add(raster)
    return #move result
}

#test
{
    const Pixels:   [8] u8    = [1, 2, 3, 0xFF, 4, 5, 6, 0xFF]
    const Expected: [8][6] u8 = [
        [4, 5, 6, 1, 2, 3], [6, 5, 4, 3, 2, 1], [1, 2, 3, 4, 5, 6], [3, 2, 1, 6, 5, 4],
        [3, 6, 2, 5, 1, 4], [6, 3, 5, 2, 4, 1], [1, 4, 2, 5, 3, 6], [4, 1, 5, 2, 6, 3]]
    for i in 8
    {
        let dpx   = makeDpx(Pixels, 3, 2, 6, 8, 0, cast(u16, i), i & 1 != 0, 1)
        let image = expect Image.decode("image.DPX", dpx.toSlice())
        Swag.require(image.width == (i < 4 ? 3 : 2) and image.height == (i < 4 ? 2 : 3))
        Swag.require(image.pixelFormat == .Gray8 and Slice.equals(image.pixels.toSlice(), Expected[i]))
        let probe = expect Image.decode("image.dpx", dpx.toSlice(), {decodePixels: false})
        Swag.require(probe.width == image.width and probe.height == image.height and probe.pixels.isEmpty())
    }
}

#test
{
    const Pixels:   [8] u8 = [255, 8, 24, 48, 127, 116, 22, 234]
    const Expected: [8] u8 = [48, 24, 8, 255, 234, 22, 116, 127]
    let dpx   = makeDpx(Pixels, 2, 1, 52, 8, 0, 0, false)
    let image = expect Image.decode("image.dpx", dpx.toSlice())
    Swag.require(image.pixelFormat == .RGBA8 and Slice.equals(image.pixels.toSlice(), Expected))

    var reader = expect ImageReader.decode("image.dpx", dpx.toSlice())
    Swag.require(reader.info.frames.count == 1 and reader.info.frames[0].pixelFormat == .RGBA8)
    let loaded = expect reader.read(0)
    Swag.require(Slice.equals(loaded.pixels.toSlice(), Expected))
}

#test
{
    const Samples: [15] u32 = [0, 511, 1023, 1, 117, 312, 847, 982, 130, 88, 25, 571, 1019, 560, 711]
    for big in [false, true]
    {
        for packing in [0_u16, 1, 2]
        {
            var raster: [20] u8
            if packing == 0
            {
                // Pack the 150 bits as five little-bit-order words in the selected byte order.
                var words: [5] u32
                for sample, i in Samples
                {
                    let at  = i * 10
                    let bit = cast(u32, at % 32)
                    words[at / 32] |= sample << bit
                    if bit > 22
                    {
                        words[at / 32 + 1] |= sample >> (32 - bit)
                    }
                }

                for word, i in words
                {
                    putDpx32(raster[i * 4 until raster.count], word, big)
                }
            }
            else
            {
                for i in 5
                {
                    let word = (Samples[i * 3] << 20 | Samples[i * 3 + 1] << 10 | Samples[i * 3 + 2]) << (packing == 1 ? 2 : 0)
                    putDpx32(raster[i * 4 until raster.count], word, big)
                }
            }

            let dpx   = makeDpx(raster, 5, 1, 50, 10, packing, 0, big)
            let image = expect Image.decode("image.dpx", dpx.toSlice())
            Swag.require(image.pixelFormat == .RGB16)
            let pixels = pixelValues!{u16}(image.pixels.toSlice())
            for sample, i in Samples
            {
                Swag.require(pixels[i] == cast(u16, (sample * 65535 + 511) / 1023))
            }
        }
    }
}

#test
{
    const Samples: [9] u32 = [0x00A, 0x046, 0x09B, 0x100, 0xBC7, 0xFEB, 0xD4A, 0x234, 0xFFF]
    for big in [false, true]
    {
        for packing in [0_u16, 1, 2]
        {
            var raster: [18] u8
            var length = 18_u64
            if packing == 0
            {
                // This bit arrangement crosses 32-bit word boundaries twice.
                const Words: [4] u32 = [0x9B04_600A, 0xBBC7_1000, 0x234D_4AFE, 0x0000_0FFF]
                for word, i in Words
                {
                    putDpx32(raster[i * 4 until raster.count], word, big)
                }

                length = 16
            }
            else
            {
                for sample, i in Samples
                {
                    putDpx16(raster[i * 2 until raster.count], cast(u16, sample << (packing == 1 ? 4 : 0)), big)
                }
            }

            let dpx   = makeDpx(raster[until length], 3, 1, 50, 12, packing, 0, big)
            let image = expect Image.decode("image.dpx", dpx.toSlice())
            Swag.require(image.pixelFormat == .RGB16)
            let pixels = pixelValues!{u16}(image.pixels.toSlice())
            for sample, i in Samples
            {
                Swag.require(pixels[i] == cast(u16, (sample * 65535 + 2047) / 4095))
            }
        }
    }
}

#test
{
    for big in [false, true]
    {
        var channels: [18] u8
        for i in 9
        {
            putDpx16(channels[i * 2 until channels.count], cast(u16, (i * 7543 + 377)), big)
        }

        let dpx   = makeDpx(channels, 3, 1, 50, 16, 0, 0, big)
        let image = expect Image.decode("image.dpx", dpx.toSlice())
        Swag.require(image.pixelFormat == .RGB16)
        let output = pixelValues!{u16}(image.pixels.toSlice())
        for i in 9
        {
            Swag.require(output[i] == cast(u16, (i * 7543 + 377)))
        }

        const FloatCodes: [5] u32 = [0x3F00_0000, 0xBE80_0000, 0x3F80_0000, 0x4000_0000, 0x3F40_0000]
        var floatRaster: [20] u8
        for code, i in FloatCodes
        {
            putDpx32(floatRaster[i * 4 until floatRaster.count], code, big)
        }

        let floatDpx   = makeDpx(floatRaster, 5, 1, 6, 32, 0, 0, big)
        let floatImage = expect Image.decode("image.dpx", floatDpx.toSlice())
        Swag.require(floatImage.pixelFormat == .GrayF32)
        let words = pixelValues!{u32}(floatImage.pixels.toSlice())
        for code, i in FloatCodes
        {
            Swag.require(words[i] == code)
        }
    }
}

#test
{
    var dpx = makeDpx([1_u8, 2, 3, 0, 4, 5, 6, 0], 3, 2, 6, 8, 0, 0, true, 1)
    requireError(try Image.decode("limited.dpx", dpx.toSlice(), {maxPixels: 5}), UnsupportedFormatError)
    requireError(try Image.decode("limited-input.dpx", dpx.toSlice(), {maxInputBytes: dpx.count - 1}), UnsupportedFormatError)
    requireError(try Image.decode("short.dpx", dpx.toSlice()[until dpx.count - 1], {decodePixels: false}), InvalidFormatError)

    putDpx32(dpx.toSlice()[16 until dpx.count], 2050, true)
    let staleSize = expect Image.decode("image.dpx", dpx.toSlice())
    Swag.require(staleSize.width == 3 and staleSize.height == 2)
    putDpx32(dpx.toSlice()[808 until dpx.count], Swag.U32.Max - 3, true)
    requireError(try Image.decode("offset.dpx", dpx.toSlice()), InvalidFormatError)
}

#test
{
    const Pixels: [8] u8 = [0xA1, 0x80, 0x00, 0x03, 0x80, 0, 0, 0]
    for big in [false, true]
    {
        let bytes = makeDpx(Pixels, 33, 1, 6, 1, 0, 0, big)
        let image = expect Image.decode("mask.dpx", bytes.toSlice())
        Swag.require(image.pixelFormat == .Gray8 and image.width == 33 and image.height == 1)
        for x in 33
        {
            let set = x == 0 or x == 2 or x == 7 or x == 8 or x == 30 or x == 31 or x == 32
            Swag.require(image.pixels[x] == (set ? 255 : 0))
        }
    }
}
