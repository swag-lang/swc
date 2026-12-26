//! Format: Portable Network Graphics (PNG) decoder component.
//! Supported: Standard grayscale, true-color, indexed, grayscale-alpha, and true-color-alpha images, including Adam7 and supported metadata.
//! Not supported: Unknown critical chunks and images requiring more than 2 GiB of decoded storage.
//! Role: This file owns decoded sample expansion and pixel-format conversion.
//
// @LICENCE: BSD-2-Clause
// @ORIGIN: libspng, https://github.com/randy408/libspng
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#libspng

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
func hasInvalidPaletteIndex(indices: [*] const u8, count: u64, paletteCount: u8)->bool
{
    using Math.Simd

    var offset   = 0_u64
    var maxIndex = splat(0_u8)
    while count - offset >= 16
    {
        maxIndex = Math.max(maxIndex, load(indices + offset))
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
func convert16Samples(source: [*] const u8, destination: [*] u8, sampleCount: u64)
{
    var src       = source
    var dst       = destination
    var remaining = sampleCount
    while remaining >= 8
    {
        Math.Simd.store(dst, Math.Simd.shuffle(Math.Simd.load(src), Swap16Bytes))
        src       += 16
        dst       += 16
        remaining -= 8
    }

    while remaining
    {
        let high = src[0]
        dst[0]    = src[1]
        dst[1]    = high
        src       += 2
        dst       += 2
        remaining -= 1
    }
}

// Expand each gray sample with an alpha derived from its full 16-bit key.
// The source may occupy the upper half of the destination. Each step loads
// its gray samples before writing their expanded output.
func convertGray16Transparency(source: [*] const u8, destination: [*] u8, sampleCount: u64, key: u16)
{
    var src       = source
    var dst       = destination
    var remaining = sampleCount
    let keys      = Math.Simd.splat(key)
    while remaining >= 8
    {
        let gray  = cast #bit(Math.Simd.U16x8, Math.Simd.shuffle(Math.Simd.load(src), Swap16Bytes))
        let alpha = ~(gray == keys)
        Math.Simd.store(cast([*] u16, dst), Math.Simd.interleaveLow(gray, alpha))
        Math.Simd.store(cast([*] u16, (dst + 16)), Math.Simd.interleaveHigh(gray, alpha))
        src       += 16
        dst       += 32
        remaining -= 8
    }

    while remaining
    {
        let gray = (cast(u16, src[0]) << 8) | src[1]
        cast([*] u16, dst)[0] = gray
        cast([*] u16, dst)[1] = gray == key ? 0_u16 : 65535_u16
        src                   += 2
        dst                   += 4
        remaining             -= 1
    }
}

// Expand two RGB16 pixels and compare each complete 48-bit color to the key.
// A source at the end of the destination is safe because each step reads the
// complete input colors before it stores their expanded values.
func convertRgb16Transparency(source: [*] const u8, destination: [*] u8, pixelCount: u64, red, green, blue: u16)
{
    var src       = source
    var dst       = destination
    var remaining = pixelCount
    let key       = cast(u64, red) | (cast(u64, green) << 16) | (cast(u64, blue) << 32)
    let keys      = Math.Simd.splat(key)
    let alphaMask = Math.Simd.splat(0xFFFF_0000_0000_0000_u64)

    // The sixteen-byte load spans two pixels and four bytes of the next one.
    while remaining >= 3
    {
        let pixels = cast #bit(Math.Simd.U64x2, Math.Simd.shuffle(Math.Simd.load(src), ExpandRgb16Transparency))
        let alpha  = ~(pixels == keys) & alphaMask
        Math.Simd.store(cast([*] u64, dst), pixels | alpha)
        src       += 12
        dst       += 16
        remaining -= 2
    }

    while remaining
    {
        let r = (cast(u16, src[0]) << 8) | src[1]
        let g = (cast(u16, src[2]) << 8) | src[3]
        let b = (cast(u16, src[4]) << 8) | src[5]
        cast([*] u16, dst)[0] = r
        cast([*] u16, dst)[1] = g
        cast([*] u16, dst)[2] = b
        cast([*] u16, dst)[3] = r == red and g == green and b == blue ? 0_u16 : 65535_u16
        src                   += 6
        dst                   += 8
        remaining             -= 1
    }
}

func reduce16Samples(source: [*] const u8, destination: [*] u8, sampleCount: u64)
{
    var src   = source
    var dst   = destination
    var count = sampleCount
    while count >= 8
    {
        let words    = cast #bit(Math.Simd.U16x8, Math.Simd.shuffle(Math.Simd.load(src), Swap16Bytes))
        let low      = ((Math.Simd.widenLow(words) + 129_u32) * 255_u32) >> 16
        let high     = ((Math.Simd.widenHigh(words) + 129_u32) * 255_u32) >> 16
        let packed16 = Math.Simd.packUnsigned(cast #bit(Math.Simd.S32x4, low), cast #bit(Math.Simd.S32x4, high))
        let packed8  = Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x8, packed16), cast #bit(Math.Simd.S16x8, packed16))
        Math.Simd.storeLow8(dst, packed8)
        src   += 16
        dst   += 8
        count -= 8
    }

    while count
    {
        let value = (cast(u16, src[0]) << 8) | src[1]
        dst[0] = cast(u8, ((cast(u32, value) + 128) / 257))
        src    += 2
        dst    += 1
        count  -= 1
    }
}

#[Swag.NoInline]
private func convertSmallPalette!{HAS_ALPHA: bool}(source: [*] const u8, destination: [*] u8, count: u64, palette: [*] const u32, paletteSize: s32)->u64
{
    var tables   = PackedPixel.smallPaletteTables(Swag.makeSlice(palette, cast(u64, paletteSize)))
    var combined = Math.Simd.splat(0_u8)

    // The 2 GiB output limit keeps the signed pixel and byte offsets in range.
    return cast(u64, PackedPixel.writeSmallPaletteRow!{HAS_ALPHA}(Swag.makeSlice(source, count), Swag.makeSlice(destination, count * (HAS_ALPHA ? 4 : 3)), cast(s32, count), tables, ref combined))
}

impl Decoder
{
    func reduce16(value: u16)->u8 => cast(u8, ((cast(u32, value) + 128) / 257))

    // For a complete one-bit palette, map packed samples directly to output.
    // Each table entry holds a group of packed RGB or RGBA pixels.
    mtd writeOneBitPalette!{CHANNELS: u32}(result: *Image, packed: [*] const u8, rowBytes: u64)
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

        var groups: [1 << GroupPixels, GroupBytes] u8
        for entry in 1 << GroupPixels
        {
            for sample in GroupPixels
            {
                let index = (entry >> (GroupPixels - sample - 1)) & 1
                Memory.copy(ref groups[entry, sample * CHANNELS], ref colors[index, 0], CHANNELS)
            }
        }

        let width  = cast(u64, .header.width)
        let whole  = width / 8
        let tail   = width % 8
        let stride = width * CHANNELS
        let image  = result.pixels.storage()
        for row in .header.height
        {
            let source = packed + row * rowBytes
            var dest   = image + (.header.height - row - 1) * stride
            for index in whole
            {
                Memory.copy(dest, ref groups[source[index], 0], GroupBytes)
                dest += GroupBytes
            }

            if tail
            {
                Memory.copy(dest, ref groups[source[whole], 0], tail * CHANNELS)
            }
        }
    }

    mtd convertOneBitPalette(result: *Image)->bool
    {
        let rowBytes = .getStrideIn(.header.width)
        var packed: Array!{u8}
        packed.reserve(rowBytes * .header.height)
        if not .defilterRows(.header.height, .dcmpBuf.storage(), packed.storage(), rowBytes, cast(s64, rowBytes))
        {
            return false
        }

        if .seenTRSN
        {
            .writeOneBitPalette!{4}(result, packed.storage(), rowBytes)
        }
        else
        {
            .writeOneBitPalette!{3}(result, packed.storage(), rowBytes)
        }

        return true
    }

    mtd convertPaletteRgb(result: *Image)
    {
        let pixelCount = cast(u64, result.width) * cast(u64, result.height)
        if pixelCount < PackedPaletteThreshold
        {
            var src = .safeDstPixels()
            var dst = cast([*] u8, result.pixels.storage())
            for pixelCount
            {
                let color = .palette[src[0]]
                dst[0] = cast(u8, ((color >> 16) & 0xFF))
                dst[1] = cast(u8, ((color >> 8) & 0xFF))
                dst[2] = cast(u8, (color & 0xFF))
                src    += 1
                dst    += 3
            }

            return
        }

        var packedPalette: [256] u32
        for i in 256
        {
            let color = .palette[i]
            packedPalette[i] = ((color >> 16) & 0xFF) | (color & 0xFF00) | ((color & 0xFF) << 16)
        }

        var src       = .safeDstPixels()
        var dst       = cast([*] u8, result.pixels.storage())
        var remaining = pixelCount

        if .paletteCount <= 16
        {
            let written = convertSmallPalette!{false}(src, dst, remaining, ref packedPalette[0], .paletteCount)
            src       += written
            dst       += written * 3
            remaining -= written
            if not remaining
            {
                return
            }
        }

        // The fourth byte lands on the next pixel and is overwritten there; four
        // independent lookups per step keep the table loads in flight together. Stop
        // before the final pixel so every wide store remains inside the image buffer.
        while remaining > 4
        {
            cast([*] u32, dst)[0]       = packedPalette[src[0]]
            cast([*] u32, (dst + 3))[0] = packedPalette[src[1]]
            cast([*] u32, (dst + 6))[0] = packedPalette[src[2]]
            cast([*] u32, (dst + 9))[0] = packedPalette[src[3]]
            src                         += 4
            dst                         += 12
            remaining                   -= 4
        }

        while remaining > 1
        {
            cast([*] u32, dst)[0] = packedPalette[src[0]]
            src       += 1
            dst       += 3
            remaining -= 1
        }

        let color = packedPalette[src[0]]
        dst[0] = cast(u8, (color & 0xFF))
        dst[1] = cast(u8, ((color >> 8) & 0xFF))
        dst[2] = cast(u8, ((color >> 16) & 0xFF))
    }

    mtd convertPaletteRgba(result: *Image)
    {
        let pixelCount = cast(u64, result.width) * cast(u64, result.height)
        if pixelCount < PackedPaletteThreshold
        {
            var src = .safeDstPixels()
            var dst = cast([*] u8, result.pixels.storage())
            for pixelCount
            {
                let index = src[0]
                let color = .palette[index]
                dst[0] = cast(u8, ((color >> 16) & 0xFF))
                dst[1] = cast(u8, ((color >> 8) & 0xFF))
                dst[2] = cast(u8, (color & 0xFF))
                dst[3] = index < (.safeTRNSData()).count ? .safeTRNSData()[index] : 255
                src    += 1
                dst    += 4
            }

            return
        }

        let alpha = .safeTRNSData()
        var packedPalette: [256] u32
        for i in 256
        {
            let color      = .palette[i]
            let alphaValue = i < alpha.count ? cast(u32, alpha[i]) : 255_u32
            packedPalette[i] = ((color >> 16) & 0xFF) | (color & 0xFF00) | ((color & 0xFF) << 16) | (alphaValue << 24)
        }

        var src       = .safeDstPixels()
        var dst       = cast([*] u32, result.pixels.storage())
        var remaining = pixelCount
        if .paletteCount <= 16
        {
            let written = convertSmallPalette!{true}(src, cast([*] u8, dst), remaining, ref packedPalette[0], .paletteCount)
            src       += written
            dst       += written
            remaining -= written
        }

        while remaining >= 4
        {
            dst[0]    = packedPalette[src[0]]
            dst[1]    = packedPalette[src[1]]
            dst[2]    = packedPalette[src[2]]
            dst[3]    = packedPalette[src[3]]
            src       += 4
            dst       += 4
            remaining -= 4
        }

        for remaining
        {
            dst[0] = packedPalette[src[0]]
            src    += 1
            dst    += 1
        }
    }

    mtd convertGrayscaleRgb(result: *Image)
    {
        let pixelCount = cast(u64, result.width) * cast(u64, result.height)
        let src        = .safeDstPixels()
        Memory.copy(result.pixels.storage(), src, pixelCount)
    }

    func convertGrayscaleTransparencyRgba(result: *Image, pixels: [*] const u8, key: u8)
    {
        using Math.Simd

        var source    = pixels
        var target    = result.pixels.storage()
        var remaining = cast(u64, result.width) * cast(u64, result.height)
        let keys      = splat(key)
        while remaining >= 16
        {
            let gray  = load(source)
            let alpha = ~(gray == keys)
            store(target, interleaveLow(gray, alpha))
            store(target + 16, interleaveHigh(gray, alpha))
            source    += 16
            target    += 32
            remaining -= 16
        }

        while remaining
        {
            let gray = source[0]
            target[0] = gray
            target[1] = gray == key ? 0 : 255
            source    += 1
            target    += 2
            remaining -= 1
        }
    }

    mtd convertGrayscaleAlphaRgba(result: *Image)
    {
        let pixelCount = cast(u64, result.width) * cast(u64, result.height)
        if pixelCount < PackedGrayscaleAlphaThreshold
        {
            var src = .safeDstPixels()
            var dst = cast([*] u8, result.pixels.storage())
            for pixelCount
            {
                dst[0] = src[0]
                dst[1] = src[1]
                src    += 2
                dst    += 2
            }

            return
        }

        var src = .safeDstPixels()
        Memory.copy(result.pixels.storage(), src, pixelCount * 2)
    }

    func convertRgbTransparencyRgba(result: *Image, source: [*] const u8, key0, key1, key2: u8)
    {
        let key       = Math.Simd.splat(cast(u32, key0) | (cast(u32, key1) << 8) | (cast(u32, key2) << 16))
        let colorMask = Math.Simd.splat(0x00FFFFFF_u32)
        let alphaMask = Math.Simd.splat(0xFF000000_u32)
        var src       = source
        var dst       = cast([*] u8, result.pixels.storage())
        var remaining = cast(u64, result.width) * cast(u64, result.height)
        if remaining >= SimdRgbTransparencyThreshold
        {
            while remaining >= 8
            {
                let pixels  = cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(Math.Simd.load(src), ExpandRgbTransparency))
                let matches = (pixels & colorMask) == key
                Math.Simd.store(cast([*] u32, dst), pixels | (~matches & alphaMask))
                src       += 12
                dst       += 16
                remaining -= 4
            }
        }

        while remaining
        {
            // Read the complete color before writing to a possibly overlapping buffer.
            let red   = src[0]
            let green = src[1]
            let blue  = src[2]
            dst[0]    = red
            dst[1]    = green
            dst[2]    = blue
            dst[3]    = red == key0 and green == key1 and blue == key2 ? 0 : 255
            src       += 3
            dst       += 4
            remaining -= 1
        }
    }

    mtd convert16(result: *Image, src: [*] const u8)
    {
        let dst = result.pixels.storage()

        switch cast(u8, .header.colorType)
        {
        case 0:
            let transparent = Math.readBigEndian!{u16}((.safeTRNSData()).buffer)
            convertGray16Transparency(src, dst, cast(u64, result.width) * cast(u64, result.height), transparent)

        case 2:
            let key = cast([*] const u8, (.safeTRNSData()).buffer)
            let transparentR = Math.readBigEndian!{u16}(key)
            let transparentG = Math.readBigEndian!{u16}(key + 2)
            let transparentB = Math.readBigEndian!{u16}(key + 4)

            convertRgb16Transparency(src, dst, cast(u64, result.width) * cast(u64, result.height), transparentR, transparentG, transparentB)
        }
    }

    mtd convert8(result: *Image, source: [*] const u8)
    {
        // Paletted, no transparency
        if .inChannels == 1 and .seenPLTE and not .seenTRSN
        {
            .convertPaletteRgb(result)
        }
        // Paletted, transparency
        else if .inChannels == 1 and .seenPLTE and .seenTRSN
        {
            .convertPaletteRgba(result)
        }
        // Grayscale without alpha channel, no transparency
        else if .inChannels == 1 and not .seenTRSN
        {
            .convertGrayscaleRgb(result)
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
        // Grayscale with alpha channel
        else if .inChannels == 2
        {
            .convertGrayscaleAlphaRgba(result)
        }
        // Color without alpha but transparency
        else if .inChannels == 3 and .seenTRSN
        {
            let key  = cast([*] const u8, (.safeTRNSData()).buffer)
            let key0 = key[1]
            let key1 = key[3]
            let key2 = key[5]
            convertRgbTransparencyRgba(result, source, key0, key1, key2)
        }
    }
}
