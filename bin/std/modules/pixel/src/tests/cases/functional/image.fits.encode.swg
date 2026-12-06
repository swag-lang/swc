#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    const Packed: [18] u8 = [2, 5, 11, 3, 7, 12, 4, 8, 13, 1, 9, 14, 5, 10, 15, 6, 11, 16]
    const Planar: [18] u8 = [11, 12, 13, 14, 15, 16, 5, 7, 8, 9, 10, 11, 2, 3, 4, 1, 5, 6]
    for name in ["rgb.FITS", "rgb.FtS", "rgb.FiT"]
    {
        Swag.require(Image.canSave(name))
    }

    let image = Image.create(3, 2, .BGR8, Packed)
    let bytes = expect image.encodeToBytes("color.FTS")
    Swag.require(bytes.count == 5760)
    Swag.require(Memory.compare(bytes.storage(), "SIMPLE  = ".buffer, 10) == 0)
    Swag.require(bytes[29] == 'T')
    Swag.require(Memory.compare(bytes.storage() + 2880, Planar.buffer, Planar.count) == 0)
    for position in 2880 + Planar.count until bytes.count
    {
        Swag.require(bytes[position] == 0)
    }

    let decoded = expect Image.decode("color.fit", bytes.toSlice())
    Swag.require(decoded.width == 3 and decoded.height == 2 and decoded.pixelFormat == .RGB8)
    for pixel in 6
    {
        Swag.require(decoded.pixels[pixel * 3] == Packed[pixel * 3 + 2])
        Swag.require(decoded.pixels[pixel * 3 + 1] == Packed[pixel * 3 + 1])
        Swag.require(decoded.pixels[pixel * 3 + 2] == Packed[pixel * 3])
    }
}

#test
{
    const Words: [9] u16 = [0, 32767, 65535, 32768, 0, 1, 64000, 64888, 12345]
    const Wire:  [18] u8 = [0x80, 0x00, 0, 0, 0x7A, 0x00, 0xFF, 0xFF, 0x80, 0, 0x7D, 0x78,
                            0x7F, 0xFF, 0x80, 1, 0xB0, 0x39]
    let source = Swag.makeSlice(cast([*] const u8, Words.buffer), Words.count * 2)
    let image  = Image.create(3, 1, .RGB16, source)
    let bytes  = expect image.encodeToBytes("color.fits")
    Swag.require(Memory.compare(bytes.storage() + 2880, Wire.buffer, Wire.count) == 0)
    let result = expect Image.decode("color.fits", bytes.toSlice())
    Swag.require(result.pixelFormat == .RGB16 and result.pixels.count == source.count)
    Swag.require(Memory.compare(result.pixels.storage(), source.buffer, source.count) == 0)

    let gray    = Image.create(9, 1, .Gray16, source)
    let plane   = expect gray.encodeToBytes("words.fit")
    let decoded = expect Image.decode("words.fit", plane.toSlice())
    Swag.require(decoded.pixelFormat == .Gray16 and decoded.pixels.count == source.count)
    Swag.require(Memory.compare(decoded.pixels.storage(), source.buffer, source.count) == 0)
}

#test
{
    const Samples: [6] u32 = [0x80000000, 0x7F800000, 0x7F802345, 0x3F800000, 0xFF800000, 0x7FC01234]
    let source = Swag.makeSlice(cast([*] const u8, Samples.buffer), Samples.count * 4)
    for format in [PixelFormat.GrayF32, PixelFormat.RGBF32]
    {
        let planes = format == .GrayF32 ? 1_u64 : 3_u64
        let image  = Image.create(cast(s32, Samples.count / planes), 1, format, source)
        let bytes  = expect image.encodeToBytes("physical.fits")
        let words  = cast([*] const u32, bytes.storage() + 2880)
        let pixels = Samples.count / planes
        for plane in planes
        {
            for i in pixels
            {
                Swag.require(Math.bigEndianToNative(words[plane * pixels + i]) == Samples[i * planes + plane])
            }
        }
    }

    let rgba = Image.create(1, 1, .RGBA8)
    var outcome: Swag.Error
    discard catch rgba.encode("alpha.fits") into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

#test
{
    const Samples: [15] u16 = [0, 7, 14, 21, 28, 32767, 32768, 32769, 65534, 65535, 100, 200, 300, 400, 500]
    let source = Swag.makeSlice(cast([*] const u8, Samples.buffer), Samples.count * 2)
    let image  = Image.create(5, 3, .Gray16, source)
    Swag.require(Image.canSave("tile.fits.fz"))
    let rice     = expect image.encodeToBytes("words.fits.fz", Fits.EncodeOptions{compression: .Rice, tileRows: 2})
    let inferred = expect image.encodeToBytes("words.fits.fz", Fits.EncodeOptions{tileRows: 2})
    Swag.require(rice.count == inferred.count and Memory.compare(rice.storage(), inferred.storage(), rice.count) == 0)

    for compression in [Fits.Compression.Rice, .Gzip, .GzipShuffle]
    {
        let options = Fits.EncodeOptions{compression, tileRows: 2}
        let bytes   = expect image.encodeToBytes("words.fits.fz", options)
        Swag.require(bytes.count % 2880 == 0)
        let decoded = expect Image.decode("words.fits.fz", bytes.toSlice())
        Swag.require(decoded.width == 5 and decoded.height == 3 and decoded.pixelFormat == .Gray16)
        Swag.require(decoded.pixels.count == source.count)
        Swag.require(Memory.compare(decoded.pixels.storage(), source.buffer, source.count) == 0)
    }
}

#test
{
    const Samples: [9] f32 = [0, -0.5, 9.0, 0.125, -13.5, 18.0, 55.0, 18.0, 99.0]
    let source  = Swag.makeSlice(cast([*] const u8, Samples.buffer), Samples.count * 4)
    let image   = Image.create(3, 1, .RGBF32, source)
    let bytes   = expect image.encodeToBytes("float.fz")
    let decoded = expect Image.decode("float.fz", bytes.toSlice())
    Swag.require(decoded.width == 3 and decoded.height == 1 and decoded.pixelFormat == .RGBF32)
    Swag.require(decoded.pixels.count == source.count and Memory.compare(decoded.pixels.storage(), source.buffer, source.count) == 0)

    var grayscale   = Image.create(19, 3, .GrayF32)
    let graySamples = cast([*] f32, grayscale.pixels.storage())
    for index in grayscale.byteCount / 4
    {
        graySamples[index] = Samples[index % Samples.count]
    }

    for compression in [Fits.Compression.Gzip, .GzipShuffle]
    {
        let settings = Fits.EncodeOptions{compression, tileRows: 2}
        let file     = expect grayscale.encodeToBytes("grayscale.fz", settings)
        let pixels   = expect Image.decode("grayscale.fz", file.toSlice())
        Swag.require(pixels.pixelFormat == .GrayF32 and pixels.width == 19 and pixels.height == 3)
        Swag.require(Slice.equals(pixels.pixels.toSlice(), grayscale.pixels.toSlice()))
    }

    var result: Swag.Error
    discard catch image.encode("float.fz", Fits.EncodeOptions{compression: .Rice}) into result
    Swag.require(result.value() is UnsupportedFormatError)
    discard catch image.encode("float.fz", Fits.EncodeOptions{compression: .None}) into result
    Swag.require(result.value() is BadParameterError)
}

#test
{
    var image = Image.create(513, 521, .Gray16)
    let words = cast([*] u16, image.pixels.storage())
    for index in image.byteCount / 2
    {
        words[index] = cast #wrap(u16, 11 * index ^ (index >> 3))
    }

    const Compressions: [2] Fits.Compression = [.GzipShuffle, .HCompress]
    for compression in Compressions
    {
        let settings = Fits.EncodeOptions{compression: compression, tileRows: 8}
        let bytes    = expect image.encodeToBytes("complete.fz", settings)
        var serialAllocator: Swag.ScratchAllocator
        serialAllocator.setCapacity(4096, unwrap Swag.getContext().allocator)
        defer serialAllocator.release()
        let allocator: Swag.IAllocator = ref serialAllocator
        Memory.withAllocator(allocator)
        {
            let serial = expect image.encodeToBytes("complete.fz", settings)
            Swag.require(Slice.equals(bytes.toSlice(), serial.toSlice()))
        }

        let decoded = expect Image.decode("complete.fz", bytes.toSlice())
        Swag.require(decoded.width == image.width and
                     decoded.height == image.height and
                     decoded.pixelFormat == image.pixelFormat)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), image.pixels.toSlice()))
    }
}

#test
{
    const Options = Fits.EncodeOptions{.Plio, 1}
    var mask  = Image.create(4109, 3, .Gray16)
    let words = cast([*] u16, mask.pixels.storage())
    Memory.clear(words, mask.byteCount)
    words[4095] = 65535
    words[4100] = 32768
    for index in 4109 until 8218
    {
        words[index] = 49152
    }

    let file    = expect mask.encodeToBytes("mask.fz", Options)
    let decoded = expect Image.decode("mask.fz", file.toSlice())
    Swag.require(decoded.width == mask.width and decoded.height == mask.height and decoded.pixelFormat == .Gray16)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), mask.pixels.toSlice()))

    // An empty final row needs only the seven-word PLIO header.
    let entries = cast([*] const u32, file.storage() + 2 * 2880)
    Swag.require(Math.bigEndianToNative(entries[4]) == 7)

    const Colors: [12] u8 = [19, 0, 7, 4, 17, 0, 27, 38, 13, 144, 125, 6]
    let bgr     = Image.create(2, 2, .BGR8, Colors)
    let rgbFile = expect bgr.encodeToBytes("color.fits", Options)
    let rgb     = expect Image.decode("color.fits", rgbFile.toSlice())
    Swag.require(rgb.pixelFormat == .RGB8)
    for index in 4
    {
        Swag.require(rgb.pixels[index * 3] == Colors[index * 3 + 2])
        Swag.require(rgb.pixels[index * 3 + 1] == Colors[index * 3 + 1])
        Swag.require(rgb.pixels[index * 3 + 2] == Colors[index * 3])
    }

    let real = Image.create(2, 2, .GrayF32)
    var outcome: Swag.Error
    discard catch real.encodeToBytes("invalid.fz", Options) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

#test
{
    const Options = Fits.EncodeOptions{.HCompress, 5}
    var image = Image.create(13, 11, .Gray16)
    let words = cast([*] u16, image.pixels.storage())
    for index in 143
    {
        words[index] = cast #wrap(u16, 521 * index + 2749 * (index % 12))
    }

    words[0]   = 0
    words[142] = 65535
    let file = expect image.encodeToBytes("lossless.fz", Options)
    Swag.require(Memory.compare(file.storage() + 2880 + 14 * 80, "ZTILE2  ".buffer, 8) == 0)
    Swag.require(file[2880 + 14 * 80 + 29] == '6')
    let decoded = expect Image.decode("lossless.fz", file.toSlice())
    Swag.require(decoded.width == 13 and decoded.height == 11 and decoded.pixelFormat == .Gray16)
    Swag.require(Slice.equals(image.pixels.toSlice(), decoded.pixels.toSlice()))

    var bgr = Image.create(5, 7, .BGR8)
    for index in bgr.byteCount
    {
        bgr.pixels[index] = cast #wrap(u8, 41 * index)
    }

    let color = expect bgr.encodeToBytes("color.fits", Options)
    let rgb   = expect Image.decode("color.fits", color.toSlice())
    Swag.require(rgb.pixelFormat == .RGB8)
    for index in 35
    {
        Swag.require(rgb.pixels[index * 3] == bgr.pixels[index * 3 + 2])
        Swag.require(rgb.pixels[index * 3 + 1] == bgr.pixels[index * 3 + 1])
        Swag.require(rgb.pixels[index * 3 + 2] == bgr.pixels[index * 3])
    }

    let line = Image.create(3, 5, .Gray8)
    var outcome: Swag.Error
    discard catch line.encodeToBytes("invalid.fz", Options) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    let floating = Image.create(7, 5, .GrayF32)
    discard catch floating.encodeToBytes("invalid.fz", Options) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

#test
{
    const Width  = 513_u64
    const Height = 1025_u64
    var image  = Image.create(cast(s32, Width), cast(s32, Height), .Gray16)
    let source = cast([*] u16, image.pixels.storage())
    Memory.clear(source, image.byteCount)
    for row in Height
    {
        source[row * Width + row % Width] = 65535
        source[row * Width + Width - 1]   = 32768
    }

    let file      = expect image.encodeToBytes("large-words.fz", Fits.EncodeOptions{.HCompress, cast(u32, Height)})
    let roundtrip = expect Image.decode("large-words.fz", file.toSlice())
    Swag.require(roundtrip.pixelFormat == .Gray16 and Slice.equals(image.pixels.toSlice(), roundtrip.pixels.toSlice()))
}

#test
{
    const Options = Fits.EncodeOptions{.HCompress, 95}
    var image  = Image.create(97, 95, .Gray16)
    let source = cast([*] u16, image.pixels.storage())
    let count  = image.byteCount / 2
    for index in count
    {
        source[index] = 32767
    }

    let constant = expect image.encodeToBytes("constant.fz", Options)
    let tile     = cast([*] const u32, constant.storage() + 2 * 2880)
    Swag.require(Math.bigEndianToNative(tile[0]) == 26)
    let decoded = expect Image.decode("constant.fz", constant.toSlice())
    Swag.require(decoded.pixelFormat == .Gray16 and Slice.equals(image.pixels.toSlice(), decoded.pixels.toSlice()))

    source[count - 1] = 32768
    let changed = expect image.encodeToBytes("changed.fz", Options)
    let after   = expect Image.decode("changed.fz", changed.toSlice())
    Swag.require(Slice.equals(image.pixels.toSlice(), after.pixels.toSlice()))
}
