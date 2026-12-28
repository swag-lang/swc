#global #[Swag.StrictSafety]
#global namespace PackedPixel

using Core

private const ReverseBgr24  = cast(Math.Simd.U8x16, [13_u8, 14, 15, 10, 11, 12, 7, 8, 9, 4, 5, 6, 128, 128, 128, 128])
private const ReverseBgra32 = cast(Math.Simd.U8x16, [12_u8, 13, 14, 15, 8, 9, 10, 11, 4, 5, 6, 7, 0, 1, 2, 3])
private const RepeatBgr24   = cast(Math.Simd.U8x16, [0_u8, 1, 2, 0, 1, 2, 0, 1, 2, 0, 1, 2, 128, 128, 128, 128])
private const SwapRedBlue24 = cast(Math.Simd.U8x16, [2_u8, 1, 0, 5, 4, 3, 8, 7, 6, 11, 10, 9, 128, 128, 128, 128])
private const SwapRedBlue32 = cast(Math.Simd.U8x16, [2_u8, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15])
private const ShiftBytes1   = cast(Math.Simd.U8x16, [0x80_u8, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14])
private const ShiftBytes2   = cast(Math.Simd.U8x16, [0x80_u8, 0x80, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13])
private const ShiftBytes3   = cast(Math.Simd.U8x16, [0x80_u8, 0x80, 0x80, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])
private const ShiftBytes4   = cast(Math.Simd.U8x16, [0x80_u8, 0x80, 0x80, 0x80, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11])
private const ShiftBytes6   = cast(Math.Simd.U8x16, [0x80_u8, 0x80, 0x80, 0x80, 0x80, 0x80, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9])
private const ShiftBytes8   = cast(Math.Simd.U8x16, [0x80_u8, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0, 1, 2, 3, 4, 5, 6, 7])
private const ShiftBytes12  = cast(Math.Simd.U8x16, [0x80_u8, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0, 1, 2, 3])
private const CarryBytes6   = cast(Math.Simd.U8x16, [0_u8, 1, 2, 3, 4, 5, 0, 1, 2, 3, 4, 5, 0, 1, 2, 3])
private const CarryBytes3   = cast(Math.Simd.U8x16, [12_u8, 13, 14, 12, 13, 14, 12, 13, 14, 12, 13, 14, 12, 13, 14, 12])

func writeBgr(target: [..] u8, b, g, r: u8)
{
    target[0] = b
    target[1] = g
    target[2] = r
}

func writeBgra(target: [..] u8, b, g, r, a: u8)
{
    writeBgr(target, b, g, r)
    target[3] = a
}

// Reads palette index `x` of a row holding 1, 4 or 8 bits per index, most significant bits first.
func indexAt(row: [..] const u8, bitCount: u16, x: s32)->u32
{
    switch bitCount
    {
    case 1:  return (cast(u32, row[x / 8]) >> cast(u32, 7 - (x & 7))) & 1
    case 4:  return x & 1 ? row[x / 2] & 0x0F : row[x / 2] >> 4
    default: return row[x]
    }
}

// Returns how many packed pixels of `source`, from its first one, equal the first pixel of `pixel`.
func countSame24(pixel, source: [..] const u8)->u64
{
    using Math.Simd
    let pixelCount = source.count / 3
    let pair       = Slice.loadAt!{u16}(pixel, 0)
    let last       = pixel[2]
    let word       = cast(u32, pair) | (cast(u32, last) << 16)
    let pattern    = shuffle(cast #bit(U8x16, splat(word)), RepeatBgr24)
    var x          = 0_u64
    while pixelCount - x >= 6
    {
        let matches = bitmask(Slice.loadAt!{U8x16}(source, x * 3) == pattern)
        if (matches & 0xFFF) != 0xFFF
        {
            break
        }

        x += 4
    }

    while x < pixelCount
    {
        if Slice.loadAt!{u16}(source, x * 3) != pair or source[x * 3 + 2] != last
        {
            break
        }

        x += 1
    }

    return x
}

// Returns how many packed pixels of `source`, from its first one, equal the first pixel of `pixel`.
func countSame32(pixel, source: [..] const u8)->u64
{
    let pixelCount = source.count / 4
    let word       = Slice.loadAt!{u32}(pixel, 0)
    let pattern    = Math.Simd.splat(word)
    var x          = 0_u64
    while pixelCount - x >= 4
    {
        if not Math.Simd.allTrue(Slice.loadAt!{Math.Simd.U32x4}(source, x * 4) == pattern)
        {
            break
        }

        x += 4
    }

    while x < pixelCount
    {
        if Slice.loadAt!{u32}(source, x * 4) != word
        {
            break
        }

        x += 1
    }

    return x
}

// Exchanges red and blue in the packed pixels of `source`, which can be `destination`.
func swapRedBlue24(source: [..] const u8, destination: [..] u8)
{
    let pixelCount = source.count / 3
    var x = 0_u64

    // Each block reads four bytes after its pixels. The four loads come before the stores, since the slices can be the same
    // one and each wide store also writes the first bytes of the next group.
    while pixelCount - x >= 18
    {
        let input  = source[x * 3 until x * 3 + 52]
        let output = destination[x * 3 until x * 3 + 48]
        let first  = Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(input, 0), SwapRedBlue24)
        let second = Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(input, 12), SwapRedBlue24)
        let third  = Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(input, 24), SwapRedBlue24)
        let fourth = Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(input, 36), SwapRedBlue24)
        Slice.storeAt(output, 0, first)
        Slice.storeAt(output, 12, second)
        Slice.storeAt(output, 24, third)
        Image.storeLow12(output[36 until 48], fourth)
        x += 16
    }

    while pixelCount - x >= 6
    {
        Image.storeLow12(destination[x * 3 until x * 3 + 12], Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(source, x * 3), SwapRedBlue24))
        x += 4
    }

    while x < pixelCount
    {
        let srcPixel = source[x * 3 until x * 3 + 3]
        let dstPixel = destination[x * 3 until x * 3 + 3]
        let first    = srcPixel[0]
        dstPixel[0] = srcPixel[2]
        dstPixel[1] = srcPixel[1]
        dstPixel[2] = first
        x += 1
    }
}

// Exchanges red and blue in packed RGB8 or BGR8 samples.
//
// The two slices must be disjoint, have the same size, and hold complete three-byte pixels.
// Returns false without writing when any of these conditions fails.
public func swapRedBlue24Row(source: [..] const u8, destination: [..] u8)->bool
{
    if source.count != destination.count or
       source.count % 3 or
       (source.count and
        source.buffer < destination.buffer + destination.count and
        destination.buffer < source.buffer + source.count)
    {
        return false
    }

    swapRedBlue24(source, destination)
    return true
}

// Exchanges red and blue in the packed pixels of `source`, which can be `destination`.
func swapRedBlue32(source: [..] const u8, destination: [..] u8)
{
    let pixelCount = source.count / 4
    var x = 0_u64
    while pixelCount - x >= 4
    {
        Slice.storeAt(destination, x * 4, Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(source, x * 4), SwapRedBlue32))
        x += 4
    }

    while x < pixelCount
    {
        let srcPixel = source[x * 4 until x * 4 + 4]
        let dstPixel = destination[x * 4 until x * 4 + 4]
        let first    = srcPixel[0]
        dstPixel[0] = srcPixel[2]
        dstPixel[1] = srcPixel[1]
        dstPixel[2] = first
        dstPixel[3] = srcPixel[3]
        x += 1
    }
}

// Eight-bit alpha conversion is independent for each channel. Use the same normalized
// rounding as Image.convertAlphaTo, including zeroing RGB when the alpha sample is zero.
private func buildStraightAlpha8Table()->[65536] u8
{
    var result: #returntype
    for alpha in 1 until 256
    {
        let a = cast(f32, alpha) / 255.0
        for channel in 256

        {
            result[(alpha << 8) | channel] = normalizedToU8((cast(f32, channel) / 255.0) / a)
        }
    }

    return result
}

internal const StraightAlpha8Table = #run buildStraightAlpha8Table()

// Copies premultiplied RGBA8 or BGRA8 samples as straight alpha.
// Source and target may be the same buffer.
func writeStraightAlpha8(source: [..] const u8, target: [..] u8, swapRedBlue: bool)
{
    let blue = swapRedBlue ? 2 : 0
    let red  = 2 - blue
    for i in source.count / 4
    {
        let input  = source[i * 4 until i * 4 + 4]
        let output = target[i * 4 until i * 4 + 4]
        let alpha  = input[3]
        let values = StraightAlpha8Table[cast(u32, alpha) << 8 until (cast(u32, alpha) << 8) + 256]
        let b      = values[input[blue]]
        let g      = values[input[1]]
        let r      = values[input[red]]
        output[0] = b
        output[1] = g
        output[2] = r
        output[3] = alpha
    }
}

func fillBgr24Row(pixel: [..] const u8, destination: [..] u8)
{
    let pixelCount = destination.count / 3
    let packed     = cast(u32, pixel[0]) | (cast(u32, pixel[1]) << 8) | (cast(u32, pixel[2]) << 16)
    let pattern    = Math.Simd.shuffle(cast #bit(Math.Simd.U8x16, Math.Simd.splat(packed)), RepeatBgr24)
    var x          = 0_u64
    while pixelCount - x >= 4
    {
        Image.storeLow12(destination[x * 3 to], pattern)
        x += 4
    }

    while x < pixelCount
    {
        let dstPixel = destination[x * 3 until x * 3 + 3]
        dstPixel[0] = pixel[0]
        dstPixel[1] = pixel[1]
        dstPixel[2] = pixel[2]
        x += 1
    }
}

func fillBgra32Row(pixel: [..] const u8, destination: [..] u8)
{
    let pixelCount = destination.count / 4
    let word       = Slice.loadAt!{u32}(pixel, 0)
    let pattern    = Math.Simd.splat(word)
    var x          = 0_u64
    while pixelCount - x >= 4
    {
        Slice.storeAt(destination, x * 4, pattern)
        x += 4
    }

    while x < pixelCount
    {
        Slice.storeAt(destination, x * 4, word)
        x += 1
    }
}

func reverseBgr24Row(source: [..] const u8, destination: [..] u8)
{
    let pixelCount = source.count / 3
    var x = 0_u64
    while pixelCount - x >= 6
    {
        let pixels = Slice.loadAt!{Math.Simd.U8x16}(source, (pixelCount - x - 4) * 3 - 4)
        Image.storeLow12(destination[x * 3 to], Math.Simd.shuffle(pixels, ReverseBgr24))
        x += 4
    }

    while x < pixelCount
    {
        let srcPixel = source[(pixelCount - x - 1) * 3 until (pixelCount - x) * 3]
        let dstPixel = destination[x * 3 until x * 3 + 3]
        dstPixel[0] = srcPixel[0]
        dstPixel[1] = srcPixel[1]
        dstPixel[2] = srcPixel[2]
        x += 1
    }
}

func reverseBgra32Row(source: [..] const u8, destination: [..] u8)
{
    let pixelCount = source.count / 4
    var x = 0_u64
    while pixelCount - x >= 4
    {
        let pixels = Slice.loadAt!{Math.Simd.U8x16}(source, (pixelCount - x - 4) * 4)
        Slice.storeAt(destination, x * 4, Math.Simd.shuffle(pixels, ReverseBgra32))
        x += 4
    }

    while x < pixelCount
    {
        Slice.storeAt(destination, x * 4, Slice.loadAt!{u32}(source, (pixelCount - x - 1) * 4))
        x += 1
    }
}

// Restores byte deltas in a packed row using the matching bytes of the previous pixel.
//
// Additions wrap at 256. The first pixel is already restored. A zero stride or a
// partial pixel returns false and leaves the row untouched.
public func restoreHorizontalDeltasInPlace(row: [..] u8, bytesPerPixel: u64)->bool
{
    if not bytesPerPixel or row.count % bytesPerPixel
    {
        return false
    }

    restoreHorizontalDeltasImpl!{true}(row, row, bytesPerPixel)
    return true
}

// Restores each byte delta against the corresponding byte of the preceding pixel.
#[Swag.Inline]
func restoreHorizontalDeltas(source: [..] const u8, destination: [..] u8, bytesPerPixel: u64)
{
    restoreHorizontalDeltasImpl!{false}(source, destination, bytesPerPixel)
}

private func restoreHorizontalDeltasImpl!{InPlace: bool}(source: [..] const u8, destination: [..] u8, bytesPerPixel: u64)
{
    let count  = source.count
    var offset = 0_u64
    while offset < bytesPerPixel and offset < count
    {
        destination[offset] = source[offset]
        offset += 1
    }

    switch bytesPerPixel
    {
    case 1:
        while count - offset >= 16
        {
            var values = Slice.loadAt!{Math.Simd.U8x16}(source, offset)
            values += Math.Simd.shuffle(values, ShiftBytes1)
            values += Math.Simd.shuffle(values, ShiftBytes2)
            values += Math.Simd.shuffle(values, ShiftBytes4)
            values += Math.Simd.shuffle(values, ShiftBytes8)
            values += Math.Simd.splat(destination[offset - 1])
            Slice.storeAt(destination, offset, values)
            offset += 16
        }

    case 2:
        while count - offset >= 16
        {
            var values = Slice.loadAt!{Math.Simd.U8x16}(source, offset)
            values += Math.Simd.shuffle(values, ShiftBytes2)
            values += Math.Simd.shuffle(values, ShiftBytes4)
            values += Math.Simd.shuffle(values, ShiftBytes8)
            let carry = Slice.loadAt!{u16}(destination, offset - 2)
            values += cast #bit(Math.Simd.U8x16, Math.Simd.splat(carry))
            Slice.storeAt(destination, offset, values)
            offset += 16
        }

    case 3:

        // Carry the last complete RGB pixel to the next block. The extra byte
        // of each store remains inside the row. Preserve its residual when the
        // destination also supplies the next block.
        if count >= 16
        {
            var carry = Math.Simd.splat(0_u8)
            offset = 0
            while count - offset >= 16
            {
                var values = Slice.loadAt!{Math.Simd.U8x16}(source, offset)
                values += Math.Simd.shuffle(values, ShiftBytes3)
                values += Math.Simd.shuffle(values, ShiftBytes6)
                values += Math.Simd.shuffle(values, ShiftBytes12)
                values += carry
                carry  = Math.Simd.shuffle(values, CarryBytes3)
                #static if InPlace
                {
                    let low = cast #bit(Math.Simd.U64x2, values)
                    let end = cast #bit(Math.Simd.U64x2, Math.Simd.align(values, Math.Simd.splat(0_u8), 7))
                    Slice.storeAt(destination, offset, low[0])
                    Slice.storeAt(destination, offset + 7, end[0])
                }
                else
                {
                    Slice.storeAt(destination, offset, values)
                }

                offset += 15
            }
        }

    case 4:
        while count - offset >= 16
        {
            var values = Slice.loadAt!{Math.Simd.U8x16}(source, offset)
            values += Math.Simd.shuffle(values, ShiftBytes4)
            values += Math.Simd.shuffle(values, ShiftBytes8)
            let carry = Slice.loadAt!{u32}(destination, offset - 4)
            values += cast #bit(Math.Simd.U8x16, Math.Simd.splat(carry))
            Slice.storeAt(destination, offset, values)
            offset += 16
        }

    case 6:

        // Two six-byte pixels are complete per step. Keep the final pixel in a
        // register for in-place decoding, and write only the completed pixels.
        var carry = Math.Simd.splat(0_u8)
        #static if InPlace
        {
            if count >= 16
            {
                offset = 0
            }
        }

        while count - offset >= 16
        {
            var values = Slice.loadAt!{Math.Simd.U8x16}(source, offset)
            values += Math.Simd.shuffle(values, ShiftBytes6)
            values += Math.Simd.shuffle(values, ShiftBytes12)
            #static if InPlace
            {
                const LastPixel = cast(Math.Simd.U8x16, [6_u8, 7, 8, 9, 10, 11, 6, 7, 8, 9, 10, 11, 6, 7, 8, 9])
                values += carry
                carry  = Math.Simd.shuffle(values, LastPixel)
                Image.storeLow12(destination[offset to], values)
            }
            else
            {
                let prior = cast #bit(Math.Simd.U8x16, Math.Simd.splat(Slice.loadAt!{u64}(destination, offset - 6)))
                values += Math.Simd.shuffle(prior, CarryBytes6)
                Slice.storeAt(destination, offset, values)
            }

            offset += 12
        }

    case 8:
        while count - offset >= 16
        {
            var values = Slice.loadAt!{Math.Simd.U8x16}(source, offset)
            values += Math.Simd.shuffle(values, ShiftBytes8)
            let carry = Slice.loadAt!{u64}(destination, offset - 8)
            values += cast #bit(Math.Simd.U8x16, Math.Simd.splat(carry))
            Slice.storeAt(destination, offset, values)
            offset += 16
        }
    }

    while offset < count
    {
        destination[offset] = cast #bit(u8, (source[offset] + #wrap destination[offset - bytesPerPixel]))
        offset += 1
    }
}

// Arranges a palette of at most sixteen packed colors into byte lookup tables.
#[Swag.Inline]
func smallPaletteTables(packed: [..] const u32)->[4] Math.Simd.U8x16
{
    // One byte table per channel, indexed by the low four bits of each source byte.
    var channels: [4 * 16] u8
    for index in packed.count
    {
        let word = packed[index]
        channels[index + 0]  = cast(u8, (word & 255))
        channels[index + 16] = cast(u8, ((word >> 8) & 255))
        channels[index + 32] = cast(u8, ((word >> 16) & 255))
        channels[index + 48] = cast(u8, (word >> 24))
    }

    var tables: [4] Math.Simd.U8x16
    for channel in 4
    {
        tables[channel] = Slice.loadAt!{Math.Simd.U8x16}(channels, channel * 16)
    }

    return tables
}

const PaletteDropAlpha = cast(Math.Simd.U8x16, [0_u8, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14, 128, 128, 128, 128])

#[Swag.Inline]
func writeSmallPaletteHalf!{HAS_ALPHA: bool}(target: [..] u8, redGreen, blueAlpha: Math.Simd.U8x16)
{
    let rg     = cast #bit(Math.Simd.U16x8, redGreen)
    let ba     = cast #bit(Math.Simd.U16x8, blueAlpha)
    let first  = cast #bit(Math.Simd.U8x16, Math.Simd.interleaveLow(rg, ba))
    let second = cast #bit(Math.Simd.U8x16, Math.Simd.interleaveHigh(rg, ba))
    #static if HAS_ALPHA
    {
        Slice.storeAt(target, 0, first)
        Slice.storeAt(target, 16, second)
    }
    else
    {
        Image.storeLow12(target, Math.Simd.shuffle(first, PaletteDropAlpha))
        Image.storeLow12(target[12 to], Math.Simd.shuffle(second, PaletteDropAlpha))
    }
}

#[Swag.Inline]
func writeSmallPaletteRow!{HAS_ALPHA: bool}(source: [..] const u8, target: [..] u8, width: s32, tables: [..] const Math.Simd.U8x16, combined: *Math.Simd.U8x16)->s32
{
    const Step = HAS_ALPHA ? 4 : 3
    var x = 0
    while width - x >= 16
    {
        let keys = Slice.loadAt!{Math.Simd.U8x16}(source, cast(u64, x))
        deref combined |= keys
        let r = Math.Simd.shuffle(tables[0], keys)
        let g = Math.Simd.shuffle(tables[1], keys)
        let b = Math.Simd.shuffle(tables[2], keys)
        let a = Math.Simd.shuffle(tables[3], keys)
        let destination = target[cast(u64, x) * Step to]
        writeSmallPaletteHalf!{HAS_ALPHA}(destination, Math.Simd.interleaveLow(r, g), Math.Simd.interleaveLow(b, a))
        writeSmallPaletteHalf!{HAS_ALPHA}(destination[8 * Step to], Math.Simd.interleaveHigh(r, g), Math.Simd.interleaveHigh(b, a))
        x += 16
    }

    return x
}

#[Inline]
private func changedByteMask(first, second: [..] const u8, offset: s32, channels: u32)->u32
{
    let equal = Slice.loadAt!{Math.Simd.U8x16}(first, cast(u64, offset)) == Slice.loadAt!{Math.Simd.U8x16}(second, cast(u64, offset))
    return ~Math.Simd.bitmask(equal) & channels
}

// Finds the first and last changed byte in one packed row, optionally ignoring alpha.
func changedPackedRow(first, second: [..] const u8, rowBytes: s32, ignoreAlpha: bool)->struct { left, right: s32 }
{
    let channels  = ignoreAlpha ? 0x7777_u32 : 0xFFFF_u32
    let vectorEnd = rowBytes & ~15
    var start     = 0
    var mask: u32
    while start < vectorEnd
    {
        mask = changedByteMask(first, second, start, channels)
        if mask
        {
            break
        }

        start += 16
    }

    var left  = mask ? start + cast(s32, Math.trailingZeros(mask)) : rowBytes
    var right = -1
    for offset in vectorEnd until rowBytes
    {
        if (ignoreAlpha and (offset & 3) == 3) or first[offset] == second[offset]
        {
            continue
        }

        if left == rowBytes
        {
            left = offset
        }

        right = offset
    }

    if right >= 0 or not mask
    {
        return {left, right}
    }

    // The earliest changed group already supplies both bounds when no later group differs.
    var stop = vectorEnd - 16
    while stop > start
    {
        let last = changedByteMask(first, second, stop, channels)
        if last
        {
            return {left, stop + 31 - cast(s32, Math.leadingZeros(last))}
        }

        stop -= 16
    }

    return {left, start + 31 - cast(s32, Math.leadingZeros(mask))}
}
