//! Format: Silicon Graphics RGB image decoder.
//! Supported: 8- and 16-bit Gray, RGB, and RGBA channels, stored verbatim or in RLE rows.
//! Role: Validates SGI layout and packs its bottom-up channel planes into Pixel images.
//
#global #[Swag.StrictSafety]
#global namespace Sgi

using Core, Core.Errors, Core.Math

private const HeaderSize = 512_u64
private const Magic      = 474_u16

// Decodes Silicon Graphics RGB images into packed Pixel storage.
internal struct Decoder {}

private struct Layout
{
    width, height: s32
    format:        PixelFormat
    compressed:    bool
    tableBytes:    u64
    bytes:         [..] const u8
}

private impl Layout
{
    func parse(bytes: [..] const u8)->Layout fail
    {
        if bytes.count < HeaderSize
        {
            fail InvalidFormatError{"SGI image header is truncated"}
        }

        if Math.readBigEndian!{u16}(bytes, 0) != Magic
        {
            fail InvalidFormatError{"SGI image signature is invalid"}
        }

        let storage     = bytes[2]
        let sampleBytes = bytes[3]
        let dimension   = Math.readBigEndian!{u16}(bytes, 4)
        let width       = Math.readBigEndian!{u16}(bytes, 6)
        let height      = Math.readBigEndian!{u16}(bytes, 8)
        let channels    = Math.readBigEndian!{u16}(bytes, 10)
        let mapKind     = Math.bigEndianToNative((Slice.loadAt!{u32}(bytes, 104)))
        if not width or
           not height or
           dimension < 1 or
           dimension > 3 or
           (dimension == 1 and (height != 1 or channels != 1))
        {
            fail InvalidFormatError{"SGI image dimensions are invalid"}
        }

        if storage > 1
        {
            fail UnsupportedFormatError{"unsupported SGI image storage type"}
        }

        if sampleBytes != 1 and sampleBytes != 2
        {
            fail UnsupportedFormatError{"unsupported SGI image channel depth"}
        }

        if mapKind
        {
            fail UnsupportedFormatError{"unsupported SGI image color map"}
        }

        var format: PixelFormat
        switch channels
        {
        case 1:  format = sampleBytes == 1 ? .Gray8 : .Gray16
        case 3:  format = sampleBytes == 1 ? .RGB8 : .RGB16
        case 4:  format = sampleBytes == 1 ? .RGBA8 : .RGBA16
        default: fail UnsupportedFormatError{"unsupported SGI image channel count"}
        }

        let rowCount   = cast(u64, height) * channels
        let tableBytes = storage == 1 ? rowCount * 4 : 0_u64
        let minimum    = storage == 1 ? tableBytes * 2 : rowCount * width * sampleBytes
        if minimum > bytes.count - HeaderSize
        {
            fail InvalidFormatError{"SGI image scanline data is truncated"}
        }

        if storage == 1
        {
            let startTable = bytes[HeaderSize until HeaderSize + tableBytes]
            let sizeTable  = bytes[HeaderSize + tableBytes until HeaderSize + tableBytes * 2]
            let raster     = HeaderSize + tableBytes * 2

            // Each packet uses at least two words and holds at most 127 samples.
            let minRowBytes = ((cast(u64, width) + 126) / 127 * 2) * sampleBytes
            for row in rowCount
            {
                let start  = cast(u64, Math.readBigEndian!{u32}(startTable, row * 4))
                let length = cast(u64, Math.readBigEndian!{u32}(sizeTable, row * 4))
                if start < raster or
                   start > bytes.count or
                   length > bytes.count - start or
                   length < minRowBytes
                {
                    fail InvalidFormatError{"SGI image scanline range is invalid"}
                }
            }
        }

        return Layout{
            width: cast(s32, width),
            height: cast(s32, height),
            format: format,
            compressed: storage == 1,
            tableBytes: tableBytes,
            bytes: bytes}
    }

    mtd const expandRow!{B: u64}(rowIndex: u64, destination: [..] u8, width: u64) fail
    {
        let startTable = .bytes[HeaderSize until HeaderSize + .tableBytes]
        let sizeTable  = .bytes[HeaderSize + .tableBytes until HeaderSize + .tableBytes * 2]
        let start      = cast(u64, Math.readBigEndian!{u32}(startTable, rowIndex * 4))
        let length     = cast(u64, Math.readBigEndian!{u32}(sizeTable, rowIndex * 4))
        let source     = .bytes[start until start + length]
        let size       = width * B
        var written, offset: u64
        while length - offset >= B
        {
            // In a two-byte packet control word only the low byte describes the run.
            let control = source[offset + B - 1]
            let count   = cast(u64, control & 0x7F)
            offset += B
            if not count
            {
                if written != size
                {
                    fail InvalidFormatError{"SGI image run does not fill the scanline"}
                }

                return
            }

            let bytesToWrite = count * B
            let literal      = (control & 0x80) != 0
            let bytesToRead  = literal ? bytesToWrite : B
            if bytesToWrite > size - written or bytesToRead > length - offset
            {
                fail InvalidFormatError{"SGI image run exceeds its scanline range"}
            }

            let target = destination[written until written + bytesToWrite]
            if literal
            {
                copySgiLiteral(target, source[offset until offset + bytesToWrite], bytesToWrite)
            }
            else
            {
                #static if B == 1
                {
                    storeSgiRepeat(target, source[offset], count)
                }
                else
                {
                    let sample = Slice.loadAt!{u16}(source, offset)
                    if count >= 8
                    {
                        let block = Simd.splat(sample)
                        var cursor: u64
                        while cursor < count - 8
                        {
                            Slice.storeAt(target, cursor * 2, block)
                            cursor += 8
                        }

                        Slice.storeAt(target, (count - 8) * 2, block)
                    }
                    else
                    {
                        for i in count
                        {
                            Slice.storeAt(target, i * 2, sample)
                        }
                    }
                }
            }

            written += bytesToWrite
            offset  += bytesToRead
        }

        // FFmpeg ends a complete row at its indexed length without a zero packet.
        if offset != length or written != size
        {
            fail InvalidFormatError{"SGI image scanline ends inside its indexed row"}
        }
    }

    mtd const writeImage!{CHANNELS: u64, B: u64}(image: *Image) fail
    {
        let width       = cast(u64, .width)
        let height      = cast(u64, .height)
        let sourceBytes = width * B
        let planeStride = .compressed ? sourceBytes : sourceBytes * height
        let resultBytes = cast(u64, image.rowStride)
        #static if CHANNELS == 1 and B == 1
        {
            if .compressed
            {
                for y in height
                {
                    try .expandRow!{B}(y, image.pixels[y * resultBytes until (y + 1) * resultBytes], width)
                }

                return
            }
        }

        var scratch: Array!{u8}
        if .compressed
        {
            scratch.resizeUninitialized(sourceBytes * CHANNELS)
        }

        // SGI and Pixel both store their first row at the bottom of the image.
        for y in height
        {
            let target = image.pixels[y * resultBytes until (y + 1) * resultBytes]
            if .compressed
            {
                let planes = scratch.toSlice()
                for channel in CHANNELS
                {
                    try .expandRow!{B}(channel * height + y, planes[channel * sourceBytes until (channel + 1) * sourceBytes], width)
                }

                packRow!{CHANNELS, B}(target, planes, width, planeStride)
            }
            else
            {
                packRow!{CHANNELS, B}(target, .bytes[HeaderSize + y * sourceBytes to], width, planeStride)
            }
        }
    }
}

#[Swag.Inline]
private func copySgiLiteral(target: [..] u8, source: [..] const u8, count: u64)
{
    // The first and last fixed-width blocks cover the packet without reading beyond it.
    if count > 32
    {
        Slice.copy(target, source)
    }
    else if count >= 16
    {
        Slice.storeAt(target, 0, Slice.loadAt!{Simd.U8x16}(source, 0))
        Slice.storeAt(target, count - 16, Slice.loadAt!{Simd.U8x16}(source, count - 16))
    }
    else if count >= 8
    {
        Slice.storeAt(target, 0, Slice.loadAt!{u64}(source, 0))
        Slice.storeAt(target, count - 8, Slice.loadAt!{u64}(source, count - 8))
    }
    else if count >= 4
    {
        Slice.storeAt(target, 0, Slice.loadAt!{u32}(source, 0))
        Slice.storeAt(target, count - 4, Slice.loadAt!{u32}(source, count - 4))
    }
    else if count >= 2
    {
        Slice.storeAt(target, 0, Slice.loadAt!{u16}(source, 0))
        Slice.storeAt(target, count - 2, Slice.loadAt!{u16}(source, count - 2))
    }
    else
    {
        target[0] = source[0]
    }
}

#[Swag.Inline]
private func storeSgiRepeat(target: [..] u8, sample: u8, count: u64)
{
    if count <= 4
    {
        target[0]         = sample
        target[count - 1] = sample
        if count >= 3
        {
            Slice.storeAt(target, 1, cast(u16, sample) * 0x0101_u16)
        }
    }
    else if count < 8
    {
        let word = cast(u32, sample) * 0x0101_0101_u32
        Slice.storeAt(target, 0, word)
        Slice.storeAt(target, count - 4, word)
    }
    else if count < 16
    {
        let word = cast(u64, sample) * 0x0101_0101_0101_0101_u64
        Slice.storeAt(target, 0, word)
        Slice.storeAt(target, count - 8, word)
    }
    else
    {
        let block = Simd.splat(sample)
        var cursor: u64
        while cursor < count - 16
        {
            Slice.storeAt(target, cursor, block)
            cursor += 16
        }

        Slice.storeAt(target, count - 16, block)
    }
}

#[Swag.Inline]
private func loadBlock!{B: u64}(source: [..] const u8, offset: u64)->Simd.U8x16
{
    #static if B == 1
    {
        return Slice.loadAt!{Simd.U8x16}(source, offset)
    }
    else
    {
        return cast #bit(Simd.U8x16, Math.bigEndianToNative(Slice.loadAt!{Simd.U16x8}(source, offset)))
    }
}

private func packRow!{CHANNELS: u64, B: u64}(target: [..] u8, source: [..] const u8, width, planeStride: u64)
{
    #static if CHANNELS == 1 and B == 1
    {
        Slice.copy(target[0 until width], source[0 until width])
    }
    else
    {
        const Samples = 16 / B
        var x: u64
        while width - x >= Samples
        {
            let src = x * B
            let dst = target[x * CHANNELS * B until (x + Samples) * CHANNELS * B]
            let red = loadBlock!{B}(source, src)
            #static if CHANNELS == 1
            {
                Slice.storeAt(dst, 0, red)
            }
            else
            {
                let green = loadBlock!{B}(source, src + planeStride)
                let blue  = loadBlock!{B}(source, src + 2 * planeStride)
                #static if CHANNELS == 3
                {
                    PackedPixel.storeTriplets!{B}(dst, red, green, blue)
                }
                else
                {
                    let alpha = loadBlock!{B}(source, src + 3 * planeStride)
                    #static if B == 1
                    {
                        PackedPixel.storeQuads16(dst, red, green, blue, alpha)
                    }
                    else
                    {
                        PackedPixel.storeQuads!{Simd.U16x8, Simd.U32x4}(dst, red, green, blue, alpha)
                    }
                }
            }

            x += Samples
        }

        for pixel in x until width
        {
            let src = pixel * B
            let dst = pixel * CHANNELS * B
            for channel in CHANNELS
            {
                #static if B == 1
                {
                    target[dst + channel] = source[src + channel * planeStride]
                }
                else
                {
                    let sample = Math.readBigEndian!{u16}(source, src + channel * planeStride)
                    Slice.storeAt(target, dst + channel * 2, sample)
                }
            }
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"SGI - Silicon Graphics RGB", ".sgi;.rgb;.rgba;.bw"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let layout = try Layout.parse(buffer)
        try options.checkImage(layout.width, layout.height, layout.format)

        var image: Image
        image.init(layout.width, layout.height, layout.format)
        if not options.decodePixels
        {
            return #move image
        }

        image.allocPixels()
        switch layout.format
        {
        case .Gray8:  try layout.writeImage!{1, 1}(ref image)
        case .Gray16: try layout.writeImage!{1, 2}(ref image)
        case .RGB8:   try layout.writeImage!{3, 1}(ref image)
        case .RGB16:  try layout.writeImage!{3, 2}(ref image)
        case .RGBA8:  try layout.writeImage!{4, 1}(ref image)
        case .RGBA16: try layout.writeImage!{4, 2}(ref image)
        default:      unreachable
        }

        return #move image
    }
}
