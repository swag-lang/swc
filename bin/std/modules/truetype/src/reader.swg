using Swag, Core

func assertRange(buffer: [..] const u8, offset, length: u64) fail
{
    if offset > buffer.count or length > buffer.count - offset
    {
        try fault(0x03)
    }
}

func getSlice(buffer: [..] const u8, offset, length: u64)->[..] const u8 fail
{
    try assertRange(buffer, offset, length)
    return Swag.makeSlice(buffer.buffer + offset, length)
}

// Reads that answer zero past the end of the table instead of raising.
//
// A table's extent is settled once, when the face is opened. Inside a glyph, a
// kerning pair or a charstring, every two bytes would otherwise carry a bounds
// check that raises and a check of that error at the caller, which is more code
// than the read itself - and there are thousands of them for one line of text.
// A font that points outside its own tables draws a wrong glyph here, which is
// what FreeType and stb_truetype also do, instead of failing mid-outline.
func peekU8(buffer: [..] const u8, offset: u64)->u8
{
    if offset >= buffer.count
    {
        return 0
    }

    let buf = buffer
    return buf[offset]
}

func peekU16(buffer: [..] const u8, offset: u64)->u16
{
    if offset > buffer.count
    {
        return 0
    }

    if buffer.count - offset < 2
    {
        return 0
    }

    let buf = buffer
    return cast(u16, buf[offset]) << 8 | buf[offset + 1]
}

func peekS16(buffer: [..] const u8, offset: u64)->s16
{
    let value = peekU16(buffer, offset)
    if value <= 0x7FFF
    {
        return cast(s16, value)
    }

    return cast(s16, (cast(s32, value) - 0x1_0000))
}

func peekU24(buffer: [..] const u8, offset: u64)->u32
{
    if offset > buffer.count
    {
        return 0
    }

    if buffer.count - offset < 3
    {
        return 0
    }

    let buf = buffer
    return cast(u32, buf[offset]) << 16 | cast(u32, buf[offset + 1]) << 8 | buf[offset + 2]
}

func peekU32(buffer: [..] const u8, offset: u64)->u32
{
    if offset > buffer.count
    {
        return 0
    }

    if buffer.count - offset < 4
    {
        return 0
    }

    let buf = buffer
    return cast(u32, buf[offset]) << 24 |
           cast(u32, buf[offset + 1]) << 16 |
           cast(u32, buf[offset + 2]) << 8 |
           buf[offset + 3]
}

func peekF2Dot14(buffer: [..] const u8, offset: u64)->f64 => peekS16(buffer, offset) / 16384.0

func readU8(buffer: [..] const u8, offset: u64)->u8 fail
{
    try assertRange(buffer, offset, 1)
    let buf = buffer
    return buf[offset]
}

func readU16(buffer: [..] const u8, offset: u64)->u16 fail
{
    try assertRange(buffer, offset, 2)
    let buf = buffer
    return cast(u16, buf[offset]) << 8 | buf[offset + 1]
}

func readS16(buffer: [..] const u8, offset: u64)->s16 fail
{
    let value = try readU16(buffer, offset)
    if value <= 0x7FFF
    {
        return cast(s16, value)
    }

    return cast(s16, (cast(s32, value) - 0x1_0000))
}

// Reads the 24-bit big-endian form the 'cmap' format-14 subtable stores code points in.
func readU24(buffer: [..] const u8, offset: u64)->u32 fail
{
    try assertRange(buffer, offset, 3)
    let buf = buffer
    return cast(u32, buf[offset]) << 16 | cast(u32, buf[offset + 1]) << 8 | buf[offset + 2]
}

func readU32(buffer: [..] const u8, offset: u64)->u32 fail
{
    try assertRange(buffer, offset, 4)
    let buf = buffer
    return cast(u32, buf[offset]) << 24 |
           cast(u32, buf[offset + 1]) << 16 |
           cast(u32, buf[offset + 2]) << 8 |
           buf[offset + 3]
}

func readS32(buffer: [..] const u8, offset: u64)->s32 fail
{
    let value = try readU32(buffer, offset)
    if value <= 0x7FFF_FFFF
    {
        return cast(s32, value)
    }

    return cast(s32, (cast(s64, value) - 0x1_0000_0000))
}

func readF2Dot14(buffer: [..] const u8, offset: u64)->f64 fail => try readS16(buffer, offset) / 16384.0

func roundDiv(value, divisor: s64)->s32
{
    if not divisor
    {
        return 0
    }

    if value >= 0
    {
        return cast(s32, ((value + divisor / 2) / divisor))
    }

    return cast(s32, -(((-value) + divisor / 2) / divisor))
}

func scale26_6(value: s32, ppem, unitsPerEm: u32)->s32 fail
{
    if not unitsPerEm
    {
        try fault(0x17)
    }

    let scaled  = cast(s64, value) * cast(s64, ppem) * 64
    let divisor = cast(s64, unitsPerEm)
    var rounded: s64
    if scaled >= 0
    {
        rounded = (scaled + divisor / 2) / divisor
    }
    else
    {
        rounded = -((-scaled + divisor / 2) / divisor)
    }

    if rounded < Swag.S32.Min or rounded > Swag.S32.Max
    {
        try fault(0x17)
    }

    return cast(s32, rounded)
}

struct PointScale
{
    divisor:    u64
    pixelScale: u64
    multiplier: u64
    fastLimit:  u64
}

impl PointScale
{
    const FractionBits = 32
    const HalfUnit     = 1_u64 << (FractionBits - 1)

    func create(unitsPerEm, ppem: u16)->PointScale fail
    {
        if not unitsPerEm
        {
            try fault(0x17)
        }

        let divisor    = cast(u64, unitsPerEm)
        let pixelScale = cast(u64, ppem) * 64
        let multiplier = ((pixelScale << FractionBits) + divisor - 1) / divisor

        // Bias the multiplier upward to round exact ties away from zero. Keep
        // its error below 1/(2*divisor), the closest other result can be to a tie.
        let errorLimit   = (HalfUnit - 1) / divisor
        let productLimit = (Swag.U64.Max - HalfUnit) / Math.max(multiplier, 1_u64)
        return {divisor, pixelScale, multiplier, Math.min(errorLimit, productLimit)}
    }

    #[Swag.Inline]
    mtd const apply(value: s32)->s32 fail
    {
        let magnitude = cast(u64, Math.abs(cast(s64, value)))
        var quotient: u64
        if magnitude <= .fastLimit
        {
            quotient = (magnitude * .multiplier + HalfUnit) >> FractionBits
        }
        else
        {
            quotient = (magnitude * .pixelScale + .divisor / 2) / .divisor
        }

        let rounded = value < 0 ? -cast(s64, quotient) : cast(s64, quotient)
        if rounded < Swag.S32.Min or rounded > Swag.S32.Max
        {
            try fault(0x17)
        }

        return cast(s32, rounded)
    }

    #[Swag.Inline]
    mtd const applyFour(values: Math.Simd.S32x4)->Math.Simd.S32x4 fail
    {
        let magnitudes = cast #bit(Math.Simd.U32x4, Math.abs(values))
        if not Swag.vecMask(magnitudes > Math.Simd.splat(cast(u32, .fastLimit)))
        {
            // The integer part contributes directly. Widen the fractional products
            // so their rounded carry can join it without losing low bits.
            let fraction = Math.Simd.splat(cast(u32, .multiplier & Swag.U32.Max))
            let whole    = cast(u32, .multiplier >> FractionBits)
            let low      = (Math.Simd.mulWidenLow(magnitudes, fraction) + HalfUnit) >> FractionBits
            let high     = (Math.Simd.mulWidenHigh(magnitudes, fraction) + HalfUnit) >> FractionBits
            let carried  = Math.Simd.deinterleaveEven(cast #bit(Math.Simd.U32x4, low), cast #bit(Math.Simd.U32x4, high))
            let quotient = magnitudes * whole + carried
            let signs    = cast #bit(Math.Simd.U32x4, values >> 31)
            let limits   = cast(u32, Swag.S32.Max) - signs
            if not Swag.vecMask(quotient > limits)
            {
                return cast #bit(Math.Simd.S32x4, (quotient ^ signs) - signs)
            }
        }

        let first  = try .apply(values[0])
        let second = try .apply(values[1])
        let third  = try .apply(values[2])
        let fourth = try .apply(values[3])
        return cast(Math.Simd.S32x4, [first, second, third, fourth])
    }
}

#[Swag.Inline]
func readPackedOffset(entry: [*] const u8, width: u8)->u32
{
    switch width
    {
    case 1:  return entry[0]
    case 2:  return Math.make16(entry[0], entry[1])
    case 3:  return Math.make32(0, entry[0], entry[1], entry[2])
    default: return Math.make32(entry[0], entry[1], entry[2], entry[3])
    }
}

// Validates `count` adjacent pairs in a bounded sequence of `count + 1` offsets.
// The last offset bounds all earlier values once the sequence is known to be monotonic.
func validatePackedOffsets!{width: u8}(offsets: [*] const u8, count: u32)->u32 fail
{
    var checked = 0_u32

    // After unpacking, carry the last offset forward and align it into the next comparison.
    #static if Math.nativeToBigEndian(1_u16) != 1
    {
        #static if width == 2
        {
            const SwapWords = cast(Math.Simd.U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
            var previousValues = Math.Simd.splat(cast(u16, readPackedOffset(offsets, width)))
            var entry = offsets + width
            while count - checked >= 8
            {
                let following = cast #bit(Math.Simd.U16x8, Math.Simd.permute(Math.Simd.load(entry), SwapWords))
                let previous  = Math.Simd.align(previousValues, following, 14)
                if Swag.vecMask(previous > following)
                {
                    try fault(0x08)
                }

                previousValues = following
                entry          += 16
                checked        += 8
            }
        }
        else if width == 3 or width == 4
        {
            const ExpandOffsets = cast(Math.Simd.U8x16, [2_u8, 1, 0, 128, 5, 4, 3, 128, 8, 7, 6, 128, 11, 10, 9, 128])
            const SwapOffsets   = cast(Math.Simd.U8x16, [3_u8, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12])

            // Three-byte offsets need six entries for a full 16-byte load.
            const LoadEntries = width == 3 ? 6 : 4
            var previousValues = Math.Simd.splat(readPackedOffset(offsets, width))
            var entry = offsets + width
            while count - checked >= LoadEntries
            {
                let packed = Math.Simd.load(entry)
                #static if width == 3
                {
                    let following = cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(packed, ExpandOffsets))
                }
                else
                {
                    let following = cast #bit(Math.Simd.U32x4, Math.Simd.permute(packed, SwapOffsets))
                }

                let previous = Math.Simd.align(previousValues, following, 12)
                if Swag.vecMask(previous > following)
                {
                    try fault(0x08)
                }

                previousValues = following
                entry          += width * 4
                checked        += 4
            }
        }
    }

    var scalarEntry = offsets + cast(u64, checked) * width
    var lastOffset  = readPackedOffset(scalarEntry, width)
    scalarEntry += width
    for checked until count
    {
        let offset = readPackedOffset(scalarEntry, width)
        if offset < lastOffset
        {
            try fault(0x08)
        }

        lastOffset  = offset
        scalarEntry += width
    }

    return lastOffset
}
