//! Format: ZSoft Paintbrush PCX decoder.
//! Supported: 24-bit RGB, 256-color palettes, grayscale, and low-bit-depth indexed images with byte RLE or raw rows.
//! Not supported: DCX containers or legacy CGA palette controls.
//! Role: Validates the header, reconstructs bounded scanlines, and expands their color planes.
//
#global #[Swag.StrictSafety]
#global namespace Pcx

using Core, Core.Errors, Core.Math

private const HeaderSize  = 128_u64
private const PaletteSize = 256_u64 * 3

internal struct Decoder {}

private struct Header
{
    width, height: s32
    bits, planes:  u8
    planeBytes:    u64
    compressed:    bool
}

private func readU16(source: [..] const u8, offset: u64)->s32
{
    return Math.readLittleEndian!{u16}(source, offset)
}

private impl Header
{
    func read(buffer: [..] const u8)->Header fail
    {
        if buffer.count < HeaderSize
        {
            fail InvalidFormatError{"PCX data is shorter than its header"}
        }

        let source = buffer
        if source[0] != 10
        {
            fail InvalidFormatError{"PCX signature is invalid"}
        }

        let version = source[1]
        if version != 0 and version != 2 and version != 3 and version != 4 and version != 5
        {
            fail UnsupportedFormatError{"unsupported PCX version"}
        }

        let encoding = source[2]
        if encoding > 1
        {
            fail UnsupportedFormatError{"unsupported PCX encoding"}
        }

        let width  = readU16(source, 8) - readU16(source, 4) + 1
        let height = readU16(source, 10) - readU16(source, 6) + 1
        if width <= 0 or height <= 0
        {
            fail InvalidFormatError{"PCX image window is inverted"}
        }

        let bits   = source[3]
        let planes = source[65]
        if not ((bits == 8 and (planes == 1 or planes == 3)) or
                (bits == 1 and planes >= 1 and planes <= 4) or
                ((bits == 2 or bits == 4) and planes == 1))
        {
            fail UnsupportedFormatError{"unsupported PCX plane layout"}
        }

        let planeBytes = cast(u64, readU16(source, 66))
        if planeBytes < (cast(u64, width) * bits + 7) / 8
        {
            fail InvalidFormatError{"PCX scanline stride is shorter than its image window"}
        }

        return {width, height, bits, planes, planeBytes, compressed: encoding == 1}
    }
}

private func readRleRow(input: [..] const u8, offset: *u64, output: [..] u8) fail
{
    let source = input
    let target = output
    var read   = deref offset
    var write  = 0_u64
    while write < output.count
    {
        if read >= input.count
        {
            fail InvalidFormatError{"PCX data ends inside a scanline"}
        }

        let token = source[read]
        read += 1
        if token < 0xC0
        {
            if input.count - read >= 7 and output.count - write >= 8
            {
                let word  = Slice.loadAt!{u64}(source, read - 1)
                let bytes = Math.littleEndianToNative(word)

                // A marker has both high bits set. The first byte is already known to be literal.
                let markers  = bytes & (bytes << 1) & 0x8080_8080_8080_8080_u64
                let literals = Math.trailingZeros(markers) >> 3
                Slice.storeAt(target, write, word)
                read  += literals - 1
                write += literals
            }
            else
            {
                target[write] = token
                write         += 1
            }

            continue
        }

        let count = cast(u64, token & 63)
        if count == 0 or count > output.count - write or read >= input.count
        {
            fail InvalidFormatError{"invalid PCX run length"}
        }

        if count <= 2
        {
            let sample = source[read]
            target[write] = sample
            target[write + count - 1] = sample
        }
        else
        {
            Slice.fill(target[write until write + count], source[read])
        }

        read  += 1
        write += count
    }

    deref offset = read
}

private func writeColor(target: [..] u8, at: u64, palette: [..] const u8, index: u8)
{
    let start = cast(u64, index) * 3
    target[at]     = palette[start]
    target[at + 1] = palette[start + 1]
    target[at + 2] = palette[start + 2]
}

private impl Header
{
    mtd const writeRow(source: [..] const u8, target: [..] u8, palette: [..] const u8, format: PixelFormat)
    {
        if .bits == 8 and .planes == 3
        {
            let green = source[.planeBytes to]
            let blue  = green[.planeBytes to]
            let width = cast(u64, .width)
            var x: u64
            while width - x >= 16
            {
                PackedPixel.storeTriplets16(target[x * 3 until x * 3 + 48],
                                            Slice.loadAt!{Simd.U8x16}(source, x),
                                            Slice.loadAt!{Simd.U8x16}(green, x),
                                            Slice.loadAt!{Simd.U8x16}(blue, x))
                x += 16
            }

            for pixel in x until width
            {
                target[pixel * 3]     = source[pixel]
                target[pixel * 3 + 1] = green[pixel]
                target[pixel * 3 + 2] = blue[pixel]
            }
        }
        else if .bits == 8
        {
            if format == .Gray8
            {
                Slice.copy(target[0 until .width], source[0 until .width])
                return
            }

            for x in .width
            {
                writeColor(target, cast(u64, x) * 3, palette, source[x])
            }
        }
        else if .planes == 1
        {
            let mask = cast(u8, (1 << .bits) - 1)
            for x in .width
            {
                let bit   = x * .bits
                let index = (source[bit >> 3] >> (8 - .bits - (bit & 7))) & mask
                if format == .Gray8
                {
                    target[x] = index == 0 ? 0_u8 : 255_u8
                }
                else
                {
                    writeColor(target, cast(u64, x) * 3, palette, index)
                }
            }
        }
        else
        {
            for x in .width
            {
                let byteOffset = cast(u64, x >> 3)
                let shift      = 7 - (x & 7)
                var index      = 0_u8
                for plane in .planes
                {
                    let bit = (source[plane * .planeBytes + byteOffset] >> shift) & 1
                    index |= bit << plane
                }

                writeColor(target, cast(u64, x) * 3, palette, index)
            }
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"PCX - ZSoft Paintbrush", ".pcx"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let header  = try Header.read(buffer)
        var format: PixelFormat = header.bits == 1 and header.planes == 1 ? .Gray8 : .RGB8
        var palette = buffer[16 to]
        var end     = buffer.count
        if header.bits == 8 and header.planes == 1
        {
            if end >= HeaderSize + PaletteSize + 1 and buffer[end - PaletteSize - 1] == 12
            {
                palette = buffer[end - PaletteSize to]
                end     -= PaletteSize + 1
            }
            else if readU16(buffer, 68) == 2
            {
                format = .Gray8
            }
            else
            {
                fail InvalidFormatError{"PCX 256-color image is missing its palette"}
            }
        }

        try options.checkImage(header.width, header.height, format)
        var result = Image.describe(header.width, header.height, format)
        if not options.decodePixels
        {
            return result
        }

        let rowBytes = header.planes * header.planeBytes
        let raster   = buffer[HeaderSize until end]
        let minimum  = header.compressed ? (rowBytes / 63) * 2 + Math.min(rowBytes % 63, 2_u64) : rowBytes
        if raster.count / cast(u64, header.height) < minimum
        {
            fail InvalidFormatError{"PCX data is too short for its image geometry"}
        }

        result.allocPixels()
        var row: Array!{u8}
        if header.compressed
        {
            row.resize(rowBytes)
        }

        // PCX scanlines are top-down, while Image stores the bottom row first.
        var offset = 0_u64
        for y in header.height
        {
            let target = result.pixels[cast(u64, header.height - 1 - y) * cast(u64, result.rowStride) until cast(u64, header.height - y) * cast(u64, result.rowStride)]
            if header.compressed
            {
                try readRleRow(raster, ref offset, row.toSlice())
                header.writeRow(row.toSlice(), target, palette, format)
            }
            else
            {
                header.writeRow(raster[offset until offset + rowBytes], target, palette, format)
                offset += rowBytes
            }
        }

        return result
    }
}
