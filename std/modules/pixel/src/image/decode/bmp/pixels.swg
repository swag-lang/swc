//! Format: Windows Bitmap (BMP/DIB) decoder component.
//! Supported: Windows and OS/2 headers; 1-, 4-, 8-, 16-, 24-, and 32-bit pixels; palettes, RGB, bitfields, RLE4, RLE8, and either row direction.
//! Not supported: JPEG/PNG-compressed BMP payloads and other compression modes.
//! Role: This file owns palette, packed-index, direct-color, and bitfield row expansion.
//
#global #[Swag.StrictSafety]
#global namespace Bmp

using Core, Core.Errors

func writePalettePixel(dst: [..] u8, palette: [..] const u8, paletteEntrySize, index: u32)
{
    let entry = palette[cast(u64, index) * paletteEntrySize to]
    PackedPixel.writeBgr(dst, entry[0], entry[1], entry[2])
}

func writeMaskedPixel(dst: [..] u8, pixel: u32, masks: Masks, hasAlpha: bool)
{
    let b = maskToByte(pixel, masks.b)
    let g = maskToByte(pixel, masks.g)
    let r = maskToByte(pixel, masks.r)
    if hasAlpha
    {
        PackedPixel.writeBgra(dst, b, g, r, masks.a.value ? maskToByte(pixel, masks.a) : 255)
    }
    else
    {
        PackedPixel.writeBgr(dst, b, g, r)
    }
}

func makePackedPalette(palette: [..] const u8, entrySize, count: u32)->[256] u32
{
    var colors: [256] u32
    for index in Math.min(count, 256_u32)
    {
        let entry = palette[cast(u64, index) * entrySize to]
        colors[index] = cast(u32, entry[0]) | (cast(u32, entry[1]) << 8) | (cast(u32, entry[2]) << 16)
    }

    return colors
}

#[Swag.Inline]
func writePackedBgr(destination: [..] u8, color: u32)
{
    Slice.storeAt(destination, 0, cast(u16, color & 0xFFFF))
    destination[2] = cast(u8, (color >> 16))
}

private func makeBinaryPatterns(colors: *const ([256] u32))->[16] Math.Simd.U8x16
{
    var result: #returntype
    for pattern in 16
    {
        var bytes: [16] u8
        for pixel in 4
        {
            writePackedBgr(bytes[pixel * 3 until pixel * 3 + 3], (deref colors)[(pattern >> (3 - pixel)) & 1])
        }

        result[pattern] = cast(Math.Simd.U8x16, bytes)
    }

    return result
}

func makePalettePairs(colors: *const ([256] u32))->[256] u64
{
    var pairs: #returntype
    for value in 256
    {
        pairs[value] = cast(u64, (deref colors)[value >> 4]) | (cast(u64, (deref colors)[value & 15]) << 24)
    }

    return pairs
}

private func decodePalette1Row(source: [..] const u8, destination: [..] u8, count: u64, colors: *const ([256] u32), patterns: *const ([16] Math.Simd.U8x16))
{
    var from = 0_u64
    var at   = 0_u64
    var left = count
    while left >= 8
    {
        let value = source[from]
        Image.storeLow12(destination[at until at + 12], (deref patterns)[value >> 4])
        Image.storeLow12(destination[at + 12 until at + 24], (deref patterns)[value & 15])
        from += 1
        at   += 24
        left -= 8
    }

    for pixel in left
    {
        writePackedBgr(destination[at + pixel * 3 to], (deref colors)[(source[from] >> (7 - pixel)) & 1])
    }
}

func decodePalette4Row(source: [..] const u8, destination: [..] u8, count: u64, colors: *const ([256] u32), pairs: *const ([256] u64))
{
    var from = 0_u64
    var at   = 0_u64
    var left = count
    while left >= 9
    {
        // Each following pair or tail pixel overwrites the extra two bytes.
        let input  = source[from until from + 4]
        let output = destination[at until at + 26]
        Slice.storeAt(output, 0, (deref pairs)[input[0]])
        Slice.storeAt(output, 6, (deref pairs)[input[1]])
        Slice.storeAt(output, 12, (deref pairs)[input[2]])
        Slice.storeAt(output, 18, (deref pairs)[input[3]])
        from += 4
        at   += 24
        left -= 8
    }

    while left >= 3
    {
        // The next pixel overwrites the two high bytes covered by this store.
        Slice.storeAt(destination, at, (deref pairs)[source[from]])
        from += 1
        at   += 6
        left -= 2
    }

    if left
    {
        let value = source[from]
        writePackedBgr(destination[at to], (deref colors)[value >> 4])
        if left == 2
        {
            writePackedBgr(destination[at + 3 to], (deref colors)[value & 15])
        }
    }
}

func decodePalette8Row(source: [..] const u8, destination: [..] u8, count: u64, colors: *const ([256] u32))
{
    var from = 0_u64
    var at   = 0_u64
    var left = count
    while left >= 5
    {
        let input  = source[from until from + 4]
        let output = destination[at until at + 14]
        let first  = cast(u64, (deref colors)[input[0]]) | (cast(u64, (deref colors)[input[1]]) << 24)
        let last   = cast(u64, (deref colors)[input[2]]) | (cast(u64, (deref colors)[input[3]]) << 24)

        // The next pixel overwrites the two bytes beyond this block.
        Slice.storeAt(output, 0, first)
        Slice.storeAt(output, 6, last)
        from += 4
        at   += 12
        left -= 4
    }

    for pixel in left - 1
    {
        Slice.storeAt(destination, at + pixel * 3, (deref colors)[source[from + pixel]])
    }

    writePackedBgr(destination[at + (left - 1) * 3 to], (deref colors)[source[from + left - 1]])
}

private func makePaletteChannels(colors: *const ([256] u32))->[3] Math.Simd.U8x16
{
    var bytes: [3][16] u8
    for index in 16
    {
        let pixel = (deref colors)[index]
        bytes[0][index] = cast #wrap(u8, pixel)
        bytes[1][index] = cast #wrap(u8, (pixel >> 8))
        bytes[2][index] = cast(u8, (pixel >> 16))
    }

    return [cast(Math.Simd.U8x16, bytes[0]), cast(Math.Simd.U8x16, bytes[1]), cast(Math.Simd.U8x16, bytes[2])]
}

private func decodePalette4Wide(source: [..] const u8, destination: [..] u8, width: u64, colors: *const ([256] u32), pairs: *const ([256] u64), channels: *const ([3] Math.Simd.U8x16))
{
    using Math.Simd
    var x: u64
    while width - x >= 16
    {
        let packed = Slice.loadAt!{u64}(source, x / 2)
        let bytes  = cast #bit(U8x16, splat(packed))
        let high   = cast #bit(U8x16, (cast #bit(U16x8, bytes) >> 4)) & 15_u8
        let low    = bytes & 15_u8
        let lookup = interleaveLow(high, low)
        PackedPixel.storeTriplets16(destination[x * 3 to],
                                    shuffle((deref channels)[0], lookup),
                                    shuffle((deref channels)[1], lookup),
                                    shuffle((deref channels)[2], lookup))
        x += 16
    }

    decodePalette4Row(source[x / 2 to], destination[x * 3 to], width - x, colors, pairs)
}

func palette4RowFits(source: [..] const u8, count: u64, paletteCount: u32)->bool
{
    let pairs = count / 2
    let limit = Math.Simd.splat(cast(u8, paletteCount))
    var i     = 0_u64
    while pairs - i >= 16
    {
        let values = Slice.loadAt!{Math.Simd.U8x16}(source, i)
        let high   = cast #bit(Math.Simd.U8x16, ((cast #bit(Math.Simd.U16x8, values) >> 4) & 0x0F0F_u16))
        if Math.Simd.anyTrue((high >= limit) | ((values & 15_u8) >= limit))
        {
            return false
        }

        i += 16
    }

    for index in i until pairs
    {
        let pair = source[index]
        if pair >> 4 >= paletteCount or (pair & 15) >= paletteCount
        {
            return false
        }
    }

    return not (count & 1) or source[pairs] >> 4 < paletteCount
}

func palette8RowFits(source: [..] const u8, count: u64, paletteCount: u32)->bool
{
    let limit = Math.Simd.splat(cast(u8, paletteCount))
    var i     = 0_u64
    while count - i >= 16
    {
        if Math.Simd.anyTrue(Slice.loadAt!{Math.Simd.U8x16}(source, i) >= limit)
        {
            return false
        }

        i += 16
    }

    for value in source[i until count] where value >= paletteCount
    {
        return false
    }

    return true
}

private func palette1RowFits(source: [..] const u8, count: u64)->bool
{
    let bytes = count / 8
    for value in source[until bytes] where value
    {
        return false
    }

    let remaining = count & 7
    return not remaining or source[bytes] >> (8 - remaining) == 0
}

func decodePackedPalette(result: *Image, source, palette: [..] const u8, paletteEntrySize, paletteCount: u32, bitCount: u16, topDown: bool) fail
{
    let stride = rowStride(result.width, bitCount)
    try checkBytes(source, packedBytes(result.width, bitCount, result.height))

    // A full palette covers every value representable by the packed pixel, so it
    // needs no validation pass. A shorter declared palette must contain every
    // referenced index before decoding starts.
    if paletteCount < (1_u32 << cast(u32, bitCount))
    {
        for y in result.height
        {
            let srcRow = source[stride * cast(u64, y) to]
            let width  = cast(u64, result.width)
            var valid: bool
            switch bitCount
            {
            case 1:  valid = palette1RowFits(srcRow, width)
            case 4:  valid = palette4RowFits(srcRow, width, paletteCount)
            default: valid = palette8RowFits(srcRow, width, paletteCount)
            }

            if not valid
            {
                fail InvalidFormatError{"BMP pixel index exceeds its palette"}
            }
        }
    }

    if cast(u64, result.width) * cast(u64, result.height) >= 512
    {
        let entries = makePackedPalette(palette, paletteEntrySize, paletteCount)
        var patterns: [16] Math.Simd.U8x16
        var pairs:    [256] u64
        var channels: [3] Math.Simd.U8x16
        if bitCount == 1
        {
            patterns = makeBinaryPatterns(ref entries)
        }
        else if bitCount == 4
        {
            pairs    = makePalettePairs(ref entries)
            channels = makePaletteChannels(ref entries)
        }

        for y in result.height
        {
            let dstY   = topDown ? result.height - y - 1 : y
            let srcRow = source[stride * cast(u64, y) to]
            let width  = cast(u64, result.width)
            let first  = cast(u64, dstY) * cast(u64, result.rowStride)
            let dst    = result.pixels.toSlice()[first until first + width * 3]
            switch bitCount
            {
            case 1:  decodePalette1Row(srcRow, dst, width, ref entries, ref patterns)
            case 4:  decodePalette4Wide(srcRow, dst, width, ref entries, ref pairs, ref channels)
            default: decodePalette8Row(srcRow, dst, width, ref entries)
            }
        }

        return
    }

    for y in result.height
    {
        let dstY   = topDown ? result.height - y - 1 : y
        let srcRow = source[stride * cast(u64, y) to]
        let first  = cast(u64, dstY) * cast(u64, result.rowStride)
        let dst    = result.pixels.toSlice()[first until first + cast(u64, result.width) * 3]
        for x in result.width
        {
            writePalettePixel(dst[cast(u64, x) * 3 to], palette, paletteEntrySize, PackedPixel.indexAt(srcRow, bitCount, x))
        }
    }
}

func decodeUncompressedDirect(result: *Image, source: [..] const u8, bitCount: u16, topDown: bool) fail
{
    let stride   = rowStride(result.width, bitCount)
    let rowBytes = cast(u64, result.width) * result.bytesPerPixel
    try checkBytes(source, packedBytes(result.width, bitCount, result.height))

    for y in result.height
    {
        let dstY = topDown ? result.height - y - 1 : y
        let from = stride * cast(u64, y)
        let at   = cast(u64, dstY) * rowBytes
        Slice.copy(result.pixels.toSlice()[at until at + rowBytes], source[from until from + rowBytes])
    }
}

func decodeRegionRow(layout: *const Layout, region: ImageRegion, source: [..] const u8, target: [..] u8, width: s32) fail
{
    let bits   = layout.header.biBitCount
    let direct = bits == 24 or (bits == 32 and layout.header.biCompression == BI_RGB and layout.masks.a.value != 0)
    let bytes  = layout.format.bitsPerPixel() / 8
    if direct and region.step == 1
    {
        let first = cast(u64, region.x) * bytes
        let count = cast(u64, width) * bytes
        Slice.copy(target[until count], source[first until first + count])
        return
    }

    for column in width
    {
        let x           = region.sampleX(column)
        let destination = target[cast(u64, column) * bytes until cast(u64, column + 1) * bytes]
        if direct
        {
            Slice.copy(destination, source[cast(u64, x) * bytes until cast(u64, x + 1) * bytes])
        }
        else if bits <= 8
        {
            let index = PackedPixel.indexAt(source, bits, x)
            if index >= layout.paletteCount
            {
                fail InvalidFormatError{"BMP pixel index exceeds its palette"}
            }

            writePalettePixel(destination, layout.palette, layout.paletteEntrySize, index)
        }
        else if bits == 16
        {
            let pixel = Slice.loadAt!{u16}(source, cast(u64, x) * 2)
            writeMaskedPixel(destination, pixel, layout.masks, hasAlpha: false)
        }
        else
        {
            let pixel = Slice.loadAt!{u32}(source, cast(u64, x) * 4)
            writeMaskedPixel(destination, pixel, layout.masks, hasAlpha: true)
        }
    }
}

enum RowFormat16
{
    Scalar
    Bgr555
    Bgr565
    Masked
}

struct RowDecoder16
{
    format: RowFormat16
    masks:  Masks
    blue:   FieldScale16
    green:  FieldScale16
    red:    FieldScale16
}

func prepareRowDecoder16(masks: Masks)->RowDecoder16
{
    if masks.g.value == 0x03E0 and
       masks.b.value == 0x001F and
       not masks.a.value and
       masks.r.value == 0x7C00
    {
        return {format: .Bgr555}
    }

    if masks.g.value == 0x07E0 and
       masks.b.value == 0x001F and
       not masks.a.value and
       masks.r.value == 0xF800
    {
        return {format: .Bgr565}
    }

    if validMask(masks.b, 16) and
       validMask(masks.g, 16) and
       validMask(masks.r, 16) and
       masks.b.bits < 16 and
       masks.g.bits < 16 and
       masks.r.bits < 16
    {
        return {format: .Masked, blue: prepareField16(masks.b), green: prepareField16(masks.g), red: prepareField16(masks.r)}
    }

    return {masks: masks}
}

func decode16Row(source: [..] const u8, destination: [..] u8, pixelCount: u64, decoder: *const RowDecoder16)
{
    switch decoder.format
    {
    case .Bgr555:
        PackedPixel.decodeBgr555Row(source, destination, pixelCount)

    case .Bgr565:
        PackedPixel.decodeBgr565Row(source, destination, pixelCount)

    case .Masked:
        var from  = 0_u64
        var at    = 0_u64
        var count = pixelCount
        let blue  = decoder.blue
        let green = decoder.green
        let red   = decoder.red
        while count >= 16
        {
            let first  = Slice.loadAt!{Math.Simd.U16x8}(source, from)
            let second = Slice.loadAt!{Math.Simd.U16x8}(source, from + 16)
            let b      = packField16(first, second, blue)
            let g      = packField16(first, second, green)
            let r      = packField16(first, second, red)
            PackedPixel.storeTriplets16(destination[at to], b, g, r)
            from  += 32
            at    += 48
            count -= 16
        }

        for _ in count
        {
            let pixel = Slice.loadAt!{u16}(source, from)
            PackedPixel.writeBgr(destination[at to], expandField16(pixel, blue), expandField16(pixel, green), expandField16(pixel, red))
            from += 2
            at   += 3
        }

    case .Scalar:
        for i in pixelCount
        {
            writeMaskedPixel(destination[i * 3 to], Slice.loadAt!{u16}(source, i * 2), decoder.masks, false)
        }
    }
}

func decode16(result: *Image, source: [..] const u8, masks: Masks, topDown: bool) fail
{
    let stride = rowStride(result.width, 16)
    try checkBytes(source, packedBytes(result.width, 16, result.height))

    let decoder = prepareRowDecoder16(masks)
    for y in result.height
    {
        let dstY   = topDown ? result.height - y - 1 : y
        let srcPix = source[stride * cast(u64, y) to]
        let dst    = result.pixels.toSlice()[cast(u64, dstY) * cast(u64, result.rowStride) to]
        decode16Row(srcPix, dst, result.width, ref decoder)
    }
}

private func fieldMultiplier(bits, fractionBits: u8)->u64
{
    let range = 1_u64 << bits
    let max   = range - 1
    return ((255_u64 << fractionBits) * range + max / 2) / max
}

private struct FieldScale32
{
    mask:        Math.Simd.U32x4
    scale:       Math.Simd.U32x4
    sourceShift: u8
}

private func prepareField32(mask: Mask)->FieldScale32
{
    if not mask.value
    {
        return {}
    }

    // Left alignment preserves 23 fractional bits in the high product.
    let scale = cast(u32, fieldMultiplier(mask.bits, 23))
    return {Math.Simd.splat(mask.value), Math.Simd.splat(scale), cast(u8, (32 - mask.bits - mask.shift))}
}

#[Swag.Inline]
private func expandField32(pixels: Math.Simd.U32x4, field: FieldScale32)->Math.Simd.U32x4
{
    let aligned = (pixels & field.mask) << field.sourceShift
    return (Math.Simd.mulHigh(aligned, field.scale) + (1_u32 << 22)) >> 23
}

struct FieldScale16
{
    mask:        Math.Simd.U16x8
    scale:       Math.Simd.U16x8
    sourceShift: u8
}

private func prepareField16(mask: Mask)->FieldScale16
{
    // Left-align the field so the high product keeps seven fractional bits.
    // The rounded multiplier preserves exact 8-bit normalization for fields up to 15 bits.
    let scale = cast(u16, fieldMultiplier(mask.bits, 7))
    return {Math.Simd.splat(cast(u16, mask.value)), Math.Simd.splat(scale), cast(u8, (16 - mask.bits - mask.shift))}
}

#[Swag.Inline]
private func expandField16(pixels: Math.Simd.U16x8, field: FieldScale16)->Math.Simd.U16x8
{
    let aligned = (pixels & field.mask) << field.sourceShift
    return (Math.Simd.mulHigh(aligned, field.scale) + 64_u16) >> 7
}

#[Swag.Inline]
private func expandField16(pixel: u16, field: FieldScale16)->u8
{
    let aligned = cast(u32, (pixel & field.mask[0])) << field.sourceShift
    return cast(u8, ((aligned * field.scale[0] + (1_u32 << 22)) >> 23))
}

#[Swag.Inline]
private func packField16(first, second: Math.Simd.U16x8, field: FieldScale16)->Math.Simd.U8x16
{
    return Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x8, expandField16(first, field)), cast #bit(Math.Simd.S16x8, expandField16(second, field)))
}

private func byteFieldOrder(masks: Masks)->Math.Simd.U8x16
{
    var order: [16] u8
    for lane in 4
    {
        let start = cast(u8, lane * 4)
        order[start]     = start + masks.b.shift / 8
        order[start + 1] = start + masks.g.shift / 8
        order[start + 2] = start + masks.r.shift / 8
        order[start + 3] = masks.a.value ? start + masks.a.shift / 8 : 0x80
    }

    return cast(Math.Simd.U8x16, order)
}

func decode32(result: *Image, source: [..] const u8, masks: Masks, topDown: bool) fail
{
    let stride = rowStride(result.width, 32)
    try checkBytes(source, packedBytes(result.width, 32, result.height))

    let aligned = masks.r.bits == 8 and
                  masks.g.bits == 8 and
                  masks.b.bits == 8 and
                  (not masks.a.value or masks.a.bits == 8) and
                  ((masks.r.shift | masks.g.shift | masks.b.shift | masks.a.shift) & 7) == 0
    let order  = aligned ? byteFieldOrder(masks) : Math.Simd.splat(0_u8)
    let opaque = Math.Simd.splat(masks.a.value ? 0_u32 : 0xFF00_0000_u32)
    let blue   = aligned ? FieldScale32{} : prepareField32(masks.b)
    let green  = aligned ? FieldScale32{} : prepareField32(masks.g)
    let red    = aligned ? FieldScale32{} : prepareField32(masks.r)
    let alpha  = aligned ? FieldScale32{} : prepareField32(masks.a)

    let rows        = topDown ? result.height : 1
    let pixelCount  = cast(u64, result.width) * (topDown ? 1 : cast(u64, result.height))
    let destination = result.pixels.toSlice()
    for y in rows
    {
        let dstY   = topDown ? result.height - y - 1 : y
        let srcPix = source[stride * cast(u64, y) until stride * cast(u64, y) + pixelCount * 4]
        let dst    = destination[cast(u64, dstY) * stride until cast(u64, dstY) * stride + pixelCount * 4]
        var at     = 0_u64
        var count  = pixelCount
        if aligned
        {
            while count >= 4
            {
                let rgba = Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(srcPix, at), order) | cast #bit(Math.Simd.U8x16, opaque)
                Slice.storeAt(dst, at, rgba)
                at    += 16
                count -= 4
            }
        }
        else
        {
            while count >= 4
            {
                let pixels = Slice.loadAt!{Math.Simd.U32x4}(srcPix, at)
                let b      = expandField32(pixels, blue)
                let g      = expandField32(pixels, green) << 8
                let r      = expandField32(pixels, red) << 16
                let a      = masks.a.value ? expandField32(pixels, alpha) << 24 : opaque
                Slice.storeAt(dst, at, b | g | r | a)
                at    += 16
                count -= 4
            }
        }

        for _ in count
        {
            writeMaskedPixel(dst[at to], Slice.loadAt!{u32}(srcPix, at), masks, true)
            at += 4
        }
    }
}
