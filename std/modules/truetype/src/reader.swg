#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

func assertRange(buffer: [..] const u8, offset, length: u64) fail
{
    if offset > buffer.count or length > buffer.count - offset
    {
        try fault(.BrokenFile)
    }
}

func getSlice(buffer: [..] const u8, offset, length: u64)->[..] const u8 fail
{
    try assertRange(buffer, offset, length)
    return buffer[offset until offset + length]
}

// Reads that answer zero past the end of the table instead of raising.
//
// A table's extent is settled once, when the face is opened. Inside a glyph, a
// kerning pair or a charstring, every two bytes would otherwise carry a bounds
// check that raises and a check of that error at the caller, which is more code
// than the read itself - and there are thousands of them for one line of text.
// A font that points outside its own tables draws a wrong glyph here, which is
// what FreeType and stb_truetype also do, instead of failing mid-outline.
#[Swag.Inline]
private func peekInteger!{T}(buffer: [..] const u8, offset: u64)->T
{
    if offset > buffer.count or buffer.count - offset < #sizeof(T)
    {
        return 0
    }

    return Math.readBigEndian!{T}(buffer, offset)
}

func peekU8(buffer: [..] const u8, offset: u64)->u8 => offset < buffer.count ? buffer[offset] : 0

func peekU16(buffer: [..] const u8, offset: u64)->u16 => peekInteger!{u16}(buffer, offset)

func peekS16(buffer: [..] const u8, offset: u64)->s16 => peekInteger!{s16}(buffer, offset)

func peekU24(buffer: [..] const u8, offset: u64)->u32
{
    if offset > buffer.count or buffer.count - offset < 3
    {
        return 0
    }

    return readPackedOffset(buffer, offset, 3)
}

func peekU32(buffer: [..] const u8, offset: u64)->u32 => peekInteger!{u32}(buffer, offset)

func peekF2Dot14(buffer: [..] const u8, offset: u64)->f64 => peekS16(buffer, offset) / 16384.0

#[Swag.Inline]
private func readInteger!{T}(buffer: [..] const u8, offset: u64)->T fail
{
    try assertRange(buffer, offset, #sizeof(T))
    return Math.readBigEndian!{T}(buffer, offset)
}

func readU8(buffer: [..] const u8, offset: u64)->u8 fail   => try readInteger!{u8}(buffer, offset)
func readU16(buffer: [..] const u8, offset: u64)->u16 fail => try readInteger!{u16}(buffer, offset)
func readS16(buffer: [..] const u8, offset: u64)->s16 fail => try readInteger!{s16}(buffer, offset)
func readU32(buffer: [..] const u8, offset: u64)->u32 fail => try readInteger!{u32}(buffer, offset)
func readS32(buffer: [..] const u8, offset: u64)->s32 fail => try readInteger!{s32}(buffer, offset)

func readF2Dot14(buffer: [..] const u8, offset: u64)->f64 fail => try readS16(buffer, offset) / 16384.0

// Reads the 24-bit big-endian form the 'cmap' format-14 subtable stores code points in.
func readU24(buffer: [..] const u8, offset: u64)->u32 fail
{
    try assertRange(buffer, offset, 3)
    return readPackedOffset(buffer, offset, 3)
}

// Divides and rounds to the nearest integer, an exact half going away from zero.
private func divideRounded(value, divisor: s64)->s64
{
    let half = divisor / 2
    return value >= 0 ? (value + half) / divisor : -((half - value) / divisor)
}

func roundDiv(value, divisor: s64)->s32 => divisor ? cast(s32, divideRounded(value, divisor)) : 0

// Raises when the scale is undefined or its result leaves the signed 32-bit range.
func checkedRoundDiv(value, divisor: s64)->s32 fail
{
    if not divisor
    {
        try fault(.InvalidPixelSize)
    }

    let rounded = divideRounded(value, divisor)
    if rounded < Swag.S32.Min or rounded > Swag.S32.Max
    {
        try fault(.InvalidPixelSize)
    }

    return cast(s32, rounded)
}

// Scales a design-unit distance to 26.6 pixels.
func scale26_6(value: s32, ppem, unitsPerEm: u32)->s32 fail =>
    try checkedRoundDiv(cast(s64, value) * ppem * 64, unitsPerEm)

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
            try fault(.InvalidPixelSize)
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
            try fault(.InvalidPixelSize)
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
func readPackedOffset(table: [..] const u8, at: u64, width: u8)->u32
{
    switch width
    {
    case 1:  return table[at]
    case 2:  return Math.make16(table[at], table[at + 1])
    case 3:  return Math.make32(0, table[at], table[at + 1], table[at + 2])
    default: return Math.make32(table[at], table[at + 1], table[at + 2], table[at + 3])
    }
}

// Validates `count` adjacent pairs in a bounded sequence of `count + 1` offsets.
// The last offset bounds all earlier values once the sequence is known to be monotonic.
func validatePackedOffsets!{width: u8}(offsets: [..] const u8, count: u32)->u32 fail
{
    var checked = 0_u32

    // After unpacking, carry the last offset forward and align it into the next comparison.
    #static if Math.nativeToBigEndian(1_u16) != 1
    {
        #static if width == 2
        {
            var previousValues = Math.Simd.splat(cast(u16, readPackedOffset(offsets, 0, width)))
            var entry = cast(u64, width)
            while count - checked >= 8
            {
                let following = Math.byteSwap(Slice.loadAt!{Math.Simd.U16x8}(offsets, entry))
                let previous  = Math.Simd.align(previousValues, following, 14)
                if Swag.vecMask(previous > following)
                {
                    try fault(.BrokenTable)
                }

                previousValues = following
                entry          += 16
                checked        += 8
            }
        }
        else if width == 3 or width == 4
        {
            const ExpandOffsets = cast(Math.Simd.U8x16, [2_u8, 1, 0, 128, 5, 4, 3, 128, 8, 7, 6, 128, 11, 10, 9, 128])

            // Three-byte offsets need six entries for a full 16-byte load.
            const LoadEntries = width == 3 ? 6 : 4
            var previousValues = Math.Simd.splat(readPackedOffset(offsets, 0, width))
            var entry = cast(u64, width)
            while count - checked >= LoadEntries
            {
                let packed = Slice.loadAt!{Math.Simd.U8x16}(offsets, entry)
                #static if width == 3
                {
                    let following = cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(packed, ExpandOffsets))
                }
                else
                {
                    let following = Math.byteSwap(cast #bit(Math.Simd.U32x4, packed))
                }

                let previous = Math.Simd.align(previousValues, following, 12)
                if Swag.vecMask(previous > following)
                {
                    try fault(.BrokenTable)
                }

                previousValues = following
                entry          += width * 4
                checked        += 4
            }
        }
    }

    var scalarEntry = cast(u64, checked) * width
    var lastOffset  = readPackedOffset(offsets, scalarEntry, width)
    scalarEntry += width
    for _ in checked until count
    {
        let offset = readPackedOffset(offsets, scalarEntry, width)
        if offset < lastOffset
        {
            try fault(.BrokenTable)
        }

        lastOffset  = offset
        scalarEntry += width
    }

    return lastOffset
}
