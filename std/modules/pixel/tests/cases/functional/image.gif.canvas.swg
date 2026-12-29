#global #[Swag.StrictSafety]
#global private

using Core

const Header:  [13] u8 = ['G', 'I', 'F', '8', '9', 'a', 2, 0, 2, 0, 0, 0, 0]
const Palette: [6] u8  = [10, 20, 30, 40, 50, 60]

// Appends an image whose LZW codes keep the starting width, with clears before the dictionary grows.
func addFrame(file: *ConcatBuffer, x, y, width, height: u16, pixels: [..] const u8, palette: [..] const u8 = Palette, codeSize = 2_u8, interlaced = false)
{
    file.addNative(','_u8)
    for value in [x, y, width, height]
    {
        file.addLittleEndian(value)
    }

    file.addNative((palette.count ? 0x80_u8 : 0) | (interlaced ? 0x40_u8 : 0))
    file.addBytes(palette)
    file.addNative(codeSize)

    var data:         Array!{u8}
    var bits, filled: u32
    let clear = 1_u32 << codeSize
    for step in pixels.count * 2 + 1
    {
        let code = step == pixels.count * 2 ? clear + 1 : step & 1 ? cast(u32, pixels[step / 2]) : clear
        bits   |= code << filled
        filled += codeSize + 1
        while filled >= 8 or (step == pixels.count * 2 and filled)
        {
            data.add(cast(u8, bits & 0xFF))
            bits   >>= 8
            filled = filled > 8 ? filled - 8 : 0
        }
    }

    file.addNative(cast(u8, data.count))
    file.addBytes(data.toSlice())
    file.addNative(0_u8)
}

func finish(file: *ConcatBuffer, tail = ";")->Array!{u8}
{
    file.addBytes(cast([..] const u8, tail))
    return file.toArray()
}

func requireReds(image: Image, expected: [4] u8)
{
    for value, index in expected
    {
        let i = cast(s32, index)
        Swag.require(image.pixelColor(i % 2, i / 2).r == value)
    }
}

// The canvas clips frames that cross its edges, in both row orders.
#test
{
    for interlaced in [false, true]
    {
        // Rows 0, 2 and 1 are stored in this order when the frame is interlaced.
        const Progressive: [9] u8 = [0, 1, 1, 1, 0, 0, 1, 1, 1]
        const Interlaced:  [9] u8 = [0, 1, 1, 1, 1, 1, 1, 0, 0]
        var file: ConcatBuffer
        file.addBytes(Header)
        addFrame(ref file, 0, 0, 3, 3, interlaced ? Interlaced : Progressive, interlaced: interlaced)
        addFrame(ref file, 1, 1, 9, 1, [1, 0, 0, 0, 0, 0, 0, 0, 0])
        let bytes = finish(ref file)
        let first = expect Image.decode("clipped.gif", bytes.toSlice())
        requireReds(first, [10, 40, 40, 10])

        var reader = expect ImageReader.decode("clipped.gif", bytes.toSlice())
        Swag.require(reader.info.frames.count == 2)
        Swag.require(reader.info.frames[1].width == 1 and reader.info.frames[1].height == 1)
        requireReds(expect reader.read(0), [10, 40, 40, 10])
        requireReds(expect reader.read(1), [10, 40, 40, 40])

        // The stored rectangle counts in the limits, because its indices are decoded first.
        requireError(try Image.decode("clipped.gif", bytes.toSlice(), {maxPixels: 8}), Errors.UnsupportedFormatError)
    }
}

// A frame outside the canvas shows nothing.
#test
{
    var file: ConcatBuffer
    file.addBytes(Header)
    addFrame(ref file, 2, 0, 2, 2, [1, 1, 1, 1])
    addFrame(ref file, 0, 0, 2, 2, [0, 1, 1, 0])
    addFrame(ref file, 0xFFFF, 0xFFFF, 2, 2, [1, 1, 1, 1])
    let bytes = finish(ref file)
    requireReds(expect Image.decode("outside.gif", bytes.toSlice()), [10, 40, 40, 10])
    var reader = expect ImageReader.decode("outside.gif", bytes.toSlice())
    Swag.require(reader.info.frames.count == 1)
    requireReds(expect reader.read(0), [10, 40, 40, 10])

    var empty: ConcatBuffer
    empty.addBytes(Header)
    addFrame(ref empty, 2, 0, 2, 2, [1, 1, 1, 1])
    requireError(try Image.decode("outside.gif", finish(ref empty).toSlice()), Errors.InvalidFormatError)
}

// A frame without any color table is gray, and code sizes can exceed the eight bits of an index.
#test
{
    for codeSize in [8_u8, 11]
    {
        var file: ConcatBuffer
        file.addBytes(Header)
        addFrame(ref file, 0, 0, 2, 2, [0, 200, 255, 7], "", codeSize)
        requireReds(expect Image.decode("gray.gif", finish(ref file).toSlice()), [0, 200, 255, 7])
    }

    // Clear, then the literal 256 on twelve bits.
    var wide: ConcatBuffer
    wide.addBytes(Header)
    wide.addBytes([','_u8, 0, 0, 0, 0, 1, 0, 1, 0, 0, 11, 5, 0x00, 0x08, 0x10, 0x01, 0x08, 0])
    requireError(try Image.decode("gray.gif", finish(ref wide).toSlice()), Errors.InvalidFormatError)
}

// Bytes that are not a block end the animation after its first frame.
#test
{
    var file: ConcatBuffer
    file.addBytes(Header)
    addFrame(ref file, 0, 0, 2, 2, [0, 1, 1, 0])
    let bytes  = finish(ref file, "GIF89a")
    let reader = expect ImageReader.decode("tail.gif", bytes.toSlice())
    Swag.require(reader.info.frames.count == 1)
    requireReds(expect Image.decode("tail.gif", bytes.toSlice()), [10, 40, 40, 10])
}
