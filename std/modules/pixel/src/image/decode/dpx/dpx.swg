//! Format: SMPTE Digital Picture Exchange (DPX).
//! Supported: Uncompressed unsigned grayscale, RGB, RGBA and ABGR at 8, 10, 12 and 16 bits, 1-bit masks, and IEEE float samples at 32 bits.
//! Role: Validates the image element and converts its sample packing, byte order and orientation.
//
#global #[Swag.StrictSafety]
#global namespace Dpx
#global private

using Swag, Core, Core.Errors

internal const ElementOffset = 780_u64
const ElementSize            = 72_u64
internal const Undefined     = 0xFFFF_FFFF_u32

private const TransferLinear = 2_u8

struct Layout
{
    columns, rows: u64
    width, height: s32
    format:        PixelFormat
    byteOffset:    u64
    pitch:         u64
    rowSamples:    u64
    channels:      u64
    depth:         u8
    packing:       u16
    orientation:   u16
    bigEndian:     bool
    abgr:          bool
    linear:        bool     // Whether float samples hold linear light.
}

internal struct Decoder {}

#[Swag.Inline]
internal func read16(source: [..] const u8, offset: u64, bigEndian: bool)->u16
{
    let value = Slice.loadAt!{u16}(source, offset)
    return bigEndian ? Math.bigEndianToNative(value) : Math.littleEndianToNative(value)
}

#[Swag.Inline]
internal func read32(source: [..] const u8, offset: u64, bigEndian: bool)->u32
{
    let value = Slice.loadAt!{u32}(source, offset)
    return bigEndian ? Math.bigEndianToNative(value) : Math.littleEndianToNative(value)
}

internal func outputFormat(channels: u64, depth: u8)->PixelFormat
{
    if depth == 1 or depth == 8
    {
        return channels == 1 ? .Gray8 : (channels == 3 ? .RGB8 : .RGBA8)
    }

    if depth == 32
    {
        return channels == 1 ? .GrayF32 : (channels == 3 ? .RGBF32 : .RGBAF32)
    }

    return channels == 1 ? .Gray16 : (channels == 3 ? .RGB16 : .RGBA16)
}

func readLayout(bytes: [..] const u8, options: DecodeOptions)->Layout fail
{
    if bytes.count < ElementOffset + ElementSize
    {
        fail InvalidFormatError{"DPX image header is truncated"}
    }

    let header    = bytes
    let magic     = read32(header, 0, true)
    let bigEndian = magic == 0x5344_5058
    if not bigEndian and magic != 0x5850_4453
    {
        fail InvalidFormatError{"DPX signature is invalid"}
    }

    let version = read32(header, 8, true)
    if version != 0x5631_2E30 and version != 0x5632_2E30
    {
        fail UnsupportedFormatError{"unsupported DPX version"}
    }

    let elements = read16(header, 770, bigEndian)
    if not elements or elements > 8
    {
        fail InvalidFormatError{"DPX element count is invalid"}
    }

    if elements != 1
    {
        fail UnsupportedFormatError{"multiple DPX image elements are unsupported"}
    }

    var orientation = read16(header, 768, bigEndian)
    if orientation == Swag.U16.Max
    {
        orientation = 0
    }

    if orientation > 7
    {
        fail InvalidFormatError{"DPX orientation is invalid"}
    }

    let columns = cast(u64, read32(header, 772, bigEndian))
    let rows    = cast(u64, read32(header, 776, bigEndian))
    if not columns or not rows or columns > Swag.S32.Max or rows > Swag.S32.Max
    {
        fail InvalidFormatError{"DPX image dimensions are invalid"}
    }

    let element  = header[ElementOffset to]
    let depth    = element[23]
    let packing  = read16(element, 24, bigEndian)
    let encoding = read16(element, 26, bigEndian)
    let sign     = read32(element, 0, bigEndian)
    if encoding or packing > 2 or (sign != 0 and sign != Undefined and depth != 32)
    {
        fail UnsupportedFormatError{"unsupported DPX encoding, packing or sample sign"}
    }

    let descriptor = element[20]
    var channels   = 1_u64
    switch descriptor
    {
    case 1, 2, 3, 4, 6, 8: break
    case 50:     channels = 3
    case 51, 52: channels = 4
    default:     fail UnsupportedFormatError{"unsupported DPX image element descriptor"}
    }

    if (depth == 1 and (channels != 1 or packing != 0)) or
       (depth != 1 and depth != 8 and depth != 10 and depth != 12 and depth != 16 and depth != 32)
    {
        fail UnsupportedFormatError{"unsupported DPX sample depth"}
    }

    let width  = cast(s32, orientation & 4 ? rows : columns)
    let height = cast(s32, orientation & 4 ? columns : rows)
    let format = outputFormat(channels, depth)
    try options.checkImage(width, height, format)
    if columns * rows > cast(u64, Swag.S32.Max) / cast(u64, format.bitsPerPixel() / 8)
    {
        fail UnsupportedFormatError{"DPX image needs more than 2 GiB of decoded pixel memory"}
    }

    // Element bounds come from the supplied bytes. Some DPX writers leave a stale file-size field.
    let limit      = bytes.count
    var byteOffset = cast(u64, read32(element, 28, bigEndian))
    if not byteOffset or byteOffset == Undefined
    {
        byteOffset = read32(header, 4, bigEndian)
    }

    if byteOffset < ElementOffset + ElementSize or byteOffset > limit
    {
        fail InvalidFormatError{"DPX image element points outside the file"}
    }

    let rowSamples = columns * channels
    var rowBytes: u64
    switch depth
    {
    case 1:  rowBytes = (rowSamples + 31) / 32 * 4
    case 10: rowBytes = packing ? (rowSamples + 2) / 3 * 4 : (rowSamples * 10 + 31) / 32 * 4
    case 12: rowBytes = packing ? rowSamples * 2 : (rowSamples * 12 + 31) / 32 * 4
    default: rowBytes = rowSamples * (depth / 8)
    }

    let linePadding = read32(element, 32, bigEndian)
    let endPadding  = read32(element, 36, bigEndian)
    let trailer     = endPadding == Undefined ? 0_u64 : cast(u64, endPadding)
    if trailer > limit - byteOffset
    {
        fail InvalidFormatError{"DPX end padding is truncated"}
    }

    let available = limit - byteOffset - trailer
    var pitch     = rowBytes + (linePadding == Undefined ? 0_u64 : cast(u64, linePadding))

    // Some writers align byte or word rows without recording the extra padding.
    let aligned         = (pitch + 3) & ~3_u64
    let availablePerRow = available / rows
    if (linePadding == 0 or linePadding == Undefined) and
       availablePerRow == aligned and
       aligned * rows == available
    {
        pitch = aligned
    }

    if pitch > availablePerRow
    {
        fail InvalidFormatError{"DPX image data or row padding is truncated"}
    }

    return {columns, rows, width, height, format, byteOffset, pitch, rowSamples, channels,
            depth, packing, orientation, bigEndian, descriptor == 52, depth == 32 and element[21] == TransferLinear}
}

#[Swag.Inline]
internal func normalize!{Bits: u32}(value: u32)->u16
{
    const Shift   = 16 - Bits
    const Maximum = (1_u32 << Bits) - 1
    let whole    = value << Shift
    let fraction = whole - value + Maximum / 2

    // Divide the fractional contribution by (2^Bits - 1) with a carry fold.
    return cast(u16, whole + ((fraction + (fraction >> Bits) + 1) >> Bits))
}

#[Swag.Inline]
internal func normalizeWords!{Bits: u32}(samples: Math.Simd.U16x8)->Math.Simd.U16x8
{
    using Math.Simd
    #static if Bits == 10
    {
        // Find the rounded fractional part of 65535 / 1023 = 64 + 63 / 1023.
        // Over 0..1023, rounding after the 8072 / 65536 high product is exact.
        let twiceFraction = mulHigh(samples, splat(8072_u16))
        return (samples << 6) + average(twiceFraction, splat(0_u16))
    }
    else
    {
        // For each 12-bit code, floor((code + 137) * 240 / 65536) equals
        // the rounded fractional part of code * 15 / 4095.
        return (samples << 4) + mulHigh(samples + splat(137_u16), splat(240_u16))
    }
}

internal func decodeFilled10!{Big: bool, Pad: u32, Gray: bool}(source: [..] const u8, target: [..] u8, count: u64)
{
    const FirstShift = Gray ? Pad : Pad + 20
    const LastShift  = Gray ? Pad + 20 : Pad
    using Math.Simd

    // Each field fits in two adjacent bytes. Shuffle those bytes into native
    // 16-bit lanes, shift each field to the top, then take the ten high bits.
    const Byte0      = Big ? 3_u8 : 0_u8
    const Byte1      = Big ? 2_u8 : 1_u8
    const Byte2      = Big ? 1_u8 : 2_u8
    const Byte3      = Big ? 0_u8 : 3_u8
    const FirstLow   = Gray ? Byte0 : Byte2
    const FirstHigh  = Gray ? Byte1 : Byte3
    const LastLow    = Gray ? Byte2 : Byte0
    const LastHigh   = Gray ? Byte3 : Byte1
    const FirstEight = cast(U8x16, [FirstLow, FirstHigh, Byte1, Byte2, LastLow, LastHigh,
                                    FirstLow + 4, FirstHigh + 4, Byte1 + 4, Byte2 + 4, LastLow + 4, LastHigh + 4,
                                    FirstLow + 8, FirstHigh + 8, Byte1 + 8, Byte2 + 8])
    const LastFour = cast(U8x16, [LastLow + 8, LastHigh + 8,
                                  FirstLow + 12, FirstHigh + 12, Byte1 + 12, Byte2 + 12, LastLow + 12, LastHigh + 12,
                                  0x80_u8, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
    const AlignFirst = 1_u16 << (6 - (FirstShift % 8))
    const AlignMid   = 1_u16 << (6 - (Pad + 10) % 8)
    const AlignLast  = 1_u16 << (6 - (LastShift % 8))
    const AlignEight = cast(U16x8, [AlignFirst, AlignMid, AlignLast, AlignFirst, AlignMid, AlignLast, AlignFirst, AlignMid])
    const AlignFour  = cast(U16x8, [AlignLast, AlignFirst, AlignMid, AlignLast, 0_u16, 0, 0, 0])
    let groups = count / 3
    var x: u64
    while groups - x >= 4
    {
        let bytes  = Slice.loadAt!{U8x16}(source, x * 4)
        let first  = cast #bit(U16x8, shuffle(bytes, FirstEight))
        let last   = cast #bit(U16x8, shuffle(bytes, LastFour))
        let output = target[x * 6 until x * 6 + 24]
        Slice.storeAt(output, 0, normalizeWords!{10}((first * AlignEight) >> 6))
        let tail = normalizeWords!{10}((last * AlignFour) >> 6)
        Slice.storeAt(output, 16, (cast #bit(U64x2, tail))[0])
        x += 4
    }

    for i in x until groups
    {
        let word = read32(source, i * 4, Big)
        Slice.storeAt(target, i * 6, normalize!{10}((word >> FirstShift) & 1023))
        Slice.storeAt(target, i * 6 + 2, normalize!{10}((word >> (Pad + 10)) & 1023))
        Slice.storeAt(target, i * 6 + 4, normalize!{10}((word >> LastShift) & 1023))
    }

    let tail = count % 3
    if tail
    {
        let word = read32(source, groups * 4, Big)
        Slice.storeAt(target, groups * 6, normalize!{10}((word >> FirstShift) & 1023))
        if tail == 2
        {
            Slice.storeAt(target, groups * 6 + 2, normalize!{10}((word >> (Pad + 10)) & 1023))
        }
    }
}

internal func decodePacked!{Big: bool, Bits: u32}(source: [..] const u8, target: [..] u8, count: u64)
{
    const Mask = (1_u64 << Bits) - 1
    var word: u64
    var bits: u32
    var offset = 0_u64
    for i in count
    {
        if bits < Bits
        {
            word   |= cast(u64, read32(source, offset, Big)) << bits
            bits   += 32
            offset += 4
        }

        Slice.storeAt(target, i * 2, normalize!{Bits}(cast(u32, word & Mask)))
        word >>= Bits
        bits -= Bits
    }
}

internal func decodeFilled12!{Big: bool, Shift: u32}(source: [..] const u8, target: [..] u8, count: u64)
{
    using Math.Simd
    const Swap = cast(U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
    var x: u64
    while count - x >= 8
    {
        var bytes = Slice.loadAt!{U8x16}(source, x * 2)
        #static if Big != (Math.bigEndianToNative(1_u16) == 1)
        {
            bytes = shuffle(bytes, Swap)
        }

        let value = (cast #bit(U16x8, bytes) >> Shift) & splat(4095_u16)
        Slice.storeAt(target, x * 2, normalizeWords!{12}(value))
        x += 8
    }

    for i in x until count
    {
        let value = (cast(u32, read16(source, i * 2, Big)) >> Shift) & 4095
        Slice.storeAt(target, i * 2, normalize!{12}(value))
    }
}

internal func swapSampleBytes!{Depth: u8}(source: [..] const u8, target: [..] u8, count: u64)
{
    using Math.Simd
    const Bytes = Depth / 8
    const Lanes = 16 / Bytes
    #static if Depth == 16
    {
        const Order = cast(U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
    }
    else
    {
        const Order = cast(U8x16, [3_u8, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12])
    }

    var i = 0_u64
    while count - i >= Lanes * 4
    {
        let input  = source[i * Bytes until i * Bytes + 64]
        let output = target[i * Bytes until i * Bytes + 64]
        Slice.storeAt(output, 0, shuffle(Slice.loadAt!{U8x16}(input, 0), Order))
        Slice.storeAt(output, 16, shuffle(Slice.loadAt!{U8x16}(input, 16), Order))
        Slice.storeAt(output, 32, shuffle(Slice.loadAt!{U8x16}(input, 32), Order))
        Slice.storeAt(output, 48, shuffle(Slice.loadAt!{U8x16}(input, 48), Order))
        i += Lanes * 4
    }

    while count - i >= Lanes
    {
        Slice.storeAt(target, i * Bytes, shuffle(Slice.loadAt!{U8x16}(source, i * Bytes), Order))
        i += Lanes
    }

    for index in i until count
    {
        #static if Depth == 16
        {
            Slice.storeAt(target, index * 2, Swag.byteSwap(Slice.loadAt!{u16}(source, index * 2)))
        }
        else
        {
            Slice.storeAt(target, index * 4, Swag.byteSwap(Slice.loadAt!{u32}(source, index * 4)))
        }
    }
}

func reorderAbgr!{T}(row: [..] u8, pixels: u64)
{
    using Math.Simd
    const PixelBytes      = 4 * #sizeof(T)
    const PixelsPerVector = 16 / PixelBytes
    #static if #sizeof(T) == 1
    {
        const Order = cast(U8x16, [3_u8, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12])
    }
    else if #sizeof(T) == 2
    {
        const Order = cast(U8x16, [6_u8, 7, 4, 5, 2, 3, 0, 1, 14, 15, 12, 13, 10, 11, 8, 9])
    }
    else
    {
        const Order = cast(U8x16, [12_u8, 13, 14, 15, 8, 9, 10, 11, 4, 5, 6, 7, 0, 1, 2, 3])
    }

    var i = 0_u64
    while pixels - i >= PixelsPerVector
    {
        let at = i * PixelBytes
        Slice.storeAt(row, at, shuffle(Slice.loadAt!{U8x16}(row, at), Order))
        i += PixelsPerVector
    }

    for x in i until pixels
    {
        let at            = x * PixelBytes
        let samples       = Slice.loadAt!{#type [4] T}(row, at)
        let turned: [4] T = [samples[3], samples[2], samples[1], samples[0]]
        Slice.storeAt(row, at, turned)
    }
}

func decodeBilevel(source: [..] const u8, target: [..] u8, count: u64)
{
    let groups = count / 8
    for i in groups
    {
        // Binary DPX stores the leftmost sample in the most significant bit of the byte.
        let spread = cast(u64, source[i]) * #wrap 0x8040_2010_0804_0201_u64
        let lanes  = (spread & 0x8080_8080_8080_8080_u64) >> 7
        Math.writeLittleEndian(target, i * 8, lanes * 255)
    }

    for i in groups * 8 until count
    {
        target[i] = ((source[groups] >> (7 - (i & 7))) & 1) * 255
    }
}

func decodeRow!{Big: bool}(layout: *const Layout, source: [..] const u8, target: [..] u8)
{
    let count = layout.rowSamples
    switch layout.depth
    {
    case 1:
        decodeBilevel(source, target, count)

    case 8:
        Slice.copy(target[0 until count], source[0 until count])

    case 10:
        if layout.packing == 0
        {
            decodePacked!{Big, 10}(source, target, count)
        }
        else if layout.packing == 1
        {
            if layout.channels == 1
            {
                // The common grayscale convention stores the first datum in the low slot.
                decodeFilled10!{Big, 2, true}(source, target, count)
            }
            else
            {
                decodeFilled10!{Big, 2, false}(source, target, count)
            }
        }
        else if layout.channels == 1
        {
            decodeFilled10!{Big, 0, true}(source, target, count)
        }
        else
        {
            decodeFilled10!{Big, 0, false}(source, target, count)
        }

    case 12:
        if layout.packing == 0
        {
            decodePacked!{Big, 12}(source, target, count)
        }
        else if layout.packing == 1
        {
            decodeFilled12!{Big, 4}(source, target, count)
        }
        else
        {
            decodeFilled12!{Big, 0}(source, target, count)
        }

    case 16:
        if Big != (Math.bigEndianToNative(1_u16) == 1)
        {
            swapSampleBytes!{16}(source[0 until count * 2], target[0 until count * 2], count)
        }
        else
        {
            Slice.copy(target[0 until count * 2], source[0 until count * 2])
        }

    case 32:
        if Big != (Math.bigEndianToNative(1_u16) == 1)
        {
            swapSampleBytes!{32}(source[0 until count * 4], target[0 until count * 4], count)
        }
        else
        {
            Slice.copy(target[0 until count * 4], source[0 until count * 4])
        }
    }

    if layout.abgr
    {
        switch layout.depth
        {
        case 8:  reorderAbgr!{u8}(target, layout.columns)
        case 32: reorderAbgr!{u32}(target, layout.columns)
        default: reorderAbgr!{u16}(target, layout.columns)
        }
    }
}

func decodeStoredRow(layout: *const Layout, source: [..] const u8, target: [..] u8)
{
    if layout.bigEndian
    {
        decodeRow!{true}(layout, source, target)
    }
    else
    {
        decodeRow!{false}(layout, source, target)
    }
}

// Decodes each stored row, and puts its pixels where the orientation of the file says.
//
// Orientation bits: 1 mirrors the image, 2 stores its rows from the bottom, 4 stores columns
// instead of rows.
internal func decodePixels!{L}(image: *Image, layout: *const L, source: [..] const u8, decodeRow: func(*const L, [..] const u8, [..] u8))
{
    let target        = image.pixels.toSlice()
    let stride        = cast(u64, image.rowStride)
    let bytesPerPixel = cast(u64, image.bytesPerPixel)
    let isMirrored    = (layout.orientation & 1) != 0
    let isBottomUp    = (layout.orientation & 2) != 0
    let isTransposed  = (layout.orientation & 4) != 0
    if not isMirrored and not isTransposed
    {
        // Pixel stores bottom-up rows too.
        for y in layout.rows
        {
            let targetY = isBottomUp ? y : layout.rows - 1 - y
            decodeRow(layout, source[y * layout.pitch to], target[targetY * stride until (targetY + 1) * stride])
        }

        return
    }

    let width  = cast(u64, layout.width)
    let height = cast(u64, layout.height)
    var scratch: Array!{u8}
    scratch.resize(layout.columns * bytesPerPixel)
    let row = scratch.toSlice()
    for y in layout.rows
    {
        decodeRow(layout, source[y * layout.pitch to], row)
        for x in layout.columns
        {
            let axisX   = isTransposed ? y : x
            let axisY   = isTransposed ? x : y
            let targetX = isMirrored ? width - 1 - axisX : axisX
            let targetY = isBottomUp ? axisY : height - 1 - axisY
            let at      = targetY * stride + targetX * bytesPerPixel
            Slice.copy(target[at until at + bytesPerPixel], row[x * bytesPerPixel until (x + 1) * bytesPerPixel])
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"DPX - Digital Picture Exchange", ".dpx"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let layout = try readLayout(buffer, options)
        if not options.decodePixels
        {
            var described = Image.describe(layout.width, layout.height, layout.format)
            described.setColorEncoding(layout.linear ? .Linear : .Unspecified)
            return described
        }

        var image = Image.create(layout.width, layout.height, layout.format)
        image.setColorEncoding(layout.linear ? .Linear : .Unspecified)
        decodePixels(ref image, ref layout, buffer[layout.byteOffset to], ref decodeStoredRow)
        return #move image
    }
}
