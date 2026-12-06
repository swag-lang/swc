#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func putCineonWord(bytes: [*] u8, value: u32, big: bool)
{
    cast([*] u32, bytes)[0] = big ? Math.nativeToBigEndian(value) : Math.nativeToLittleEndian(value)
}

func makeCineon(raster: [..] const u8, columns, rows: u32, channels, depth, packing: u8, big: bool, orientation: u8 = 0, linePad: u32 = 0, endPad: u32 = 0)->Array!{u8}
{
    const HeaderSize = 1024
    var result: Array!{u8}
    result.resize(HeaderSize)
    let header = result.storage()
    putCineonWord(header, 0x802A_5FD7, big)
    putCineonWord(header + 4, HeaderSize, big)
    putCineonWord(header + 8, HeaderSize, big)
    putCineonWord(header + 20, HeaderSize + cast(u32, raster.count), big)
    Memory.copy(header + 24, "V4.5".buffer, 4)
    header[192] = orientation
    header[193] = channels
    for i in channels
    {
        let field = header + 196 + i * 28
        field[1] = channels == 1 ? 0 : cast(u8, i + 1)
        field[2] = depth
        putCineonWord(field + 4, columns, big)
        putCineonWord(field + 8, rows, big)
    }

    header[681] = packing
    putCineonWord(header + 684, linePad, big)
    putCineonWord(header + 688, endPad, big)
    result.add(raster)
    return #move result
}

#test
{
    const Raster:   [9] u8    = [1, 2, 3, 0xEE, 4, 5, 6, 0xFF, 0xCD]
    const Expected: [8][6] u8 = [
        [4, 5, 6, 1, 2, 3], [1, 2, 3, 4, 5, 6], [6, 5, 4, 3, 2, 1], [3, 2, 1, 6, 5, 4],
        [3, 6, 2, 5, 1, 4], [6, 3, 5, 2, 4, 1], [1, 4, 2, 5, 3, 6], [4, 1, 5, 2, 6, 3]]
    for i in 8
    {
        let bytes = makeCineon(Raster, 3, 2, 1, 8, 1, i & 1 == 0, cast(u8, i), 1, 1)
        let image = expect Image.decode("plate.CIN", bytes.toSlice())
        Swag.require(image.width == (i < 4 ? 3 : 2) and image.height == (i < 4 ? 2 : 3))
        Swag.require(image.pixelFormat == .Gray8 and Slice.equals(image.pixels.toSlice(), Expected[i]))
        let probe = expect Image.decode("plate.cin", bytes.toSlice(), {decodePixels: false})
        Swag.require(probe.width == image.width and probe.height == image.height and probe.pixels.isEmpty())
    }

    let bytes  = makeCineon(Raster, 3, 2, 1, 8, 0, true, 0, 1, 1)
    var reader = expect ImageReader.decode("plate.cin", bytes.toSlice())
    Swag.require(reader.info.frames.count == 1 and reader.info.frames[0].pixelFormat == .Gray8)
    let image = expect reader.read(0)
    Swag.require(Slice.equals(image.pixels.toSlice(), Expected[0]))
}

#test
{
    const Samples: [15] u32   = [0, 513, 1023, 926, 1, 71, 128, 777, 258, 891, 246, 57, 38, 190, 999]
    const Groups:  [3][5] u32 = [
        [0xBFF8_0400, 0x011C_01E7, 0xED02_C248, 0x260E_4F6D, 0x003E_72F8],
        [0x0020_1FFC, 0xE780_111C, 0x2030_9408, 0xDECF_60E4, 0x098B_EF9C],
        [0x0008_07FF, 0x39E0_0447, 0x080C_2502, 0x37B3_D839, 0x0262_FBE7]]
    for big in [true, false]
    {
        for packing, i in [0_u8, 5, 6]
        {
            var raster: [20] u8
            for value, word in Groups[i]
            {
                putCineonWord(raster.buffer + word * 4, value, big)
            }

            var bytes = makeCineon(raster, 5, 1, 3, 10, packing, big)

            // Negative film codes are still delivered in stored order.
            bytes.storage()[683] = 1
            let image = expect Image.decode("plate.cin", bytes.toSlice())
            Swag.require(image.pixelFormat == .RGB16 and image.width == 5 and image.height == 1)
            let pixels = cast([*] const u16, image.pixels.storage())
            for sample, index in Samples
            {
                Swag.require(pixels[index] == cast(u16, (sample * 65535 + 511) / 1023))
            }
        }
    }
}

#test
{
    // Five monochrome fields fill the first word and part of the second.
    const Samples: [5] u32 = [4, 43, 1023, 738, 29]
    for big in [true, false]
    {
        for packing in [5_u8, 6]
        {
            var raster: [8] u8
            let word = (4_u32 << 20) | (43 << 10) | 1023
            putCineonWord(raster.buffer, word << (packing == 5 ? 2 : 0), big)
            putCineonWord(raster.buffer + 4, packing == 5 ? (738_u32 << 22) | (29 << 12) : (738_u32 << 10) | 29, big)
            let bytes = makeCineon(raster, 5, 1, 1, 10, packing, big)
            let image = expect Image.decode("mono.cin", bytes.toSlice())
            Swag.require(image.pixelFormat == .Gray16)
            let pixels = cast([*] const u16, image.pixels.storage())
            for sample, i in Samples
            {
                Swag.require(pixels[i] == cast(u16, (sample * 65535 + 511) / 1023))
            }
        }
    }
}

#test
{
    // The high flag lets the blue field and the next red field share a longword.
    const Raster:  [12] u8 = [0x01, 0x23, 0x45, 0, 0x6A, 0xBD, 0xEF, 0, 0x31, 0x8C, 0x95, 0]
    const Samples: [6] u32 = [0x012, 0x345, 0x6AB, 0xDEF, 0x318, 0xC95]
    let bytes = makeCineon(Raster, 2, 1, 3, 12, 0x85, true)
    let image = expect Image.decode("packed.cin", bytes.toSlice())
    Swag.require(image.pixelFormat == .RGB16)
    let pixels = cast([*] const u16, image.pixels.storage())
    for sample, i in Samples
    {
        Swag.require(pixels[i] == cast(u16, (sample * 65535 + 2047) / 4095))
    }

    const Tight: [12] u8 = [0x01, 0x20, 0x34, 0x50, 0x6A, 0xB0, 0xDE, 0xF0, 0x31, 0x80, 0xC9, 0x50]
    var unmarked = makeCineon(Tight, 2, 1, 3, 12, 5, true)
    unmarked.storage()[197] = 0
    unmarked.storage()[225] = 0
    unmarked.storage()[253] = 0
    let compatible = expect Image.decode("image-magick.cin", unmarked.toSlice())
    Swag.require(Slice.equals(compatible.pixels.toSlice(), image.pixels.toSlice()))
}

#test
{
    const Samples: [6] u16 = [0x0234, 0x67FF, 0x1234, 0xFEDC, 0xFFFF, 0x1122]
    for big in [true, false]
    {
        var raster: [16] u8

        // At most one pixel per longword group leaves the fourth word slot empty.
        for pixel in 2
        {
            let at = pixel * 3
            putCineonWord(raster.buffer + pixel * 8, (cast(u32, Samples[at]) << 16) | Samples[at + 1], big)
            putCineonWord(raster.buffer + pixel * 8 + 4, Samples[at + 2], big)
        }

        let bytes = makeCineon(raster, 2, 1, 3, 16, 6, big)
        let image = expect Image.decode("words.cin", bytes.toSlice())
        Swag.require(image.pixelFormat == .RGB16)
        let pixels = cast([*] const u16, image.pixels.storage())
        for sample, i in Samples
        {
            Swag.require(pixels[i] == sample)
        }
    }
}

#test
{
    var bytes = makeCineon([1_u8, 2], 2, 1, 1, 8, 0, false)
    var error: Swag.Error
    let valid = bytes.toSlice()
    discard catch Image.decode("limited.cin", valid, {maxPixels: 1}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Image.decode("limited.cin", valid, {maxDecodedBytes: 1}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Image.decode("short.cin", valid[until valid.count - 1], {decodePixels: false}) into error
    Swag.require(error.value() is InvalidFormatError)

    let header = bytes.storage()
    header[197] = 255
    discard catch Image.decode("metric.cin", valid) into error
    Swag.require(error.value() is UnsupportedFormatError)
    header[197] = 0
    header[681] = 1
    header[198] = 12
    discard catch Image.decode("cell.cin", valid) into error
    Swag.require(error.value() is InvalidFormatError)
    header[681] = 0
    header[198] = 8
    putCineonWord(header + 20, 1024, false)
    let image = expect Image.decode("stale-size.cin", valid)
    Swag.require(image.width == 2 and image.height == 1)
    putCineonWord(header + 4, Swag.U32.Max - 3, false)
    discard catch Image.decode("offset.cin", valid) into error
    Swag.require(error.value() is InvalidFormatError)
}
