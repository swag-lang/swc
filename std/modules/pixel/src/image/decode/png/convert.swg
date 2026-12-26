//! Format: Portable Network Graphics (PNG) decoder component.
//! Supported: Standard grayscale, true-color, indexed, grayscale-alpha, and true-color-alpha images, including Adam7 and supported metadata.
//! Not supported: Unknown critical chunks and images requiring more than 2 GiB of decoded storage.
//! Role: This file owns decoded sample expansion and pixel-format conversion.
//
// @LICENCE: BSD-2-Clause
// @ORIGIN: libspng, https://github.com/randy408/libspng
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#libspng

#global #[Swag.StrictSafety]
#global namespace Png

using Core, Core.Errors

const Swap16Bytes     = cast(Math.Simd.U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
const Swap16BytesWide = cast(Math.Simd.U8x32, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14,
                                               1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
const ExpandRgb16Transparency = cast(Math.Simd.U8x16, [1_u8, 0, 3, 2, 5, 4, 0x80, 0x80, 7, 6, 9, 8, 11, 10, 0x80, 0x80])
const ExpandRgbTransparency   = cast(Math.Simd.U8x16, [0_u8, 1, 2, 0x80, 3, 4, 5, 0x80, 6, 7, 8, 0x80, 9, 10, 11, 0x80])

// Building the packed table breaks even at 512 pixels on the supported x64 baseline.
const PackedPaletteThreshold = 512_u64

// Direct grayscale-plus-alpha packing wins from 256 pixels.
const PackedGrayscaleAlphaThreshold = 256_u64

// RGB transparency expansion amortizes its shuffle and masks on image-sized inputs.
const SimdRgbTransparencyThreshold = 4096_u64

// Checks the expanded indices before the palette conversion looks them up.
func hasInvalidPaletteIndex(indices: [..] const u8, paletteCount: u8)->bool
{
    using Math.Simd
    let count = indices.count

    var offset   = 0_u64
    var maxIndex = splat(0_u8)
    while count - offset >= 16
    {
        maxIndex = Math.max(maxIndex, Slice.loadAt!{U8x16}(indices, offset))
        offset   += 16
    }

    if anyTrue(maxIndex >= splat(paletteCount))
    {
        return true
    }

    for index in offset until count where indices[index] >= paletteCount
    {
        return true
    }

    return false
}

// Converts big-endian PNG samples to native 16-bit words, including in-place conversion.
//
// `destination` can be `source`.
func convert16Samples(source: [..] const u8, destination: [..] u8)
{
    let count  = source.count & ~1_u64
    var offset = 0_u64
    while count - offset >= 16
    {
        Slice.storeAt(destination, offset, Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(source, offset), Swap16Bytes))
        offset += 16
    }

    while offset < count
    {
        let high = source[offset]
        destination[offset]     = source[offset + 1]
        destination[offset + 1] = high
        offset += 2
    }
}

// Expand each gray sample with an alpha derived from its full 16-bit key.
// The source may occupy the upper half of the destination. Each step loads
// its gray samples before writing their expanded output.
func convertGray16Transparency(source: [..] const u8, destination: [..] u8, key: u16)
{
    let count = source.count / 2
    let keys  = Math.Simd.splat(key)
    var i     = 0_u64
    while count - i >= 8
    {
        let gray   = cast #bit(Math.Simd.U16x8, Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(source, i * 2), Swap16Bytes))
        let alpha  = ~(gray == keys)
        let output = destination[i * 4 until i * 4 + 32]
        Slice.storeAt(output, 0, Math.Simd.interleaveLow(gray, alpha))
        Slice.storeAt(output, 16, Math.Simd.interleaveHigh(gray, alpha))
        i += 8
    }

    for tail in i until count
    {
        let gray   = Math.readBigEndian!{u16}(source, tail * 2)
        let output = destination[tail * 4 until tail * 4 + 4]
        Slice.storeAt(output, 0, gray)
        Slice.storeAt(output, 2, gray == key ? 0_u16 : 65535_u16)
    }
}

// Expand two RGB16 pixels and compare each complete 48-bit color to the key.
// A source at the end of the destination is safe because each step reads the
// complete input colors before it stores their expanded values.
func convertRgb16Transparency(source: [..] const u8, destination: [..] u8, red, green, blue: u16)
{
    let count     = source.count / 6
    let key       = cast(u64, red) | (cast(u64, green) << 16) | (cast(u64, blue) << 32)
    let keys      = Math.Simd.splat(key)
    let alphaMask = Math.Simd.splat(0xFFFF_0000_0000_0000_u64)
    var i         = 0_u64

    // The sixteen-byte load spans two pixels and four bytes of the next one.
    while count - i >= 3
    {
        let pixels = cast #bit(Math.Simd.U64x2, Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(source, i * 6), ExpandRgb16Transparency))
        let alpha  = ~(pixels == keys) & alphaMask
        Slice.storeAt(destination, i * 8, pixels | alpha)
        i += 2
    }

    for tail in i until count
    {
        let input  = source[tail * 6 until tail * 6 + 6]
        let output = destination[tail * 8 until tail * 8 + 8]
        let r      = Math.readBigEndian!{u16}(input, 0)
        let g      = Math.readBigEndian!{u16}(input, 2)
        let b      = Math.readBigEndian!{u16}(input, 4)
        Slice.storeAt(output, 0, r)
        Slice.storeAt(output, 2, g)
        Slice.storeAt(output, 4, b)
        Slice.storeAt(output, 6, r == red and g == green and b == blue ? 0_u16 : 65535_u16)
    }
}

func reduce16Samples(source: [..] const u8, destination: [..] u8)
{
    let count = source.count / 2
    var i     = 0_u64
    while count - i >= 8
    {
        let words    = cast #bit(Math.Simd.U16x8, Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(source, i * 2), Swap16Bytes))
        let low      = ((Math.Simd.widenLow(words) + 129_u32) * 255_u32) >> 16
        let high     = ((Math.Simd.widenHigh(words) + 129_u32) * 255_u32) >> 16
        let packed16 = Math.Simd.packUnsigned(cast #bit(Math.Simd.S32x4, low), cast #bit(Math.Simd.S32x4, high))
        let packed8  = Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x8, packed16), cast #bit(Math.Simd.S16x8, packed16))
        Slice.storeAt(destination, i, cast #bit(Math.Simd.U64x2, packed8)[0])
        i += 8
    }

    for tail in i until count
    {
        destination[tail] = cast(u8, ((cast(u32, Math.readBigEndian!{u16}(source, tail * 2)) + 128) / 257))
    }
}

#[Swag.NoInline]
private func convertSmallPalette!{HAS_ALPHA: bool}(source: [..] const u8, destination: [..] u8, palette: [..] const u32)->u64
{
    var tables   = PackedPixel.smallPaletteTables(palette)
    var combined = Math.Simd.splat(0_u8)

    // The 2 GiB output limit keeps the signed pixel and byte offsets in range.
    return cast(u64, PackedPixel.writeSmallPaletteRow!{HAS_ALPHA}(source, destination, cast(s32, source.count), tables, ref combined))
}

impl Decoder
{
    func reduce16(value: u16)->u8 => cast(u8, ((cast(u32, value) + 128) / 257))

    // For a complete one-bit palette, map packed samples directly to output.
    // Each table entry holds a group of packed RGB or RGBA pixels.
    mtd writeOneBitPalette!{CHANNELS: u32}(result: *Image, packed: [..] const u8, rowBytes: u64)
    {
        const GroupPixels = 8
        const GroupBytes  = GroupPixels * CHANNELS
        var colors: [2, CHANNELS] u8
        for index in 2
        {
            let color = .palette[index]
            colors[index, 0] = cast(u8, (color >> 16) & 255)
            colors[index, 1] = cast(u8, (color >> 8) & 255)
            colors[index, 2] = cast(u8, color & 255)
            #static if CHANNELS == 4
            {
                let alpha = .safeTRNSData()
                colors[index, 3] = index < alpha.count ? alpha[index] : 255
            }
        }

        var groups: [1 << GroupPixels] [GroupBytes] u8
        for entry in 1 << GroupPixels
        {
            for sample in GroupPixels
            {
                let index = (entry >> (GroupPixels - sample - 1)) & 1
                for channel in CHANNELS
                {
                    groups[entry][sample * CHANNELS + channel] = colors[index, channel]
                }
            }
        }

        let width  = cast(u64, .header.width)
        let whole  = width / 8
        let tail   = width % 8
        let stride = width * CHANNELS
        let pixels = result.pixels.toSlice()
        for row in cast(u64, .header.height)
        {
            let source = packed[row * rowBytes until (row + 1) * rowBytes]
            let start  = (.header.height - row - 1) * stride
            let target = pixels[start until start + stride]
            for index in whole
            {
                Slice.copy(target[index * GroupBytes until index * GroupBytes + GroupBytes], groups[source[index]][0 to])
            }

            if tail
            {
                Slice.copy(target[whole * GroupBytes to], groups[source[whole]][until tail * CHANNELS])
            }
        }
    }

    mtd convertOneBitPalette(result: *Image)->bool
    {
        let rowBytes = .getStrideIn(.header.width)
        var packed: Array!{u8}
        packed.resizeUninitialized(rowBytes * .header.height)
        if not .defilterRows(.dcmpBuf.toSlice(), packed.toSlice(), {0, cast(s64, rowBytes)}, .header.height, rowBytes)
        {
            return false
        }

        if .seenTRSN
        {
            .writeOneBitPalette!{4}(result, packed.toSlice(), rowBytes)
        }
        else
        {
            .writeOneBitPalette!{3}(result, packed.toSlice(), rowBytes)
        }

        return true
    }

    // Writes the colors of the palette for the samples of `source`.
    mtd convertPaletteRgb(result: *Image, source: [..] const u8)
    {
        let count = source.count
        let dst   = result.pixels.toSlice()[until count * 3]
        if count < PackedPaletteThreshold
        {
            for i in count
            {
                let color  = .palette[source[i]]
                let output = dst[i * 3 until i * 3 + 3]
                output[0] = cast(u8, ((color >> 16) & 0xFF))
                output[1] = cast(u8, ((color >> 8) & 0xFF))
                output[2] = cast(u8, (color & 0xFF))
            }

            return
        }

        var packedPalette: [256] u32
        for i in 256
        {
            let color = .palette[i]
            packedPalette[i] = ((color >> 16) & 0xFF) | (color & 0xFF00) | ((color & 0xFF) << 16)
        }

        var i = 0_u64
        if .paletteCount <= 16
        {
            i = convertSmallPalette!{false}(source, dst, packedPalette[until cast(u64, .paletteCount)])
            if i == count
            {
                return
            }
        }

        // The fourth byte lands on the next pixel and is overwritten there; four
        // independent lookups per step keep the table loads in flight together. Stop
        // before the final pixel so every wide store remains inside the image buffer.
        while count - i > 4
        {
            let input  = source[i until i + 4]
            let output = dst[i * 3 until i * 3 + 13]
            Slice.storeAt(output, 0, packedPalette[input[0]])
            Slice.storeAt(output, 3, packedPalette[input[1]])
            Slice.storeAt(output, 6, packedPalette[input[2]])
            Slice.storeAt(output, 9, packedPalette[input[3]])
            i += 4
        }

        while count - i > 1
        {
            Slice.storeAt(dst, i * 3, packedPalette[source[i]])
            i += 1
        }

        let color  = packedPalette[source[i]]
        let output = dst[i * 3 until i * 3 + 3]
        output[0] = cast(u8, (color & 0xFF))
        output[1] = cast(u8, ((color >> 8) & 0xFF))
        output[2] = cast(u8, ((color >> 16) & 0xFF))
    }

    // Writes the colors of the palette for the samples of `source`, with the alphas of the transparency chunk.
    mtd convertPaletteRgba(result: *Image, source: [..] const u8)
    {
        let count = source.count
        let dst   = result.pixels.toSlice()[until count * 4]
        let alpha = .safeTRNSData()
        if count < PackedPaletteThreshold
        {
            for i in count
            {
                let index  = source[i]
                let color  = .palette[index]
                let output = dst[i * 4 until i * 4 + 4]
                output[0] = cast(u8, ((color >> 16) & 0xFF))
                output[1] = cast(u8, ((color >> 8) & 0xFF))
                output[2] = cast(u8, (color & 0xFF))
                output[3] = index < alpha.count ? alpha[index] : 255
            }

            return
        }

        var packedPalette: [256] u32
        for i in 256
        {
            let color      = .palette[i]
            let alphaValue = i < alpha.count ? cast(u32, alpha[i]) : 255_u32
            packedPalette[i] = ((color >> 16) & 0xFF) | (color & 0xFF00) | ((color & 0xFF) << 16) | (alphaValue << 24)
        }

        var i = 0_u64
        if .paletteCount <= 16
        {
            i = convertSmallPalette!{true}(source, dst, packedPalette[until cast(u64, .paletteCount)])
        }

        while count - i >= 4
        {
            let input  = source[i until i + 4]
            let output = dst[i * 4 until i * 4 + 16]
            Slice.storeAt(output, 0, packedPalette[input[0]])
            Slice.storeAt(output, 4, packedPalette[input[1]])
            Slice.storeAt(output, 8, packedPalette[input[2]])
            Slice.storeAt(output, 12, packedPalette[input[3]])
            i += 4
        }

        while i < count
        {
            Slice.storeAt(dst, i * 4, packedPalette[source[i]])
            i += 1
        }
    }

    // Adds an alpha to each gray sample. The source can be the end of the pixels of the image.
    func convertGrayscaleTransparencyRgba(result: *Image, source: [..] const u8, key: u8)
    {
        using Math.Simd
        let count  = source.count
        let target = result.pixels.toSlice()[until count * 2]
        let keys   = splat(key)
        var i      = 0_u64
        while count - i >= 16
        {
            let gray   = Slice.loadAt!{U8x16}(source, i)
            let alpha  = ~(gray == keys)
            let output = target[i * 2 until i * 2 + 32]
            Slice.storeAt(output, 0, interleaveLow(gray, alpha))
            Slice.storeAt(output, 16, interleaveHigh(gray, alpha))
            i += 16
        }

        for tail in i until count
        {
            let gray = source[tail]
            target[tail * 2]     = gray
            target[tail * 2 + 1] = gray == key ? 0 : 255
        }
    }

    // Adds an alpha to each color. The source can be the end of the pixels of the image.
    func convertRgbTransparencyRgba(result: *Image, source: [..] const u8, key0, key1, key2: u8)
    {
        let count     = source.count / 3
        let dst       = result.pixels.toSlice()[until count * 4]
        let key       = Math.Simd.splat(cast(u32, key0) | (cast(u32, key1) << 8) | (cast(u32, key2) << 16))
        let colorMask = Math.Simd.splat(0x00FFFFFF_u32)
        let alphaMask = Math.Simd.splat(0xFF000000_u32)
        var i         = 0_u64
        if count >= SimdRgbTransparencyThreshold
        {
            while count - i >= 8
            {
                let pixels  = cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(source, i * 3), ExpandRgbTransparency))
                let matches = (pixels & colorMask) == key
                Slice.storeAt(dst, i * 4, pixels | (~matches & alphaMask))
                i += 4
            }
        }

        for tail in i until count
        {
            // Read the complete color before writing to a possibly overlapping buffer.
            let input  = source[tail * 3 until tail * 3 + 3]
            let output = dst[tail * 4 until tail * 4 + 4]
            let red    = input[0]
            let green  = input[1]
            let blue   = input[2]
            output[0] = red
            output[1] = green
            output[2] = blue
            output[3] = red == key0 and green == key1 and blue == key2 ? 0 : 255
        }
    }

    mtd convert16(result: *Image, source: [..] const u8)
    {
        let dst = result.pixels.toSlice()
        let key = .safeTRNSData()
        switch cast(u8, .header.colorType)
        {
        case 0: convertGray16Transparency(source, dst, Math.readBigEndian!{u16}(key, 0))
        case 2: convertRgb16Transparency(source, dst, Math.readBigEndian!{u16}(key, 0), Math.readBigEndian!{u16}(key, 2), Math.readBigEndian!{u16}(key, 4))
        }
    }

    // Converts the samples of `source`, which holds the ones of the whole picture.
    mtd convert8(result: *Image, source: [..] const u8)
    {
        // Paletted, no transparency
        if .inChannels == 1 and .seenPLTE and not .seenTRSN
        {
            .convertPaletteRgb(result, source)
        }
        // Paletted, transparency
        else if .inChannels == 1 and .seenPLTE and .seenTRSN
        {
            .convertPaletteRgba(result, source)
        }
        // Grayscale without alpha channel, no transparency, and grayscale with alpha channel
        else if .inChannels == 1 and not .seenTRSN or .inChannels == 2
        {
            Slice.copy(result.pixels.toSlice()[until source.count], source)
        }
        // Grayscale without alpha channel, but transparency
        else if .inChannels == 1 and .seenTRSN
        {
            // Only the bits of the sample depth count in a key.
            var key = .safeTRNSData()[1] & cast(u8, 0xFF_u32 >> (8 - .header.bitDepth))
            var scale: u8
            switch .header.bitDepth
            {
            case 1:  scale = 255
            case 2:  scale = 85
            case 4:  scale = 17
            default: scale = 1
            }

            key *= scale
            convertGrayscaleTransparencyRgba(result, source, key)
        }
        // Color without alpha but transparency
        else if .inChannels == 3 and .seenTRSN
        {
            let key = .safeTRNSData()
            convertRgbTransparencyRgba(result, source, key[1], key[3], key[5])
        }
    }
}
