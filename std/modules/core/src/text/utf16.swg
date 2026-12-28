#global public
#global namespace Utf16
#global #[Swag.StrictSafety, Swag.NeverLocks]

// The replacement character U+FFFD, which decoding returns for an invalid sequence.
const RuneError = Utf8.RuneError

// The first code point of the high-surrogate range, U+D800.
const Surr1 = 0xD800

// The first code point of the low-surrogate range, U+DC00.
const Surr2 = 0xDC00

// The first code point after the surrogate ranges, U+E000.
const Surr3 = 0xE000

// The first code point that needs a surrogate pair, U+10000.
const SurrSelf = 0x10000

// Decodes the first rune of `buffer` and returns it with the number of units it occupies.
//
// An unpaired surrogate returns `RuneError` with `eat` 1, and an empty `buffer` returns
// `RuneError` with `eat` 0.
func decodeRune(buffer: [..] const u16)->struct { c: rune, eat: u32 }
{
    if not buffer.count
    {
        return {c: RuneError, eat: 0}
    }

    let first = cast(u32, buffer[0])
    if first < Surr1 or first >= Surr3
    {
        return {c: cast(rune, first), eat: 1}
    }

    if first < Surr2 and buffer.count >= 2
    {
        let second = buffer[1]
        if Surr2 <= second and second < Surr3
        {
            let highBits = first - Surr1
            let lowBits  = second - Surr2
            return {c: ((highBits << 10) | lowBits) + SurrSelf, eat: 2}
        }
    }

    return {c: RuneError, eat: 1}
}

// Encodes `src` as UTF-16 into `dest` and returns the number of units written.
//
// `dest` must hold at least 2 units. A rune UTF-16 cannot encode, a surrogate or a value above
// [[Core.Utf8.MaxRune]], is written as `RuneError`.
func encodeRune(dest: [..] u16, src: rune)->u32
{
    Swag.assert(dest.count >= 2, "destination buffer is too small")
    switch
    {
    case 0 <= src and src < Surr1, Surr3 <= src and src < SurrSelf:
        dest[0] = cast(u16, src)
        return 1

    case SurrSelf <= src and src <= 0x10FFFF:
        let r = src - SurrSelf
        dest[0] = cast(u16, (Surr1 + ((r >> 10) & 0x3FF)))
        dest[1] = cast(u16, (Surr2 + (r & 0x3FF)))
        return 2

    default:
        dest[0] = cast(u16, RuneError)
        return 1
    }
}

// Converts the UTF-8 bytes of `src` to UTF-16 in `dest` and returns the number of units written.
//
// Size `dest` for the worst case of 2 units per byte. Each byte of an invalid sequence is
// written as `RuneError`.
func fromUtf8(dest: [..] u16, src: [..] const u8)->u64
{
    var count    = 0_u64
    var position = 0_u64

    const VectorSize = #sizeof(Math.Simd.U8x16)
    while position < src.count
    {
        if src.count - position >= VectorSize and dest.count - count >= VectorSize
        {
            let values = Slice.loadAt!{Math.Simd.U8x16}(src, position)
            if not Math.Simd.bitmask(values)
            {
                Slice.storeAt(dest, count, Math.Simd.widenLow(values))
                Slice.storeAt(dest, count + VectorSize / 2, Math.Simd.widenHigh(values))
                position, count += VectorSize
                continue
            }
        }

        let {c, eat} = Utf8.decodeRune(src[position to])

        Swag.assert(dest.count - count >= 2, "destination buffer is too small")
        count    += encodeRune(dest[count to], c)
        position += eat
    }

    return count
}

// Returns the UTF-16 conversion of the UTF-8 bytes of `src`.
func fromUtf8(src: [..] const u8)->Array!{u16}
{
    var result: #returntype
    #[Swag.Trusted("The conversion writes the units that it counts, and the others leave the array before anything reads them")]
    {
        result.truncate(fromUtf8(result.emplaceSlice(2 * src.count), src))
    }

    return result
}

// Encodes the runes of `src` as UTF-16 into `dest` and returns the number of units written.
//
// Size `dest` for the worst case of 2 units per rune.
func fromUnicode(dest: [..] u16, src: [..] const rune)->u64
{
    var count = 0_u64
    for codepoint in src
    {
        Swag.assert(dest.count - count >= 2, "destination buffer is too small")
        count += encodeRune(dest[count to], codepoint)
    }

    return count
}

// Returns the UTF-16 encoding of the runes of `src`.
func fromUnicode(src: [..] const rune)->Array!{u16}
{
    var result: #returntype
    #[Swag.Trusted("The conversion writes the units that it counts, and the others leave the array before anything reads them")]
    {
        result.truncate(fromUnicode(result.emplaceSlice(2 * src.count), src))
    }

    return result
}

// Returns the UTF-16 conversion of `src` followed by a zero unit, which `count` includes.
func toZeroTerminated(src: string)->Array!{u16}
{
    var result: #returntype
    #[Swag.Trusted("The conversion writes the units that it counts, and the others leave the array before anything reads them")]
    {
        let units   = result.emplaceSlice(2 * src.count + 1)
        let written = fromUtf8(units, src)
        units[written] = 0
        result.truncate(written + 1)
    }

    return result
}

// Returns the number of UTF-16 units before the first zero, bounded by the slice.
//
// The result is `buf.count` when the slice contains no terminator. The function never
// reads outside `buf`; prefer it whenever the storage extent is known.
func lengthUntilZero(buf: [..] const u16)->u64
{
    const VectorCount = #sizeof(Math.Simd.U16x8) / #sizeof(u16)
    let zero   = Math.Simd.splat(0_u16)
    let count  = buf.count
    var offset = 0_u64

    while count - offset >= VectorCount
    {
        let mask = Math.Simd.bitmask(Slice.loadAt!{Math.Simd.U16x8}(buf, offset) == zero)
        if mask
        {
            return offset + Math.trailingZeros(mask)
        }

        offset += VectorCount
    }

    while offset < count
    {
        if buf[offset] == 0
        {
            return offset
        }

        offset += 1
    }

    return count
}

// Returns the number of UTF-16 units before the first zero in unbounded native storage.
//
// `buf` must either be `null` or point to a zero-terminated sequence. Use
// [[Core.Utf16.lengthUntilZero]] when the storage extent is known so a missing terminator
// remains bounded.
#[Swag.NeedsTrust("The text must end with a zero")]
func lengthZeroTerminated(buf: maybe [*] const u16)->u64
{
    if buf == null
    {
        return 0
    }

    #[Swag.Trusted("The caller gives a sequence that a zero ends, so each unit up to this zero is there")]
    {
        var count = 0_u64
        while buf[count]
        {
            count += 1
        }

        return count
    }
}
