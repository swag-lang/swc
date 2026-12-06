// @LICENCE: BSD-3-Clause
// @ORIGIN: Go standard library, https://github.com/golang/go
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /bin/THIRDPARTY.md#go-standard-library

#global public
#global namespace Utf8

using Math

// The replacement character U+FFFD, which decoding returns for an invalid sequence.
const RuneError = 0xFFFD_rune

// The highest Unicode code point, U+10FFFF.
const MaxRune = 0x10FFFF_rune

// The first code point of the UTF-16 surrogate range, which UTF-8 cannot encode.
const SurrogateMin = 0xD800_rune

// The last code point of the UTF-16 surrogate range, which UTF-8 cannot encode.
const SurrogateMax = 0xDFFF_rune

private
{
    const MaskX = 0b00111111_u8
    const Mask2 = 0b00011111_u8
    const Mask3 = 0b00001111_u8
    const Mask4 = 0b00000111_u8

    // The default lowest and highest continuation byte.
    const LoCB = 0b10000000_u8
    const HiCB = 0b10111111_u8

    // The names of these constants are chosen to give nice alignment in the table below. The
    // first nibble is an index into AcceptRanges, or F for the special one-byte cases. The second
    // nibble is the rune length, or the status for the special one-byte cases.
    const XX = 0xF1     // invalid: size 1
    const AS = 0xF0     // ASCII: size 1
    const S1 = 0x02     // accept 0, size 2
    const S2 = 0x13     // accept 1, size 3
    const S3 = 0x03     // accept 0, size 3
    const S4 = 0x23     // accept 2, size 3
    const S5 = 0x34     // accept 3, size 4
    const S6 = 0x04     // accept 0, size 4
    const S7 = 0x44     // accept 4, size 4

    // Information about the first byte of a UTF-8 sequence.
    const First: [256] u8 = [
        //   1   2   3   4   5   6   7   8   9   A   B   C   D   E   F
        AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS,
        // 0x00-0x0F
        AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS,
        // 0x10-0x1F
        AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS,
        // 0x20-0x2F
        AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS,
        // 0x30-0x3F
        AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS,
        // 0x40-0x4F
        AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS,
        // 0x50-0x5F
        AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS,
        // 0x60-0x6F
        AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS, AS,
        // 0x70-0x7F
        //   1   2   3   4   5   6   7   8   9   A   B   C   D   E   F
        XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX,
        // 0x80-0x8F
        XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX,
        // 0x90-0x9F
        XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX,
        // 0xA0-0xAF
        XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX,
        // 0xB0-0xBF
        XX, XX, S1, S1, S1, S1, S1, S1, S1, S1, S1, S1, S1, S1, S1, S1,
        // 0xC0-0xCF
        S1, S1, S1, S1, S1, S1, S1, S1, S1, S1, S1, S1, S1, S1, S1, S1,
        // 0xD0-0xDF
        S2, S3, S3, S3, S3, S3, S3, S3, S3, S3, S3, S3, S3, S4, S3, S3,
        // 0xE0-0xEF
        S5, S6, S6, S6, S7, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX, XX]

    // The valid range of the second byte of a sequence, which depends on its first byte.
    struct AcceptRange
    {
        lo: u8     // Lowest valid second byte.
        hi: u8     // Highest valid second byte.
    }

    const AcceptRanges: [?] AcceptRange = [
        AcceptRange{LoCB, HiCB},
        AcceptRange{0xA0, HiCB},
        AcceptRange{LoCB, 0x9F},
        AcceptRange{0x90, HiCB},
        AcceptRange{LoCB, 0x8F}]
}

// Searches for one byte, which is what every scanner over text asks for.
//
// It is separate from the general form because the general one splats four vectors and tests a
// slice per byte of the tail: on the short runs a parser reads — a word, an attribute value — that
// preparation costs more than the search itself.
private func indexOfByte(src: [*] const u8, length: u64, what: u8)->u64
{
    const VectorSize = #sizeof(Simd.U8x16)

    var offset = 0_u64
    if length >= VectorSize
    {
        let needle = Simd.splat(what)
        while length - offset >= VectorSize
        {
            let mask = Simd.bitmask(Simd.load(src + offset) == needle)
            if mask
            {
                return offset + Math.trailingZeros(mask)
            }

            offset += VectorSize
        }
    }

    while offset < length
    {
        if src[offset] == what
        {
            return offset
        }

        offset += 1
    }

    return Swag.U64.Max
}

private func indexOfAnyAscii(src: [*] const u8, length: u64, what: [..] const u8)->u64
{
    // The two-needle case has no other caller, so keep its vector scan with this dispatch.
    #[Swag.Inline]
    func indexOfEitherByte(src: [*] const u8, length: u64, first, second: u8)->u64
    {
        const VectorSize = #sizeof(Simd.U8x16)

        var offset = 0_u64
        if length >= VectorSize
        {
            let needle0 = Simd.splat(first)
            let needle1 = Simd.splat(second)
            while length - offset >= VectorSize
            {
                let values = Simd.load(src + offset)
                let mask   = Simd.bitmask(values == needle0) | Simd.bitmask(values == needle1)
                if mask
                {
                    return offset + Math.trailingZeros(mask)
                }

                offset += VectorSize
            }
        }

        while offset < length
        {
            if src[offset] == first or src[offset] == second
            {
                return offset
            }

            offset += 1
        }

        return Swag.U64.Max
    }

    const VectorSize = #sizeof(Simd.U8x16)
    let count = what.count
    if count == 1
    {
        return indexOfByte(src, length, what[0])
    }

    if count == 2
    {
        return indexOfEitherByte(src, length, what[0], what[1])
    }

    let needle0 = Simd.splat(what[0])
    let needle1 = Simd.splat(what[1])
    let needle2 = count > 2 ? Simd.splat(what[2]) : needle1
    let needle3 = count > 3 ? Simd.splat(what[3]) : needle1

    var offset = 0_u64
    while length - offset >= VectorSize
    {
        let values = Simd.load(src + offset)
        var mask   = Simd.bitmask(values == needle0) | Simd.bitmask(values == needle1)
        if count > 2
        {
            mask |= Simd.bitmask(values == needle2)
        }

        if count > 3
        {
            mask |= Simd.bitmask(values == needle3)
        }

        if mask
        {
            return offset + Math.trailingZeros(mask)
        }

        offset += VectorSize
    }

    while offset < length
    {
        if Slice.contains(what, src[offset])
        {
            return offset
        }

        offset += 1
    }

    return Swag.U64.Max
}

private func lastIndexOfAnyAscii(src: [*] const u8, length: u64, what: [..] const u8)->u64
{
    const VectorSize = #sizeof(Simd.U8x16)
    let count   = what.count
    let needle0 = Simd.splat(what[0])
    let needle1 = count > 1 ? Simd.splat(what[1]) : needle0
    let needle2 = count > 2 ? Simd.splat(what[2]) : needle0
    let needle3 = count > 3 ? Simd.splat(what[3]) : needle0

    var offset = length
    while offset >= VectorSize
    {
        offset -= VectorSize
        let values = Simd.load(src + offset)
        var mask   = Simd.bitmask(values == needle0)
        if count > 1
        {
            mask |= Simd.bitmask(values == needle1)
        }

        if count > 2
        {
            mask |= Simd.bitmask(values == needle2)
        }

        if count > 3
        {
            mask |= Simd.bitmask(values == needle3)
        }

        if mask
        {
            return offset + 31 - Math.leadingZeros(mask)
        }
    }

    while offset
    {
        offset -= 1
        if Slice.contains(what, src[offset])
        {
            return offset
        }
    }

    return Swag.U64.Max
}

// Decodes the last rune of `buffer` and returns it with the number of bytes it occupies.
//
// An invalid or truncated trailing sequence returns `RuneError` with `eat` 1, and an empty
// `buffer` returns `RuneError` with `eat` 0.
func decodeLastRune(buffer: [..] const u8)->{ c: rune, eat: u32 }
{
    var result: #returntype

    let countof = buffer.count
    if not countof
    {
        result.c = RuneError
        return result
    }

    let dataof = buffer.buffer
    var ptr    = dataof + (countof - 1)

    // Ascii
    var c = cast(rune, deref ptr)
    if c & 0x80 == 0
    {
        result.c   = c
        result.eat = 1
        return result
    }

    var eat = 1_u32
    for
    {
        c = deref ptr
        if c >> 6 != 2
        {
            break
        }

        if ptr == dataof
        {
            result.c   = RuneError
            result.eat = 1
            return result
        }

        ptr -= 1
        eat += 1
        if eat > 4
        {
            result.c   = RuneError
            result.eat = 1
            return result
        }
    }

    result = decodeRune(Swag.makeSlice(ptr, cast(u64, eat)))
    if result.eat != eat
    {
        result.c   = RuneError
        result.eat = 1
    }

    return result
}

// Decodes the first rune of `buffer` and returns it with the number of bytes it occupies.
//
// An invalid or truncated sequence returns `RuneError` with `eat` 1, and an empty `buffer`
// returns `RuneError` with `eat` 0.
func decodeRune(buffer: [..] const u8)->{ c: rune, eat: u32 }
{
    var result: #returntype

    let countof = buffer.count
    if countof == 0
    {
        result.c = RuneError
        return result
    }

    let dataof = buffer.buffer
    let p0     = cast(rune, deref dataof)
    if (p0 & 0x80) == 0
    {
        result.c   = p0
        result.eat = 1
        return result
    }

    let x = First[cast(u8, p0)]

    // Invalid first byte
    if x == XX
    {
        result.c   = RuneError
        result.eat = 1
        return result
    }

    // Be sure input buffer is large enough to hold the requested
    // encoded size
    let sz = x & 7
    if countof < sz
    {
        result.c   = RuneError
        result.eat = 1
        return result
    }

    let accept = AcceptRanges[x >> 4]

    // Length == 2
    let b1 = dataof[1]
    if not (accept.lo <= b1 and b1 <= accept.hi)
    {
        result.c   = RuneError
        result.eat = 1
        return result
    }

    if sz <= 2
    {
        result.c   = (p0 & Mask2) << 6 | (b1 & MaskX)
        result.eat = 2
        return result
    }

    // Length == 3
    let b2 = dataof[2]
    if not (LoCB <= b2 and b2 <= HiCB)
    {
        result.c   = RuneError
        result.eat = 1
        return result
    }

    if sz <= 3
    {
        result.c   = (p0 & Mask3) << 12 | cast(rune, (b1 & MaskX)) << 6 | (b2 & MaskX)
        result.eat = 3
        return result
    }

    // Length == 4
    let b3 = dataof[3]
    if not (LoCB <= b3 and b3 <= HiCB)
    {
        result.c   = RuneError
        result.eat = 1
        return result
    }

    result.c = (p0 & Mask4) << 18 |
               cast(rune, (b1 & MaskX)) << 12 |
               cast(rune, (b2 & MaskX)) << 6 |
               (b3 & MaskX)
    result.eat = 4
    return result
}

// Decodes the next rune when the entire input has already passed UTF-8 validation.
#[Swag.Inline]
internal func decodeValidRune(input: [*] const u8)->{ c: u32, eat: u32 }
{
    let first = cast(u32, input[0])
    if first < 0x80
    {
        return {c: first, eat: 1}
    }

    let second = cast(u32, input[1] & MaskX)
    if first < 0xE0
    {
        return {c: (((first & Mask2) << 6) | second), eat: 2}
    }

    let third = cast(u32, input[2] & MaskX)
    if first < 0xF0
    {
        return {c: (((first & Mask3) << 12) | (second << 6) | third), eat: 3}
    }

    let fourth = cast(u32, input[3] & MaskX)
    return {c: (((first & Mask4) << 18) | (second << 12) | (third << 6) | fourth), eat: 4}
}

// Encodes `src` as UTF-8 into `dest` and returns the number of bytes written.
//
// `dest` must hold at least 4 bytes. A rune UTF-8 cannot encode, a surrogate or a value above
// `MaxRune`, is written as `RuneError`.
func encodeRune(dest: [..] u8, src: rune)->u32
{
    Swag.assert(dest.count >= 4, "destination buffer is too small")

    switch
    {
    case 0 <= src and src <= 0x7F:
        dest[0] = cast(u8, src)
        return 1

    case 0x80 <= src and src <= 0x07FF:
        dest[0] = cast(u8, (((src >> 6) & 0x1F) | 0xC0))
        dest[1] = cast(u8, (((src >> 0) & 0x3F) | 0x80))
        return 2

    case not isValidRune(src):
        dest[0] = cast(u8, (((RuneError >> 12) & 0x0F) | 0xE0))
        dest[1] = cast(u8, (((RuneError >> 6) & 0x3F) | 0x80))
        dest[2] = cast(u8, (((RuneError >> 0) & 0x3F) | 0x80))
        return 3

    case src <= 0xFFFF:
        dest[0] = cast(u8, (((src >> 12) & 0x0F) | 0xE0))
        dest[1] = cast(u8, (((src >> 6) & 0x3F) | 0x80))
        dest[2] = cast(u8, (((src >> 0) & 0x3F) | 0x80))
        return 3

    default:
        dest[0] = cast(u8, (((src >> 18) & 0x07) | 0xF0))
        dest[1] = cast(u8, (((src >> 12) & 0x3F) | 0x80))
        dest[2] = cast(u8, (((src >> 6) & 0x3F) | 0x80))
        dest[3] = cast(u8, (((src >> 0) & 0x3F) | 0x80))
        return 4
    }
}

// Encodes the runes of `src` as UTF-8 into `dest` and returns the number of bytes written.
//
// Size `dest` for the worst case of 4 bytes per rune. A rune UTF-8 cannot encode is written as
// `RuneError`.
func fromUnicode(dest: [..] u8, src: [..] const rune)->u64
    => encodeUnicode!{false}(dest, src)

#[Swag.Inline]
private func loadUnicodeBlock!{Swapped: bool}(source: [*] const s32)->Simd.S32x4
{
    const SwapBytes = cast(Simd.U8x16, [3_u8, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12])
    let loaded = Simd.load(source)
    return Swapped ? cast #bit(Simd.S32x4, Simd.shuffle(cast #bit(Simd.U8x16, loaded), SwapBytes)) : loaded
}

private func encodeUnicode!{Swapped: bool}(dest: [..] u8, src: [..] const rune)->u64
{
    const ContinuationsToLow = cast(Simd.U8x16, [4_u8, 5, 6, 7, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])
    const ThreeByteLead      = cast(Simd.U8x16, [0_u8, 128, 128, 1, 128, 128, 2, 128, 128, 3, 128, 128, 128, 128, 128, 128])
    const ThreeByteMiddle    = cast(Simd.U8x16, [128_u8, 4, 128, 128, 5, 128, 128, 6, 128, 128, 7, 128, 128, 128, 128, 128])
    const ThreeByteLast      = cast(Simd.U8x16, [128_u8, 128, 0, 128, 128, 1, 128, 128, 2, 128, 128, 3, 128, 128, 128, 128])
    const LastFourBytesToLow = cast(Simd.U8x16, [8_u8, 9, 10, 11, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])

    const FourByteLead         = cast(Simd.U8x16, [0_u8, 128, 128, 128, 1, 128, 128, 128, 2, 128, 128, 128, 3, 128, 128, 128])
    const FourByteContinuation = cast(Simd.U8x16, [128_u8, 4, 128, 128, 128, 5, 128, 128, 128, 6, 128, 128, 128, 7, 128, 128])
    const FourByteMiddle       = cast(Simd.U8x16, [128_u8, 128, 0, 128, 128, 128, 1, 128, 128, 128, 2, 128, 128, 128, 3, 128])
    const FourByteLast         = cast(Simd.U8x16, [128_u8, 128, 128, 4, 128, 128, 128, 5, 128, 128, 128, 6, 128, 128, 128, 7])

    var srcPtr     = cast([*] const s32, src.buffer)
    var destPtr    = dest.buffer
    var srcLength  = src.count
    var destLength = dest.count
    var total      = 0_u64

    while srcLength
    {
        // Encode four runes together when they all need the same byte width.
        if srcLength >= 4
        {
            let values = loadUnicodeBlock!{Swapped}(srcPtr)

            if destLength >= 4 and
               Simd.allTrue(cast #bit(Simd.U32x4,
                                      ((values >= Simd.splat(0_s32)) & (values < Simd.splat(0x80_s32)))))
            {
                if srcLength >= 16 and destLength >= 16
                {
                    let second = loadUnicodeBlock!{Swapped}(srcPtr + 4)
                    let third  = loadUnicodeBlock!{Swapped}(srcPtr + 8)
                    let fourth = loadUnicodeBlock!{Swapped}(srcPtr + 12)
                    let more   = cast #bit(Simd.U32x4, second | third | fourth)
                    if Simd.allTrue(more < Simd.splat(0x80_u32))
                    {
                        let low  = cast #bit(Simd.S16x8, Simd.packUnsigned(values, second))
                        let high = cast #bit(Simd.S16x8, Simd.packUnsigned(third, fourth))
                        Simd.store(destPtr, Simd.packUnsigned(low, high))
                        srcPtr, destPtr, total += 16
                        srcLength, destLength  -= 16
                        continue
                    }
                }

                let words = cast #bit(Simd.S16x8, Simd.packUnsigned(values, values))
                let bytes = Simd.packUnsigned(words, words)
                Simd.storeLow4(destPtr, bytes)
                srcPtr                += 4
                destPtr, total        += 4
                srcLength, destLength -= 4
                continue
            }

            if destLength >= 8 and
               Simd.allTrue(cast #bit(Simd.U32x4,
                                      ((values >= Simd.splat(0x80_s32)) & (values < Simd.splat(0x800_s32)))))
            {
                let lead         = (values >> 6) | Simd.splat(0xC0_s32)
                let continuation = (values & Simd.splat(0x3F_s32)) | Simd.splat(0x80_s32)
                let words        = cast #bit(Simd.S16x8, Simd.packUnsigned(lead, continuation))
                let bytes        = Simd.packUnsigned(words, words)
                let high         = Simd.shuffle(bytes, ContinuationsToLow)
                Simd.storeLow8(destPtr, Simd.interleaveLow(bytes, high))
                srcPtr         += 4
                destPtr, total += 8
                srcLength      -= 4
                destLength     -= 8
                continue
            }

            // Three-byte sequences exclude the surrogate range.
            if destLength >= 12 and
               Simd.allTrue(cast #bit(Simd.U32x4,
                                      ((values >= Simd.splat(0x800_s32)) &
                                       ((values < Simd.splat(0xD800_s32)) |
                                        ((values >= Simd.splat(0xE000_s32)) &
                                         (values <= Simd.splat(0xFFFF_s32)))))))
            {
                let lead         = (values >> 12) | Simd.splat(0xE0_s32)
                let middle       = ((values >> 6) & Simd.splat(0x3F_s32)) | Simd.splat(0x80_s32)
                let last         = (values & Simd.splat(0x3F_s32)) | Simd.splat(0x80_s32)
                let leadMiddle16 = cast #bit(Simd.S16x8, Simd.packUnsigned(lead, middle))
                let last16       = cast #bit(Simd.S16x8, Simd.packUnsigned(last, last))
                let leadMiddle   = Simd.packUnsigned(leadMiddle16, leadMiddle16)
                let lastBytes    = Simd.packUnsigned(last16, last16)
                let bytes        = Simd.shuffle(leadMiddle, ThreeByteLead) |
                                   Simd.shuffle(leadMiddle, ThreeByteMiddle) |
                                   Simd.shuffle(lastBytes, ThreeByteLast)
                Simd.storeLow8(destPtr, bytes)
                Simd.storeLow4(destPtr + 8, Simd.shuffle(bytes, LastFourBytesToLow))
                srcPtr         += 4
                destPtr, total += 12
                srcLength      -= 4
                destLength     -= 12
                continue
            }

            if destLength >= 16 and
               Simd.allTrue(cast #bit(Simd.U32x4,
                                      ((values >= Simd.splat(0x10000_s32)) &
                                       (values <= Simd.splat(cast(s32, MaxRune))))))
            {
                let lead         = (values >> 18) | Simd.splat(0xF0_s32)
                let continuation = ((values >> 12) & Simd.splat(0x3F_s32)) | Simd.splat(0x80_s32)
                let middle       = ((values >> 6) & Simd.splat(0x3F_s32)) | Simd.splat(0x80_s32)
                let last         = (values & Simd.splat(0x3F_s32)) | Simd.splat(0x80_s32)
                let leadMiddle16 = cast #bit(Simd.S16x8, Simd.packUnsigned(lead, continuation))
                let middleLast16 = cast #bit(Simd.S16x8, Simd.packUnsigned(middle, last))
                let leadMiddle   = Simd.packUnsigned(leadMiddle16, leadMiddle16)
                let middleLast   = Simd.packUnsigned(middleLast16, middleLast16)
                let bytes        = Simd.shuffle(leadMiddle, FourByteLead) |
                                   Simd.shuffle(leadMiddle, FourByteContinuation) |
                                   Simd.shuffle(middleLast, FourByteMiddle) |
                                   Simd.shuffle(middleLast, FourByteLast)
                Simd.store(destPtr, bytes)
                srcPtr         += 4
                destPtr, total += 16
                srcLength      -= 4
                destLength     -= 16
                continue
            }
        }

        // Mixed widths, invalid runes, and short tails use the scalar encoder.
        Swag.assert(destLength >= 4, "destination buffer is too small")
        let loaded = cast #bit(u32, deref srcPtr)
        let scalar = Swapped ? Math.byteSwap(loaded) : loaded
        let cpt    = encodeRune(Swag.makeSlice(destPtr, destLength), cast #bit(rune, scalar))
        srcPtr     += 1
        srcLength  -= 1
        destPtr    += cpt
        destLength -= cpt
        total      += cpt
    }

    return total
}

// Returns a new [[Core.String]] holding the UTF-8 encoding of the runes of `src`.
func fromUnicode(src: [..] const rune)->String
{
    var result: #returntype
    appendUnicode!{false}(ref result, src)
    return result
}

internal func appendUnicode!{Swapped: bool}(result: *String, src: [..] const rune)
{
    // Four bytes per rune in the worst case, and one more for the terminator.
    let capacity = 4 * src.count
    result.grow(result.length + capacity + 1)
    let target = result.storage() + result.length
    let count  = encodeUnicode!{Swapped}(Swag.makeSlice(target, capacity), src)
    result.length += count
    target[count] = 0
}

// Converts the UTF-16 units of `src` to UTF-8 in `dest` and returns the number of bytes written.
//
// Size `dest` for the worst case of 4 bytes per unit. An unpaired surrogate is written as
// `RuneError`.
func fromUtf16(dest: [..] u8, src: [..] const u16)->u64
    => encodeUtf16!{false}(dest, src)

// Encodes a scalar prefix, finishing a surrogate pair that crosses the requested end.
#[Swag.Inline]
private func encodeUtf16Prefix(dest: [..] u8, src: [..] const u16, count: u64)->{ consumed: u64, written: u64 }
{
    var result: #returntype
    while result.consumed < count
    {
        let unit = src[result.consumed]
        if unit < 0x80
        {
            dest[result.written] = cast(u8, unit)
            result.written       += 1
            result.consumed      += 1
            continue
        }

        let {c, eat} = Utf16.decodeRune(src[result.consumed to])
        result.written  += encodeRune(dest[result.written to], c)
        result.consumed += eat
    }

    return result
}

#[Swag.Inline]
private func decodeUtf16Unit!{Swapped: bool}(src: [..] const u16)->{ c: rune, eat: u32 }
{
    #static if Swapped
    {
        let first         = Math.byteSwap(src[0])
        let second        = src.count > 1 ? Math.byteSwap(src[1]) : 0_u16
        let pair: [2] u16 = [first, second]
        return Utf16.decodeRune(Swag.makeSlice(ref pair[0], Math.min(src.count, 2_u64)))
    }
    else
    {
        return Utf16.decodeRune(src)
    }
}

private func encodeUtf16!{Swapped: bool}(dest: [..] u8, src: [..] const u16)->u64
{
    const SwapBytes           = cast(Simd.U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
    const ContinuationsToLow  = cast(Simd.U8x16, [8_u8, 9, 10, 11, 12, 13, 14, 15, 128, 128, 128, 128, 128, 128, 128, 128])
    const ThreeByteLeadLow    = cast(Simd.U8x16, [0_u8, 128, 128, 1, 128, 128, 2, 128, 128, 3, 128, 128, 128, 128, 128, 128])
    const ThreeByteMiddleLow  = cast(Simd.U8x16, [128_u8, 8, 128, 128, 9, 128, 128, 10, 128, 128, 11, 128, 128, 128, 128, 128])
    const ThreeByteLastLow    = cast(Simd.U8x16, [128_u8, 128, 0, 128, 128, 1, 128, 128, 2, 128, 128, 3, 128, 128, 128, 128])
    const ThreeByteLeadHigh   = cast(Simd.U8x16, [4_u8, 128, 128, 5, 128, 128, 6, 128, 128, 7, 128, 128, 128, 128, 128, 128])
    const ThreeByteMiddleHigh = cast(Simd.U8x16, [128_u8, 12, 128, 128, 13, 128, 128, 14, 128, 128, 15, 128, 128, 128, 128, 128])
    const ThreeByteLastHigh   = cast(Simd.U8x16, [128_u8, 128, 4, 128, 128, 5, 128, 128, 6, 128, 128, 7, 128, 128, 128, 128])

    const HighSurrogatesToLow = cast(Simd.U8x16, [0_u8, 1, 4, 5, 8, 9, 12, 13, 128, 128, 128, 128, 128, 128, 128, 128])
    const LowSurrogatesToLow  = cast(Simd.U8x16, [2_u8, 3, 6, 7, 10, 11, 14, 15, 128, 128, 128, 128, 128, 128, 128, 128])

    const FourByteLead         = cast(Simd.U8x16, [0_u8, 128, 128, 128, 1, 128, 128, 128, 2, 128, 128, 128, 3, 128, 128, 128])
    const FourByteContinuation = cast(Simd.U8x16, [128_u8, 4, 128, 128, 128, 5, 128, 128, 128, 6, 128, 128, 128, 7, 128, 128])
    const FourByteMiddle       = cast(Simd.U8x16, [128_u8, 128, 0, 128, 128, 128, 1, 128, 128, 128, 2, 128, 128, 128, 3, 128])
    const FourByteLast         = cast(Simd.U8x16, [128_u8, 128, 128, 4, 128, 128, 128, 5, 128, 128, 128, 6, 128, 128, 128, 7])
    const LastFourBytesToLow   = cast(Simd.U8x16, [8_u8, 9, 10, 11, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])

    const VectorSize = #sizeof(Simd.U16x8) / #sizeof(u16)
    var count      = 0_u64
    var srcPtr     = src.buffer
    var destPtr    = dest.buffer
    var srcLength  = src.count
    var destLength = dest.count

    while srcLength
    {
        if srcLength >= VectorSize
        {
            let loaded = Simd.load(srcPtr)
            let values = Swapped ? cast #bit(Simd.U16x8, Simd.shuffle(cast #bit(Simd.U8x16, loaded), SwapBytes)) : loaded

            if destLength >= VectorSize and Simd.allTrue(values < Simd.splat(0x80_u16))
            {
                let signed = cast #bit(Simd.S16x8, values)
                if srcLength >= 2 * VectorSize and destLength >= 2 * VectorSize
                {
                    let next  = Simd.load(srcPtr + VectorSize)
                    let other = Swapped ? cast #bit(Simd.U16x8, Simd.shuffle(cast #bit(Simd.U8x16, next), SwapBytes)) : next
                    if Simd.allTrue(other < Simd.splat(0x80_u16))
                    {
                        Simd.store(destPtr, Simd.packUnsigned(signed, cast #bit(Simd.S16x8, other)))
                        srcPtr, destPtr, count += 2 * VectorSize
                        srcLength, destLength  -= 2 * VectorSize
                        continue
                    }
                }

                Simd.storeLow8(destPtr, Simd.packUnsigned(signed, signed))
                srcPtr, destPtr       += VectorSize
                count += VectorSize
                srcLength, destLength -= VectorSize
                continue
            }

            if destLength >= 2 * VectorSize and
               Simd.allTrue((values >= Simd.splat(0x80_u16)) &
                            (values < Simd.splat(0x800_u16)))
            {
                let lead         = cast #bit(Simd.S16x8, ((values >> 6) | Simd.splat(0xC0_u16)))
                let continuation = cast #bit(Simd.S16x8, ((values & Simd.splat(0x3F_u16)) | Simd.splat(0x80_u16)))
                let bytes        = Simd.packUnsigned(lead, continuation)
                let high         = Simd.shuffle(bytes, ContinuationsToLow)
                Simd.store(destPtr, Simd.interleaveLow(bytes, high))
                srcPtr         += VectorSize
                destPtr, count += 2 * VectorSize
                srcLength      -= VectorSize
                destLength     -= 2 * VectorSize
                continue
            }

            if destLength >= 3 * VectorSize and
               Simd.allTrue((values >= Simd.splat(0x800_u16)) &
                            ((values < Simd.splat(0xD800_u16)) |
                             (values >= Simd.splat(0xE000_u16))))
            {
                let lead       = cast #bit(Simd.S16x8, ((values >> 12) | Simd.splat(0xE0_u16)))
                let middle     = cast #bit(Simd.S16x8, (((values >> 6) & Simd.splat(0x3F_u16)) | Simd.splat(0x80_u16)))
                let last       = cast #bit(Simd.S16x8, ((values & Simd.splat(0x3F_u16)) | Simd.splat(0x80_u16)))
                let leadMiddle = Simd.packUnsigned(lead, middle)
                let lastBytes  = Simd.packUnsigned(last, last)
                let lowBytes   = Simd.shuffle(leadMiddle, ThreeByteLeadLow) |
                                 Simd.shuffle(leadMiddle, ThreeByteMiddleLow) |
                                 Simd.shuffle(lastBytes, ThreeByteLastLow)
                let highBytes = Simd.shuffle(leadMiddle, ThreeByteLeadHigh) |
                                Simd.shuffle(leadMiddle, ThreeByteMiddleHigh) |
                                Simd.shuffle(lastBytes, ThreeByteLastHigh)
                Simd.storeLow8(destPtr, lowBytes)
                Simd.storeLow4(destPtr + 8, Simd.shuffle(lowBytes, LastFourBytesToLow))
                Simd.storeLow8(destPtr + 12, highBytes)
                Simd.storeLow4(destPtr + 20, Simd.shuffle(highBytes, LastFourBytesToLow))
                srcPtr         += VectorSize
                destPtr, count += 3 * VectorSize
                srcLength      -= VectorSize
                destLength     -= 3 * VectorSize
                continue
            }

            if destLength >= 2 * VectorSize
            {
                let sourceBytes = cast #bit(Simd.U8x16, values)
                let high16      = cast #bit(Simd.U16x8, Simd.shuffle(sourceBytes, HighSurrogatesToLow))
                let low16       = cast #bit(Simd.U16x8, Simd.shuffle(sourceBytes, LowSurrogatesToLow))
                let high        = Simd.widenLow(high16)
                let low         = Simd.widenLow(low16)
                if Simd.allTrue((high >= Simd.splat(0xD800_u32)) &
                                (high < Simd.splat(0xDC00_u32)) &
                                (low >= Simd.splat(0xDC00_u32)) &
                                (low < Simd.splat(0xE000_u32)))
                {
                    let highPayload  = (high - Simd.splat(0xD800_u32)) << 10
                    let lowPayload   = low - Simd.splat(0xDC00_u32)
                    let runes        = Simd.splat(0x10000_u32) + highPayload + lowPayload
                    let signedRunes  = cast #bit(Simd.S32x4, runes)
                    let lead         = (signedRunes >> 18) | Simd.splat(0xF0_s32)
                    let continuation = ((signedRunes >> 12) & Simd.splat(0x3F_s32)) | Simd.splat(0x80_s32)
                    let middle       = ((signedRunes >> 6) & Simd.splat(0x3F_s32)) | Simd.splat(0x80_s32)
                    let last         = (signedRunes & Simd.splat(0x3F_s32)) | Simd.splat(0x80_s32)
                    let leadMiddle16 = cast #bit(Simd.S16x8, Simd.packUnsigned(lead, continuation))
                    let middleLast16 = cast #bit(Simd.S16x8, Simd.packUnsigned(middle, last))
                    let leadMiddle   = Simd.packUnsigned(leadMiddle16, leadMiddle16)
                    let middleLast   = Simd.packUnsigned(middleLast16, middleLast16)
                    let bytes        = Simd.shuffle(leadMiddle, FourByteLead) |
                                       Simd.shuffle(leadMiddle, FourByteContinuation) |
                                       Simd.shuffle(middleLast, FourByteMiddle) |
                                       Simd.shuffle(middleLast, FourByteLast)
                    Simd.store(destPtr, bytes)
                    srcPtr         += VectorSize
                    destPtr, count += 2 * VectorSize
                    srcLength      -= VectorSize
                    destLength     -= 2 * VectorSize
                    continue
                }
            }

            let available = Math.min(srcLength, VectorSize + 1)
            let target    = Swag.makeSlice(destPtr, destLength)
            var decoded: {consumed: u64, written: u64}
            #static if Swapped
            {
                // Reuse the swapped block after the vector-width checks fail. The next unit
                // lets the scalar decoder finish a pair whose first unit is in the last lane.
                var units: [VectorSize + 1] u16
                Simd.store(ref units[0], values)
                if available > VectorSize
                {
                    units[VectorSize] = Math.byteSwap(srcPtr[VectorSize])
                }

                decoded = encodeUtf16Prefix(target, units[until available], VectorSize)
            }
            else
            {
                decoded = encodeUtf16Prefix(target, Swag.makeSlice(srcPtr, available), VectorSize)
            }

            srcPtr         += decoded.consumed
            srcLength      -= decoded.consumed
            destPtr, count += decoded.written
            destLength     -= decoded.written
            continue
        }

        // Mixed widths, invalid pairs, and short tails use the scalar decoder.
        let {c, eat} = decodeUtf16Unit!{Swapped}(Swag.makeSlice(srcPtr, srcLength))

        Swag.assert(destLength >= 4, "destination buffer is too small")
        let eatDest = encodeRune(Swag.makeSlice(destPtr, destLength), c)
        destPtr, count += eatDest
        destLength     -= eatDest

        srcPtr    += eat
        srcLength -= eat
    }

    return count
}

// Returns a new [[Core.String]] holding the UTF-8 conversion of the UTF-16 units of `src`.
func fromUtf16(src: [..] const u16)->String
{
    var result: #returntype
    appendUtf16!{false}(ref result, src)
    return result
}

internal func appendUtf16!{Swapped: bool}(result: *String, src: [..] const u16)
{
    let capacity = 4 * src.count
    result.grow(result.length + capacity + 1)
    let target = result.storage() + result.length
    let count  = encodeUtf16!{Swapped}(Swag.makeSlice(target, capacity), src)
    result.length += count
    target[count] = 0
}

// Returns whether `c` is a Unicode scalar value, which UTF-8 can encode.
func isValidRune(c: rune)->bool => (0 <= c and c < SurrogateMin) or (SurrogateMax < c and c <= MaxRune)

// Returns the number of bytes that encode the first rune of `buffer`.
//
// Returns 1 for an empty `buffer` or an invalid sequence, so a scanner always advances.
func countBytesAt(buffer: [..] const u8)->u32
{
    let dataof  = buffer.buffer
    let countof = buffer.count
    if not countof
    {
        return 1
    }

    let p0 = cast(rune, deref dataof)
    if (p0 & 0x80) == 0
    {
        return 1
    }

    // Invalid first byte
    let x = First[cast(u8, p0)]
    if x == XX
    {
        return 1
    }

    // Be sure input buffer is large enough to hold the requested
    // encoded size
    let sz = x & 7
    if countof < sz
    {
        return 1
    }

    let accept = AcceptRanges[x >> 4]

    let b1 = dataof[1]
    if not (accept.lo <= b1 and b1 <= accept.hi)
    {
        return 1
    }

    if sz <= 2
    {
        return 2
    }

    let b2 = dataof[2]
    if not (LoCB <= b2 and b2 <= HiCB)
    {
        return 1
    }

    if sz <= 3
    {
        return 3
    }

    let b3 = dataof[3]
    if not (LoCB <= b3 and b3 <= HiCB)
    {
        return 1
    }

    return 4
}

// Returns the byte offset of the rune at index `charIndex` in `buffer`.
//
// `success` is false when `buffer` holds `charIndex` runes or fewer.
func byteIndex(buffer: [..] const u8, charIndex: u64)->{ index: u64, success: bool }
{
    var result: #returntype

    var countof = buffer.count
    if not countof
    {
        return result
    }

    if not charIndex
    {
        result.success = true
        return result
    }

    var dataof = buffer.buffer

    var resultChar = 0_u64
    var resultByte = 0_u64
    while countof and resultChar != charIndex
    {
        if charIndex - resultChar >= #sizeof(Simd.U8x16) and
           countof >= #sizeof(Simd.U8x16) and
           not Simd.bitmask(Simd.load(dataof))
        {
            resultByte, resultChar += #sizeof(Simd.U8x16)
            dataof  += #sizeof(Simd.U8x16)
            countof -= #sizeof(Simd.U8x16)
            continue
        }

        let val = countBytesAt(Swag.makeSlice(dataof, countof))
        Swag.assert(val <= countof, "invalid utf8 character")
        resultByte += val
        resultChar += 1
        dataof     += val
        countof    -= val
    }

    result.index   = resultByte
    result.success = resultByte < buffer.count
    return result
}

// Returns the number of runes in `buffer`.
//
// Each byte of an invalid sequence counts as one rune, as decoding replaces it with `RuneError`.
func countRunes(buffer: [..] const u8)->u64
{
    var dataof  = buffer.buffer
    var countof = buffer.count

    var cpt = 0_u64
    while countof
    {
        if countof >= #sizeof(Simd.U8x16) and not Simd.bitmask(Simd.load(dataof))
        {
            cpt     += #sizeof(Simd.U8x16)
            dataof  += #sizeof(Simd.U8x16)
            countof -= #sizeof(Simd.U8x16)
            continue
        }

        let val = countBytesAt(Swag.makeSlice(dataof, countof))
        Swag.assert(val <= countof)
        cpt     += 1
        dataof  += val
        countof -= val
    }

    return cpt
}

// Returns the byte index of the first `what` at or after `startByteIndex`, or `Swag.U64.Max` when it is absent.
//
// `startByteIndex` must be in `0..=src.count`. The bound-check safety category checks this
// precondition; starting at `src.count` returns not found.
func indexOf(src: [..] const u8, what: rune, startByteIndex = 0_u64)->u64
{
    // The ASCII case is what a scanner asks for, and it is one comparison per byte rather than a
    // needle array built for the general one.
    if 0 <= what and what <= 0x7F
    {
        let length = src.count
        if startByteIndex >= length
        {
            Debug.safetyBoundCheck(startByteIndex == length, "index out of range")
            return Swag.U64.Max
        }

        let result = indexOfByte(src.buffer + startByteIndex, length - startByteIndex, cast(u8, what))
        return result == Swag.U64.Max ? result : startByteIndex + result
    }

    return indexOfAny(src, [what], startByteIndex)
}

private func matchUnicodeNoCaseAt(src: [..] const u8, start: u64, what: string)->{ found: bool, length: u64 }
{
    var result: #returntype
    if start > src.count
    {
        return result
    }

    var srcOffset  = start
    var whatOffset = 0_u64
    while whatOffset < what.count
    {
        if srcOffset >= src.count
        {
            return result
        }

        let {c: srcRune, eat: srcEat}   = decodeRune(src[srcOffset to])
        let {c: whatRune, eat: whatEat} = decodeRune(what[whatOffset to])
        if Core.Unicode.toLower(srcRune) != Core.Unicode.toLower(whatRune)
        {
            return result
        }

        srcOffset  += srcEat
        whatOffset += whatEat
    }

    result.found  = true
    result.length = srcOffset - start
    return result
}

// Returns the byte index of the first `what` at or after `startByteIndex`, or `Swag.U64.Max` when it is absent.
//
// `startByteIndex` must be in `0..=src.count`. The bound-check safety category checks this
// precondition; starting at `src.count` returns not found. `comparisonType` selects the case
// policy. An empty `what` is never found.
func indexOf(src: [..] const u8, what: string, startByteIndex = 0_u64, comparisonType = ComparisonType.Latin1)->u64
{
    func findSubsliceNoCase(src: [*] const u8, length: u64, what: [..] const u8)->u64
    {
        const VectorSize = #sizeof(Simd.U8x16)
        var needles: [2] u8
        needles[0] = what[0]
        needles[1] = what[0]
        var hasAlternate = false
        if Latin1.isLower(what[0])
        {
            needles[1]   = Latin1.toUpper(what[0])
            hasAlternate = true
        }
        else if Latin1.isUpper(what[0])
        {
            needles[1]   = Latin1.toLower(what[0])
            hasAlternate = true
        }

        let whatLength = what.count
        let lastStart  = length - whatLength
        let numStarts  = lastStart + 1
        let needle0    = Simd.splat(needles[0])
        let needle1    = Simd.splat(needles[1])
        var offset     = 0_u64
        while numStarts - offset >= VectorSize
        {
            let values = Simd.load(src + offset)
            var mask   = Simd.bitmask(values == needle0)
            if hasAlternate
            {
                mask |= Simd.bitmask(values == needle1)
            }

            while mask
            {
                let candidate = offset + Math.trailingZeros(mask)
                if compare(Swag.makeSlice(src + candidate, whatLength), what, .Latin1NoCase) == 0
                {
                    return candidate
                }

                mask &= mask - 1
            }

            offset += VectorSize
        }

        while offset <= lastStart
        {
            if compare(Swag.makeSlice(src + offset, whatLength), what, .Latin1NoCase) == 0
            {
                return offset
            }

            offset += 1
        }

        return Swag.U64.Max
    }

    let length = src.count
    if startByteIndex >= length
    {
        Debug.safetyBoundCheck(startByteIndex == length, "index out of range")
        return Swag.U64.Max
    }

    let countof = what.count
    if not countof
    {
        return Swag.U64.Max
    }

    if comparisonType != .UnicodeNoCase and countof > (length - startByteIndex)
    {
        return Swag.U64.Max
    }

    if comparisonType == .Latin1 or comparisonType == .Unicode
    {
        let result = Slice.findSubslice(src[startByteIndex to], what)
        return result == Swag.U64.Max ? result : startByteIndex + result
    }

    if comparisonType == .Latin1NoCase
    {
        let result = findSubsliceNoCase(src.buffer + startByteIndex, length - startByteIndex, what)
        return result == Swag.U64.Max ? result : startByteIndex + result
    }

    var idx = startByteIndex
    while idx < length
    {
        if matchUnicodeNoCaseAt(src, idx, what).found
        {
            return idx
        }

        let {eat: step} = decodeRune(src[idx to])
        idx += step
    }

    return Swag.U64.Max
}

// Returns the first match and the number of subject bytes it occupies. Unicode simple case
// mappings keep one rune per rune but can change UTF-8 width, so callers that slice or replace a
// match need this length in addition to its byte offset.
internal func indexOfMatch(src: [..] const u8, what: string, startByteIndex = 0_u64, comparisonType = ComparisonType.Latin1)->{ found: bool, index: u64, length: u64 }
{
    var result: #returntype
    if comparisonType != .UnicodeNoCase
    {
        let index = indexOf(src, what, startByteIndex, comparisonType)
        if index != Swag.U64.Max
        {
            result.found  = true
            result.index  = index
            result.length = what.count
        }

        return result
    }

    if not src.count
    {
        return result
    }

    if startByteIndex >= src.count
    {
        Debug.safetyBoundCheck(startByteIndex == src.count, "index out of range")
        return result
    }

    if not what.count
    {
        return result
    }

    var index = startByteIndex
    while index < src.count
    {
        let match = matchUnicodeNoCaseAt(src, index, what)
        if match.found
        {
            result.found  = true
            result.index  = index
            result.length = match.length
            return result
        }

        let {eat: step} = decodeRune(src[index to])
        index += step
    }

    return result
}

// Returns the index of the first byte at or after `startByteIndex` that is one of `what`, or `Swag.U64.Max` when there is none.
//
// `startByteIndex` must be in `0..=src.count`. The bound-check safety category checks this
// precondition; starting at `src.count` returns not found.
func indexOfAny(src: [..] const u8, what: [..] const u8, startByteIndex = 0_u64)->u64
{
    let length = src.count
    if startByteIndex >= length
    {
        Debug.safetyBoundCheck(startByteIndex == length, "index out of range")
        return Swag.U64.Max
    }

    let countof = what.count
    if not countof
    {
        return Swag.U64.Max
    }

    if countof <= 4
    {
        let result = indexOfAnyAscii(src.buffer + startByteIndex, length - startByteIndex, what)
        return result == Swag.U64.Max ? result : startByteIndex + result
    }

    var idx    = startByteIndex
    var scan   = src.buffer + startByteIndex
    var remain = length - startByteIndex
    while remain
    {
        if Slice.contains(what, deref scan)
        {
            return idx
        }

        scan, idx += 1
        remain    -= 1
    }

    return Swag.U64.Max
}

// Returns the byte index of the first rune at or after `startByteIndex` that is one of `what`, or `Swag.U64.Max` when there is none.
//
// `startByteIndex` must be in `0..=src.count`. The bound-check safety category checks this
// precondition; starting at `src.count` returns not found.
func indexOfAny(src: [..] const u8, what: [..] const rune, startByteIndex = 0_u64)->u64
{
    let length = src.count
    if startByteIndex >= length
    {
        Debug.safetyBoundCheck(startByteIndex == length, "index out of range")
        return Swag.U64.Max
    }

    let countof = what.count
    if not countof
    {
        return Swag.U64.Max
    }

    if countof <= 4
    {
        var ascii: [4] u8
        for value, index in what
        {
            if value < 0 or value > 0x7F
            {
                break
            }

            ascii[index] = cast(u8, value)
            if index + 1 == countof
            {
                let result = indexOfAnyAscii(src.buffer + startByteIndex, length - startByteIndex, ascii[until countof])
                return result == Swag.U64.Max ? result : startByteIndex + result
            }
        }
    }

    var idx    = startByteIndex
    var scan   = src.buffer + startByteIndex
    var remain = length - startByteIndex
    while remain
    {
        let res = decodeRune(Swag.makeSlice(scan, remain))
        if not res.eat
        {
            break
        }

        if Slice.contains(what, res.c)
        {
            return idx
        }

        scan, idx += res.eat
        remain    -= res.eat
    }

    return Swag.U64.Max
}

// Returns whether `src` contains the text `what`.
//
// An empty `what` is never found.
func contains(src: [..] const u8, what: string)->bool => indexOf(src, what) != Swag.U64.Max

// Returns whether `src` contains the rune `what`.
func contains(src: [..] const u8, what: rune)->bool => indexOf(src, what) != Swag.U64.Max

// Returns whether `src` contains the byte `what`.
func contains(src: [..] const u8, what: u8)->bool => Slice.contains(src, what)

// Returns whether `src` contains the byte sequence `what`.
//
// An empty `what` is always found.
func contains(src, what: [..] const u8)->bool => Slice.findSubslice(src, what) != Swag.U64.Max

// Returns the byte index of the last `what`, or `Swag.U64.Max` when it is absent.
func lastIndexOf(src: [..] const u8, what: rune)->u64 => lastIndexOfAny(src, [what])

// Returns the byte index of the last rune that is one of `what`, or `Swag.U64.Max` when there is none.
func lastIndexOfAny(src: [..] const u8, what: [..] const rune)->u64
{
    let length = src.count
    if not length
    {
        return Swag.U64.Max
    }

    let countof = what.count
    if not countof
    {
        return Swag.U64.Max
    }

    if countof <= 4
    {
        var ascii: [4] u8
        for value, index in what
        {
            if value < 0 or value > 0x7F
            {
                break
            }

            ascii[index] = cast(u8, value)
            if index + 1 == countof
            {
                return lastIndexOfAnyAscii(src.buffer, length, ascii[until countof])
            }
        }
    }

    var byteIdx = length
    for
    {
        let {c, eat} = decodeLastRune(src[until byteIdx])
        if eat == 0
        {
            return Swag.U64.Max
        }

        byteIdx -= eat
        if Slice.contains(what, c)
        {
            return byteIdx
        }
    }

    return Swag.U64.Max
}

// Returns the index of the last byte that is one of `what`, or `Swag.U64.Max` when there is none.
func lastIndexOfAny(src: [..] const u8, what: [..] const u8)->u64
{
    let length = src.count
    if not length
    {
        return Swag.U64.Max
    }

    if not what.count
    {
        return Swag.U64.Max
    }

    if what.count <= 4
    {
        return lastIndexOfAnyAscii(src.buffer, length, what)
    }

    var scan    = src.buffer + length
    var byteIdx = length
    while byteIdx
    {
        scan, byteIdx -= 1
        if Slice.contains(what, deref scan)
        {
            return byteIdx
        }
    }

    return Swag.U64.Max
}

// Returns the byte index of the last `what`, or `Swag.U64.Max` when it is absent.
//
// `comparisonType` selects the case policy. An empty `what` matches at the end of a non-empty
// `src`.
func lastIndexOf(src: [..] const u8, what: string, comparisonType = ComparisonType.Latin1)->u64
{
    func lastIndexOfSubslice(src: [*] const u8, length: u64, what: [..] const u8)->u64
    {
        let whatLength   = what.count
        let lastByte     = what[whatLength - 1 to]
        var searchLength = length
        while searchLength >= whatLength
        {
            let endIndex = lastIndexOfAnyAscii(src, searchLength, lastByte)
            if endIndex == Swag.U64.Max or endIndex + 1 < whatLength
            {
                return Swag.U64.Max
            }

            let startIndex = endIndex + 1 - whatLength
            if Memory.compare(src + startIndex, what.buffer, whatLength) == 0
            {
                return startIndex
            }

            searchLength = endIndex
        }

        return Swag.U64.Max
    }

    func findSubsliceNoCase(src: [*] const u8, length: u64, what: [..] const u8)->u64
    {
        const VectorSize = #sizeof(Simd.U8x16)
        var needles: [2] u8
        needles[0] = what[0]
        needles[1] = what[0]
        var hasAlternate = false
        if Latin1.isLower(what[0])
        {
            needles[1]   = Latin1.toUpper(what[0])
            hasAlternate = true
        }
        else if Latin1.isUpper(what[0])
        {
            needles[1]   = Latin1.toLower(what[0])
            hasAlternate = true
        }

        let whatLength = what.count
        let needle0    = Simd.splat(needles[0])
        let needle1    = Simd.splat(needles[1])
        var offset     = length - whatLength + 1
        while offset >= VectorSize
        {
            offset -= VectorSize
            let values = Simd.load(src + offset)
            var mask   = Simd.bitmask(values == needle0)
            if hasAlternate
            {
                mask |= Simd.bitmask(values == needle1)
            }

            while mask
            {
                let bit       = 31 - Math.leadingZeros(mask)
                let candidate = offset + bit
                if compare(Swag.makeSlice(src + candidate, whatLength), what, .Latin1NoCase) == 0
                {
                    return candidate
                }

                mask &= ~(1_u32 << bit)
            }
        }

        while offset
        {
            offset -= 1
            if compare(Swag.makeSlice(src + offset, whatLength), what, .Latin1NoCase) == 0
            {
                return offset
            }
        }

        return Swag.U64.Max
    }

    let length = src.count
    if not length
    {
        return Swag.U64.Max
    }

    let lengthStr = what.count
    if lengthStr > length
    {
        return Swag.U64.Max
    }

    if not lengthStr
    {
        return length
    }

    if comparisonType == .Latin1 or comparisonType == .Unicode
    {
        return lastIndexOfSubslice(src.buffer, length, what)
    }

    if comparisonType == .Latin1NoCase
    {
        return findSubsliceNoCase(src.buffer, length, what)
    }

    var idx    = length - lengthStr
    var dataof = src.buffer + idx
    for
    {
        if compare(Swag.makeSlice(dataof, lengthStr), what, comparisonType) == 0
        {
            return idx
        }

        if not idx
        {
            return Swag.U64.Max
        }

        idx, dataof -= 1
    }

    return Swag.U64.Max
}

// Returns whether `src` starts with `str` under the case policy `comparisonType`.
//
// An empty `src` returns false, even for an empty `str`.
func startsWith(src: maybe [..] const u8, str: string, comparisonType = ComparisonType.Latin1)->bool
{
    let length = src.count
    if not length
    {
        return false
    }

    if comparisonType == .UnicodeNoCase
    {
        return matchUnicodeNoCaseAt(unwrap src, 0, str).found
    }

    let countof = str.count
    if countof > length
    {
        return false
    }

    return compare(src![until countof], str, comparisonType) == 0
}

// Returns whether `src` ends with `str` under the case policy `comparisonType`.
//
// An empty `src` returns false, even for an empty `str`.
func endsWith(src: [..] const u8, str: string, comparisonType = ComparisonType.Latin1)->bool
{
    let length = src.count
    if not length
    {
        return false
    }

    if comparisonType == .UnicodeNoCase
    {
        var start = length
        var remainingRunes = countRunes(cast([..] const u8, str))
        while remainingRunes
        {
            if not start
            {
                return false
            }

            let {eat} = decodeLastRune(src[until start])
            start -= eat
            remainingRunes -= 1
        }

        return compare(src[start to], str, comparisonType) == 0
    }

    let countof = str.count
    if countof > length
    {
        return false
    }

    return compare(src[length - countof to], str, comparisonType) == 0
}

// Returns the first rune of `src`, or 0 when `src` is empty.
func firstRune(src: [..] const u8)->rune
{
    let countof = src.count
    if not countof
    {
        return 0
    }

    let dataof = src.buffer
    if Latin1.isAscii(dataof[0])
    {
        return cast(rune, dataof[0])
    }

    let {c, eat: _} = decodeRune(src)
    return c
}

// Returns the last rune of `src`, or 0 when `src` is empty.
func lastRune(src: [..] const u8)->rune
{
    let countof = src.count
    if not countof
    {
        return 0
    }

    let dataof = src.buffer
    if Latin1.isAscii(dataof[countof - 1])
    {
        return cast(rune, dataof[countof - 1])
    }

    let {c, eat: _} = decodeLastRune(src)
    return c
}

// Selects how two UTF-8 texts are compared.
enum ComparisonType
{
    Latin1            // Compares bytes exactly.
    Latin1NoCase      // Ignores ASCII and encoded Latin-1 case pairs; preserves other UTF-8 bytes.
    Unicode           // Compares bytes exactly, like `Latin1`.
    UnicodeNoCase     // Ignores case with Unicode simple case mapping.
}

// Compares UTF-8 buffers with the selected case policy, returning -1, 0 or 1.
//
// `.Latin1NoCase` folds only ASCII and Latin-1 case pairs, preserving all other encoded
// characters. Use `.UnicodeNoCase` for Unicode simple case mapping. No mode normalizes text.
func compare(src, dst: [..] const u8, comparisonType = ComparisonType.Latin1)->s32
{
    switch #complete comparisonType
    {
    case .Latin1:
        return Core.Latin1.compare(src, dst)     // bytes compare

    case .Latin1NoCase:
        return Core.Latin1.compare(src, dst, ignoreCase: true)

    case .Unicode:
        return Core.Latin1.compare(src, dst)     // bytes compare

    case .UnicodeNoCase:
        var length      = src.count
        var otherLength = dst.count
        var data        = src.buffer
        var otherData   = dst.buffer

        var c1, c2:     rune
        var eat1, eat2: u32
        for
        {
            {c: c1, eat: eat1} = decodeRune(Swag.makeSlice(data, length))
            {c: c2, eat: eat2} = decodeRune(Swag.makeSlice(otherData, otherLength))
            if eat1 == 0 or eat2 == 0
            {
                break
            }

            if c1 != c2
            {
                let result = cast(s32, Core.Unicode.toLower(c1)) - cast(s32, Core.Unicode.toLower(c2))
                if result != 0
                {
                    return Math.sign(result)
                }
            }

            length      -= eat1
            otherLength -= eat2
            data        += eat1
            otherData   += eat2
        }

        if not eat1 and eat2
        {
            return -1
        }

        if eat1 and not eat2
        {
            return 1
        }

        return 0
    }
}

// Runs `stmt` for each rune of `buffer`, in order.
//
// The block receives:
// - `c`, the decoded rune, `RuneError` for each byte of an invalid sequence;
// - `charIdx`, the zero-based rune index;
// - `byteIdx`, the byte offset of the rune in `buffer`.
#[Swag.Macro]
func visitRunes(buffer: [..] const u8, stmt: #code(c: rune, charIdx: u64, byteIdx: u64))
{
    var count      = buffer.count
    var curByteIdx = 0_u64
    var curCharIdx = 0_u64
    var scan       = buffer.buffer
    while count
    {
        let {c: curRune, eat} = decodeRune(Swag.makeSlice(scan, count))
        if eat == 0
        {
            break
        }

        scope(Inside)
        {
            #inject(stmt, c = curRune, charIdx = curCharIdx, byteIdx = curByteIdx, continue = break to Inside)
        }

        curCharIdx       += 1
        curByteIdx, scan += eat
        count            -= eat
    }
}

#[Swag.Inline]
private func utf8Splat!{V}(byte: u8)->V
{
    var zero: V
    return zero | byte
}

// Validates one vector and returns the continuation lanes expected in the next block.
#[Swag.Inline]
private func checkUtf8Block!{V}(bytes: [*] const u8, carry: u64, hasNextByte: bool)->u64
{
    const VectorSize = #sizeof(V)
    const ByteMask   = (1_u64 << VectorSize) - 1
    let block = cast([*] const V, bytes)[0]
    let high  = cast(u64, Swag.vecMask(block))
    if not high
    {
        return carry ? Swag.U64.Max : 0
    }

    let leadPrefix = cast(u64, Swag.vecMask(block >= utf8Splat!{V}(0xC0)))
    let leaders    = cast(u64, Swag.vecMask((block >= utf8Splat!{V}(0xC2)) & (block <= utf8Splat!{V}(0xF4))))
    let longer     = cast(u64, Swag.vecMask(block >= utf8Splat!{V}(0xE0)))
    let four       = cast(u64, Swag.vecMask(block >= utf8Splat!{V}(0xF0)))
    let required   = (leaders << 1) | (longer << 2) | (four << 3)

    // High bytes must be usable leaders or satisfy a continuation requirement.
    if leadPrefix != leaders or ((required | carry) & ByteMask) != (high ^ leaders)
    {
        return Swag.U64.Max
    }

    if longer != four
    {
        let overlong  = cast(u64, Swag.vecMask(block == utf8Splat!{V}(0xE0))) << 1
        let surrogate = cast(u64, Swag.vecMask(block == utf8Splat!{V}(0xED))) << 1
        if overlong or surrogate
        {
            let belowA0 = cast(u64, Swag.vecMask(block < utf8Splat!{V}(0xA0)))
            if ((overlong & belowA0) | (surrogate & ~belowA0)) & ByteMask
            {
                return Swag.U64.Max
            }
        }
    }

    if four
    {
        let overlong   = cast(u64, Swag.vecMask(block == utf8Splat!{V}(0xF0))) << 1
        let outOfRange = cast(u64, Swag.vecMask(block == utf8Splat!{V}(0xF4))) << 1
        if overlong or outOfRange
        {
            let below90 = cast(u64, Swag.vecMask(block < utf8Splat!{V}(0x90)))
            if ((overlong & below90) | (outOfRange & ~below90)) & ByteMask
            {
                return Swag.U64.Max
            }
        }
    }

    let next = required >> VectorSize
    if next and hasNextByte
    {
        let first  = bytes[VectorSize - 1]
        let second = bytes[VectorSize]
        if (first == 0xE0 and second < 0xA0) or
           (first == 0xED and second >= 0xA0) or
           (first == 0xF0 and second < 0x90) or
           (first == 0xF4 and second >= 0x90)
        {
            return Swag.U64.Max
        }
    }

    return next
}

// Returns the first invalid or incomplete rune's byte offset, or the full byte count.
internal func validPrefixLength(buffer: [..] const u8)->u64
{
    alias WideBlock = #simd [32] u8
    const AsciiBatchSize = 4 * #sizeof(WideBlock)
    var p         = buffer.buffer
    var remaining = buffer.count
    while remaining >= AsciiBatchSize
    {
        let blocks = cast([*] const WideBlock, p)
        if Swag.vecMask(blocks[0] | blocks[1] | blocks[2] | blocks[3])
        {
            break
        }

        p         += AsciiBatchSize
        remaining -= AsciiBatchSize
    }

    var carry = 0_u64
    while remaining >= #sizeof(WideBlock)
    {
        let next = checkUtf8Block!{WideBlock}(p, carry, remaining > #sizeof(WideBlock))
        if next == Swag.U64.Max
        {
            break
        }

        carry     = next
        p         += #sizeof(WideBlock)
        remaining -= #sizeof(WideBlock)
    }

    while remaining >= #sizeof(Simd.U8x16)
    {
        let next = checkUtf8Block!{Simd.U8x16}(p, carry, remaining > #sizeof(Simd.U8x16))
        if next == Swag.U64.Max
        {
            break
        }

        carry     = next
        p         += #sizeof(Simd.U8x16)
        remaining -= #sizeof(Simd.U8x16)
    }

    // Resume scalar validation at a rune boundary so errors report the precise leading byte.
    if carry
    {
        let origin = p
        p -= 1
        while deref p >= 0x80 and deref p < 0xC0
        {
            p -= 1
        }

        remaining += cast(u64, origin - p)
    }

    while remaining
    {
        let first = deref p
        if first < 0x80
        {
            p         += 1
            remaining -= 1
            continue
        }

        // Invalid first byte
        let x = First[first]
        if x == XX
        {
            return buffer.count - remaining
        }

        // Be sure input buffer is large enough to hold the requested
        // encoded size
        let sz = x & 7
        if remaining < sz
        {
            return buffer.count - remaining
        }

        let accept = AcceptRanges[x >> 4]

        let b1 = p[1]
        if not (accept.lo <= b1 and b1 <= accept.hi)
        {
            return buffer.count - remaining
        }

        if sz <= 2
        {
            p         += 2
            remaining -= 2
            continue
        }

        let b2 = p[2]
        if not (LoCB <= b2 and b2 <= HiCB)
        {
            return buffer.count - remaining
        }

        if sz <= 3
        {
            p         += 3
            remaining -= 3
            continue
        }

        let b3 = p[3]
        if not (LoCB <= b3 and b3 <= HiCB)
        {
            return buffer.count - remaining
        }

        p         += 4
        remaining -= 4
    }

    return buffer.count
}

// Returns whether `buffer` is well-formed UTF-8.
func isValid(buffer: [..] const u8)->bool => validPrefixLength(buffer) == buffer.count

// Returns a camel-case identifier as capitalized, space-separated words for display.
//
// The first rune is upper-cased, and a space goes before each upper-case rune that follows a
// rune of another kind: `myFieldName` becomes `My Field Name`.
func beautifyName(name: [..] const u8)->String
{
    var result: #returntype

    var wasUpper = true
    visitRunes(name)
    {
        if Unicode.isUpper(c)
        {
            if not wasUpper
            {
                wasUpper = true
                result   += " "
            }
        }
        else
        {
            wasUpper = false
        }

        if charIdx == 0
        {
            result += Unicode.toUpper(c)
        }
        else
        {
            result += c
        }
    }

    return result
}
