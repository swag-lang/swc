//! Format: Silicon Graphics RGB image decoder.
//! Supported: 8- and 16-bit Gray, RGB, and RGBA channels, stored verbatim or in RLE rows.
//! Role: Validates SGI layout and packs its bottom-up channel planes into Pixel images.
//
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

        let words = cast([*] const u16, bytes.buffer)
        if Math.bigEndianToNative(words[0]) != Magic
        {
            fail InvalidFormatError{"SGI image signature is invalid"}
        }

        let storage     = bytes[2]
        let sampleBytes = bytes[3]
        let dimension   = Math.bigEndianToNative(words[2])
        let width       = Math.bigEndianToNative(words[3])
        let height      = Math.bigEndianToNative(words[4])
        let channels    = Math.bigEndianToNative(words[5])
        let mapKind     = Math.bigEndianToNative(cast([*] const u32, bytes.buffer + 104)[0])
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
            let startTable = cast([*] const u32, bytes.buffer + HeaderSize)
            let sizeTable  = cast([*] const u32, bytes.buffer + HeaderSize + tableBytes)
            let raster     = HeaderSize + tableBytes * 2

            // Each packet uses at least two words and holds at most 127 samples.
            let minRowBytes = ((cast(u64, width) + 126) / 127 * 2) * sampleBytes
            for row in rowCount
            {
                let start  = cast(u64, Math.bigEndianToNative(startTable[row]))
                let length = cast(u64, Math.bigEndianToNative(sizeTable[row]))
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

    mtd const expandRow!{B: u64}(rowIndex: u64, destination: [*] u8, width: u64) fail
    {
        let startTable = cast([*] const u32, .bytes.buffer + HeaderSize)
        let sizeTable  = cast([*] const u32, .bytes.buffer + HeaderSize + .tableBytes)
        let start      = cast(u64, Math.bigEndianToNative(startTable[rowIndex]))
        let length     = cast(u64, Math.bigEndianToNative(sizeTable[rowIndex]))
        let source     = .bytes.buffer + start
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

            let target = destination + written
            if literal
            {
                copySgiLiteral(target, source + offset, bytesToWrite)
            }
            else
            {
                #static if B == 1
                {
                    storeSgiRepeat(target, source[offset], count)
                }
                else
                {
                    let sample = cast([*] const u16, source + offset)[0]
                    let words  = cast([*] u16, target)
                    if count >= 8
                    {
                        let block = Simd.splat(sample)
                        var cursor: u64
                        while cursor < count - 8
                        {
                            Simd.store(words + cursor, block)
                            cursor += 8
                        }

                        Simd.store(words + count - 8, block)
                    }
                    else
                    {
                        for i in count
                        {
                            words[i] = sample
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
                    try .expandRow!{B}(y, image.pixels.storage() + y * resultBytes, width)
                }

                return
            }
        }

        var scratch: Array!{u8}
        if .compressed
        {
            scratch.grow(sourceBytes * CHANNELS)
            scratch.count = sourceBytes * CHANNELS
        }

        // SGI and Pixel both store their first row at the bottom of the image.
        for y in height
        {
            let target = image.pixels.storage() + y * resultBytes
            var source: [*] const u8
            if .compressed
            {
                let planes = scratch.storage()
                for channel in CHANNELS
                {
                    try .expandRow!{B}(channel * height + y, planes + channel * sourceBytes, width)
                }

                source = planes
            }
            else
            {
                source = .bytes.buffer + HeaderSize + y * sourceBytes
            }

            packRow!{CHANNELS, B}(target, source, width, planeStride)
        }
    }
}

#[Swag.Inline]
private func copySgiLiteral(target: [*] u8, source: [*] const u8, count: u64)
{
    // The first and last fixed-width blocks cover the packet without reading beyond it.
    if count > 32
    {
        Memory.copy(target, source, count)
    }
    else if count >= 16
    {
        Simd.store(target, Simd.load(source))
        Simd.store(target + count - 16, Simd.load(source + count - 16))
    }
    else if count >= 8
    {
        cast([*] u64, target)[0] = cast([*] const u64, source)[0]
        cast([*] u64, target + count - 8)[0] = cast([*] const u64, source + count - 8)[0]
    }
    else if count >= 4
    {
        cast([*] u32, target)[0] = cast([*] const u32, source)[0]
        cast([*] u32, target + count - 4)[0] = cast([*] const u32, source + count - 4)[0]
    }
    else if count >= 2
    {
        cast([*] u16, target)[0] = cast([*] const u16, source)[0]
        cast([*] u16, target + count - 2)[0] = cast([*] const u16, source + count - 2)[0]
    }
    else
    {
        target[0] = source[0]
    }
}

#[Swag.Inline]
private func storeSgiRepeat(target: [*] u8, sample: u8, count: u64)
{
    if count <= 4
    {
        target[0]         = sample
        target[count - 1] = sample
        if count >= 3
        {
            cast([*] u16, target + 1)[0] = cast(u16, sample) * 0x0101_u16
        }
    }
    else if count < 8
    {
        let word = cast(u32, sample) * 0x0101_0101_u32
        cast([*] u32, target)[0] = word
        cast([*] u32, target + count - 4)[0] = word
    }
    else if count < 16
    {
        let word = cast(u64, sample) * 0x0101_0101_0101_0101_u64
        cast([*] u64, target)[0] = word
        cast([*] u64, target + count - 8)[0] = word
    }
    else
    {
        let block = Simd.splat(sample)
        var cursor: u64
        while cursor < count - 16
        {
            Simd.store(target + cursor, block)
            cursor += 16
        }

        Simd.store(target + count - 16, block)
    }
}

#[Swag.Inline]
private func loadBlock!{B: u64}(source: [*] const u8)->Simd.U8x16
{
    #static if B == 1
    {
        return Simd.load(source)
    }
    else
    {
        return cast #bit(Simd.U8x16, Math.bigEndianToNative(Simd.load(cast([*] const u16, source))))
    }
}

private func packRow!{CHANNELS: u64, B: u64}(target: [*] u8, source: [*] const u8, width, planeStride: u64)
{
    #static if CHANNELS == 1 and B == 1
    {
        Memory.copy(target, source, width)
    }
    else
    {
        const Samples = 16 / B
        var x: u64
        while width - x >= Samples
        {
            let src = source + x * B
            let dst = target + x * CHANNELS * B
            let red = loadBlock!{B}(src)
            #static if CHANNELS == 1
            {
                Simd.store(dst, red)
            }
            else
            {
                let green = loadBlock!{B}(src + planeStride)
                let blue  = loadBlock!{B}(src + 2 * planeStride)
                #static if CHANNELS == 3
                {
                    PackedPixel.storeTriplets!{B}(Swag.makeSlice(dst, 48), red, green, blue)
                }
                else
                {
                    let alpha = loadBlock!{B}(src + 3 * planeStride)
                    #static if B == 1
                    {
                        PackedPixel.storeQuads16(Swag.makeSlice(dst, 64), red, green, blue, alpha)
                    }
                    else
                    {
                        PackedPixel.storeQuads!{Simd.U16x8, Simd.U32x4}(Swag.makeSlice(dst, 64), red, green, blue, alpha)
                    }
                }
            }

            x += Samples
        }

        for pixel in x until width
        {
            let src = source + pixel * B
            let dst = target + pixel * CHANNELS * B
            for channel in CHANNELS
            {
                #static if B == 1
                {
                    dst[channel] = src[channel * planeStride]
                }
                else
                {
                    let sample = cast([*] const u16, src + channel * planeStride)[0]
                    cast([*] u16, dst)[channel] = Math.bigEndianToNative(sample)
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
