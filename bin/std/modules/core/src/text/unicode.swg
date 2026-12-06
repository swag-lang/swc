// @LICENCE: BSD-3-Clause
// @ORIGIN: Go standard library, https://github.com/golang/go
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /bin/THIRDPARTY.md#go-standard-library

#global namespace Unicode

#[Swag.Inline, Swag.ConstExpr]

public
{
    // Returns whether `c` is a Latin-1 code point, at most U+00FF.
    func isLatin1(c: rune) => 0 <= c and c <= 0xFF

    // Returns whether `c` is an ASCII code point, below U+0080.
    func isAscii(c: rune) => 0 <= c and c <= 0x7F
}

#[Swag.ConstExpr]

public
{
    // Returns whether `c` is a digit.
    //
    // Above U+00FF this means a Unicode decimal digit; below, it follows [[Core.Latin1.isDigit]].
    func isDigit(c: rune)->bool
    {
        if isLatin1(c)
        {
            return Latin1.isDigit(cast(u8, c))
        }

        return isInTable(TableDigit, c)
    }

    // Returns whether `c` is a Unicode number: a digit, a letter number or another numeric character.
    func isNumber(c: rune)->bool
    {
        if isLatin1(c)
        {
            return Latin1.isNumber(cast(u8, c))
        }

        return isInTable(TableNumber, c)
    }

    // Returns whether `c` is a control character, all of which are in Latin-1.
    func isControl(c: rune)->bool
    {
        if isLatin1(c)
        {
            return Latin1.isControl(cast(u8, c))
        }

        return false
    }

    // Returns whether `c` is Unicode white space.
    func isSpace(c: rune)->bool
    {
        if isLatin1(c)
        {
            return Latin1.isSpace(cast(u8, c))
        }

        return isInTable(TableWhiteSpace, c)
    }

    // Returns whether `c` is a Unicode letter.
    func isLetter(c: rune)->bool
    {
        if isLatin1(c)
        {
            return Latin1.isLetter(cast(u8, c))
        }

        return isInTable(TableLetter, c)
    }

    // Returns whether `c` is a Unicode symbol.
    func isSymbol(c: rune)->bool
    {
        if isLatin1(c)
        {
            return Latin1.isSymbol(cast #bit (u8, c))
        }

        return isInTable(TableSymbol, c)
    }

    // Returns whether `c` is a Unicode mathematical symbol.
    func isSymbolMath(c: rune)->bool => isInTable(TableSymbolMath, c)

    // Returns whether `c` is a Unicode letter or a digit.
    func isLetterOrDigit(c: rune)->bool
    {
        if isLatin1(c)
        {
            return Latin1.isLetterOrDigit(cast(u8, c))
        }

        return isDigit(c) or isLetter(c)
    }

    // Returns whether `c` is a Unicode title-case letter.
    func isTitle(c: rune)->bool
    {
        if isLatin1(c)
        {
            return false
        }

        return isInTable(TableTitle, c)
    }

    // Returns whether `c` is a Unicode lower-case letter.
    func isLower(c: rune)->bool
    {
        if isLatin1(c)
        {
            return Latin1.isLower(cast(u8, c))
        }

        return isInTable(TableLower, c)
    }

    // Returns whether `c` is a Unicode upper-case letter.
    func isUpper(c: rune)->bool
    {
        if isLatin1(c)
        {
            return Latin1.isUpper(cast(u8, c))
        }

        return isInTable(TableUpper, c)
    }

    // Returns whether `c` is a word character: a letter, a digit or '_'.
    func isWord(c: rune)->bool => isLetter(c) or isDigit(c) or c == '_'

    // Returns the Unicode simple lowercase mapping of one code point.
    func toLower(c: rune)->rune
    {
        if isLatin1(c)
        {
            return cast(rune, Latin1.toLower(cast(u8, c)))
        }

        var res = caseChangeTo(WantedCase.LowerCase, c, TableSpecialCaseRanges)
        if res.foundMapping
        {
            return res.mappedRune
        }

        res = caseChangeTo(WantedCase.LowerCase, c, TableCaseRanges)
        if not res.foundMapping
        {
            return c
        }

        return res.mappedRune
    }

    // Returns the Unicode simple uppercase mapping of one code point.
    func toUpper(c: rune)->rune
    {
        if isAscii(c)
        {
            return cast(rune, Latin1.toUpper(cast(u8, c)))
        }

        var res = caseChangeTo(WantedCase.UpperCase, c, TableSpecialCaseRanges)
        if res.foundMapping
        {
            return res.mappedRune
        }

        res = caseChangeTo(WantedCase.UpperCase, c, TableCaseRanges)
        if not res.foundMapping
        {
            return c
        }

        return res.mappedRune
    }

    // Returns the Unicode simple titlecase mapping of one code point.
    func toTitle(c: rune)->rune
    {
        if isAscii(c)
        {
            return cast(rune, Latin1.toUpper(cast(u8, c)))
        }

        var res = caseChangeTo(WantedCase.TitleCase, c, TableSpecialCaseRanges)
        if res.foundMapping
        {
            return res.mappedRune
        }

        res = caseChangeTo(WantedCase.TitleCase, c, TableCaseRanges)
        if not res.foundMapping
        {
            return c
        }

        return res.mappedRune
    }
}

// Decodes the UTF-8 bytes of `src` into `dest` and returns the number of runes written.
//
// `dest` must hold at least one rune per rune of `src`; `src.count` runes always suffice. Each
// byte of an invalid sequence decodes to [[Core.Utf8.RuneError]].
public func fromUtf8(dest: [..] rune, src: [..] const u8)->u32
{
    var count     = 0_u32
    var srcPtr    = src.buffer
    var destPtr   = dest.buffer
    var srcLength = src.count

    var {c, eat} = Utf8.decodeRune(src)
    while eat != 0
    {
        Swag.assert(count != dest.count, "destination buffer is too small")

        deref destPtr      = c
        destPtr, count += 1

        srcPtr    += eat
        srcLength -= eat
        {c, eat}  = Utf8.decodeRune(Swag.makeSlice(srcPtr, srcLength))
    }

    return count
}

// Returns the runes decoded from the UTF-8 bytes of `src`.
public func fromUtf8(src: [..] const u8)->Array!{rune}
{
    var result: #returntype
    result.reserve(src.count)
    result.count = fromUtf8(Swag.makeSlice(result.buffer, src.count), src)
    return result
}

// Replaces each rune of `buffer` with its [[Core.Unicode.toUpper]] mapping.
public func makeUpper(buffer: [..] rune)
{
    for ref c in buffer
    {
        deref c = toUpper(deref c)
    }
}

// Replaces each rune of `buffer` with its [[Core.Unicode.toLower]] mapping.
public func makeLower(buffer: [..] rune)
{
    for ref c in buffer
    {
        deref c = toLower(deref c)
    }
}

// Compares two rune sequences, returning -1, 0 or 1.
//
// When `len` is not 0, only the first `len` runes count, and a sequence shorter than `len` sorts
// first. `ignoreCase` compares the [[Core.Unicode.toLower]] mappings.
func compare(src, dst: [..] const rune, ignoreCase = false, len: u64 = 0)->s32
{
    let length      = src.count
    let otherLength = dst.count

    var minLen = Math.min(length, otherLength)
    if len
    {
        minLen = Math.min(minLen, len)
    }

    var result: s32
    if ignoreCase
    {
        #[Swag.Safety(.BoundCheck, false)]
        for i in minLen
        {
            let c1 = toLower(src[i])
            let c2 = toLower(dst[i])
            if c1 != c2
            {
                return c1 < c2 ? -1 : 1
            }
        }
    }
    else
    {
        result = Memory.compare(src.buffer, dst.buffer, minLen * #sizeof(rune))
    }

    if result != 0
    {
        return Math.sign(result)
    }

    if len and length >= len and otherLength >= len
    {
        return 0
    }

    return length <=> otherLength
}

// Marks a range of alternating uppercase and lowercase code points.
const UpperLower = Swag.S32.Max

// A range of code points, every `stride`-th one of which belongs to a table.
struct Range
{
    lo, hi: rune     // First and last code points of the range.
    stride: u32      // Distance between two code points of the range that belong to the table.
}

// The case a mapping converts to.
enum WantedCase
{
    UpperCase
    LowerCase
    TitleCase
}

// A range of code points that share the same case mappings.
struct CaseRange
{
    lo, hi: rune     // First and last code points of the range.
    delta:  [WantedCase] s32     // Offset to add for each case, or `UpperLower` for an alternating upper-lower sequence.
}

// A straight or alternating range shares a delta. An expansion indexes the sequence table.
struct CaseFoldRange
{
    first:      rune
    last:       rune
    data:       s32     // Signed delta or expansion index
    turkic:     u16     // One-based override index, or zero
    strideMask: u8      // Odd offsets stay unchanged in an alternating range
    expands:    bool
}

struct CaseFoldExpansion
{
    mapping: [3] rune
    count:   u8
}

func isInTable(ranges: [..] const Range, r: rune)->bool
{
    // linear search for a small array or a latin1 character
    const LinearLimit = 18
    if ranges.count <= LinearLimit or r <= 255
    {
        for ref range in ranges
        {
            if r < range.lo
            {
                return false
            }

            if r <= range.hi
            {
                return range.stride == 1 or (r - range.lo) % range.stride == 0
            }
        }

        return false
    }

    // binary search over ranges
    var lo = 0_u64
    var hi = ranges.count
    while lo < hi
    {
        let m     = lo + (hi - lo) / 2
        let range = ref ranges[m]
        if range.lo <= r and r <= range.hi
        {
            return range.stride == 1 or (r - range.lo) % range.stride == 0
        }

        if r < range.lo
        {
            hi = m
        }
        else
        {
            lo = m + 1
        }
    }

    return false
}

func caseChangeTo(wCase: WantedCase, r: rune, caseRange: [..] const CaseRange)->{ mappedRune: rune, foundMapping: bool }
{
    var result: #returntype

    // binary search over ranges
    var lo = 0_u64
    var hi = caseRange.count
    while lo < hi
    {
        let m  = lo + (hi - lo) / 2
        let cr = caseRange[m]
        if cr.lo <= r and r <= cr.hi
        {
            let delta = cr.delta[wCase]
            if delta == UpperLower
            {
                // Alternating ranges start with uppercase: even offsets are upper/title,
                // odd offsets are lower. The low bit of WantedCase selects the pair member.
                let pairOffset = (r - cr.lo) & ~1_u32
                let caseOffset = cast(rune, wCase) & 1
                result.mappedRune   = cr.lo + #wrap (pairOffset | caseOffset)
                result.foundMapping = true
                return result
            }

            result.mappedRune   = r + #wrap cast #bit (rune, delta)
            result.foundMapping = true
            return result
        }

        if r < cr.lo
        {
            hi = m
        }
        else
        {
            lo = m + 1
        }
    }

    return result
}

internal func appendCaseFold(result: *String, value: rune, turkic: bool)
{
    var low  = 0_u64
    var high = cast(u64, TableCaseFold.count)
    while low < high
    {
        let middle = low + (high - low) / 2
        let entry  = ref TableCaseFold[middle]
        if value < entry.first
        {
            high = middle
            continue
        }

        if value > entry.last
        {
            low = middle + 1
            continue
        }

        if (value - entry.first) & entry.strideMask
        {
            break
        }

        var expansion = entry.data
        if turkic and entry.turkic
        {
            expansion = cast(s32, entry.turkic) - 1
        }
        else if not entry.expands
        {
            result.append(value + #wrap cast #bit (rune, entry.data))
            return
        }

        let sequence = ref TableCaseFoldExpansions[cast(u64, expansion)]
        for index in sequence.count
        {
            result.append(sequence.mapping[index])
        }

        return
    }

    result.append(value)
}
