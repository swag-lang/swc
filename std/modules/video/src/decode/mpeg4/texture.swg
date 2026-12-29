//! Format: MPEG-4 Part 2 (Simple and Advanced Simple Profile) decoder component.
//! Supported: Rectangular 8-bit 4:2:0 video object layers: I, P, B and GMC planes, half- and quarter-sample motion, four motion vectors a macroblock, unrestricted vectors, interlaced pictures, intra AC/DC prediction, data partitioning with reversible codes, and both the H.263 and MPEG quantisers.
//! Not supported: Static sprites, sprite brightness, scalability, reduced resolution, new prediction, complexity estimation, and arbitrary object shapes.
//! Role: This file owns coefficient decoding, the escape forms, and the limits they are stated against.
//
#global #[Swag.StrictSafety]
#global namespace Mpeg4
#global internal

using Core, Core.Errors

// One coefficient event: how many zeros precede it, its magnitude, and whether it closes the block.
struct Coefficient
{
    run:   u32
    level: s32
    last:  bool
}

// Derive the escape limits of Tables B.19 through B.22 from the coefficient codes.
private struct EscapeLimits
{
    levelByRun: [2, 64] u16
    runByLevel: [2, 64] u8
}

private const IntraLimits: EscapeLimits = #run buildEscapeLimits(TcoefIntraLast, TcoefIntraRun, TcoefIntraLevel)
private const InterLimits: EscapeLimits = #run buildEscapeLimits(TcoefInterLast, TcoefInterRun, TcoefInterLevel)

private func buildEscapeLimits(lasts, runs: [..] const u8, levels: [..] const u16)->EscapeLimits
{
    var result: #returntype
    for index in lasts.count
    {
        let last  = lasts[index]
        let run   = runs[index]
        let level = levels[index]
        result.levelByRun[last, run]   = Math.max(result.levelByRun[last, run], level)
        result.runByLevel[last, level] = Math.max(result.runByLevel[last, level], run)
    }

    return result
}

// Largest level for the given run, clause 7.4.1.3, and zero for an absent key.
func levelMax(inter: bool, last: u32, run: u32)->u32
{
    if last > 1 or run >= 64
    {
        return 0
    }

    return inter ? InterLimits.levelByRun[last, run] : IntraLimits.levelByRun[last, run]
}

// Largest run for the given level, clause 7.4.1.3, and zero for an absent key.
func runMax(inter: bool, last: u32, level: u32)->u32
{
    if last > 1 or level >= 64
    {
        return 0
    }

    return inter ? InterLimits.runByLevel[last, level] : IntraLimits.runByLevel[last, level]
}

// Every signed coefficient code fits thirteen bits, and only those whose first nine bits fall
// below 38 need more than nine. One table therefore answers any window without a branch: its
// first part is indexed by thirteen bits, for those low prefixes, and the rest by the nine-bit
// prefix alone.
private const LongCoefficientPrefixes = 38_u32
private const LongCoefficientCodes    = LongCoefficientPrefixes * 16
private const ShortCoefficientBase    = LongCoefficientCodes - LongCoefficientPrefixes

struct CoefficientPrefixes
{
    codes: [LongCoefficientCodes + 512 - LongCoefficientPrefixes] u32
}

private var IntraPrefixes = #run buildCoefficientPrefixes(TcoefIntraLen, TcoefIntraCod, TcoefIntraRun, TcoefIntraLevel, TcoefIntraLast)
private var InterPrefixes = #run buildCoefficientPrefixes(TcoefInterLen, TcoefInterCod, TcoefInterRun, TcoefInterLevel, TcoefInterLast)

private func buildCoefficientPrefixes(lengths: [..] const u8, codes: [..] const u16, runs: [..] const u8, levels: [..] const u16, lasts: [..] const u8)->CoefficientPrefixes
{
    var result: #returntype
    for index in lengths.count
    {
        let length    = cast(u32, lengths[index]) + 1
        let rest      = 13_u32 - length
        let magnitude = cast(s32, levels[index])
        let fields    = length | (cast(u32, runs[index]) << 4) | (cast(u32, lasts[index]) << 10)
        for sign in 2_u32
        {
            let level = sign ? -magnitude : magnitude
            let entry = fields | ((cast #bit(u32, level) & 0xFFFF) << 16)
            let first = ((cast(u32, codes[index]) << 1) | sign) << rest
            for suffix in 1_u32 << rest
            {
                result.codes[coefficientCodeIndex(first + suffix)] = entry
            }
        }
    }

    return result
}

// Where the table keeps the code that begins the thirteen bits `window`.
#[Swag.Inline, Swag.ConstExpr]
func coefficientCodeIndex(window: u32)->u32
{
    let prefix = window >> 4
    return prefix < LongCoefficientPrefixes ? window : prefix + ShortCoefficientBase
}

#[Swag.Inline]
func coefficientPrefixes(inter: bool)->*const CoefficientPrefixes
    where result from InterPrefixes
    where result from IntraPrefixes
        => inter ? ref InterPrefixes : ref IntraPrefixes

// The table path consumes the complete event, so it needs no fallible call or separate sign read.
#[Swag.Inline]
func readCoefficientPrefix(reader: *BitReader, prefixes: *const CoefficientPrefixes, result: *Coefficient)->bool
{
    let at = reader.bitPos
    if at + 16 > reader.bitEnd
    {
        return false
    }

    let byte   = at >> 3
    let word   = cast(u32, Swag.byteSwap(Slice.loadAt!{u16}(reader.data, byte)))
    let offset = cast(u32, at & 7)
    let bits   = (word >> (7 - offset)) & 511
    var code   = 0_u32
    if bits >= LongCoefficientPrefixes
    {
        code = prefixes.codes[bits + ShortCoefficientBase]
    }
    else if at + 24 <= reader.bitEnd
    {
        let expanded = ((word << 8) | cast(u32, reader.data[byte + 2])) >> (11 - offset)
        code = prefixes.codes[expanded & 8191]
    }

    if not code
    {
        return false
    }

    reader.bitPos += code & 15
    result.last   = (code & 0x400) != 0
    result.run    = (code >> 4) & 63
    result.level  = cast #bit(s32, code) >> 16
    return true
}

// Reads the coefficient events of one coded block and stores each level at the position `scan`
// gives it, starting from scan index `first`, clause 7.4.1.
//
// Nearly every event is a table code or an escape, and this loop is where a textured plane spends
// its bits: the bit position stays in a local and one 64-bit window answers both prefix tables
// and holds the longest escape whole, so an event costs no call and no write to the reader.
// Anything else, an invalid escape and the last bytes of the payload go through the general
// readers, which also report what is wrong.
//
// A level is stored as `level * step`, moved `bias` further from zero: the H.263 inverse
// quantiser of clause 7.4.4.2 when the caller passes its step and bias, and the level itself for a
// step of one and no bias.
func readCoefficients!{Level}(reader: *BitReader, inter: bool, scan: [..] const u8, first: u64, levels: [..] Level, step, bias: s32) fail
{
    let prefixes = coefficientPrefixes(inter)
    let bitEnd   = reader.bitEnd
    let data     = reader.data
    var bitPos   = reader.bitPos
    var at       = first
    for
    {
        // This inner loop calls nothing, so its state stays in registers.
        while bitPos + 64 <= bitEnd
        {
            let word   = Slice.loadAt!{u64}(data, bitPos >> 3)
            let window = Swag.byteSwap(word) << (bitPos & 7)
            let code   = prefixes.codes[coefficientCodeIndex(cast(u32, window >> 51))]
            if code
            {
                bitPos += code & 15
                at     += cast(u64, (code >> 4) & 63)
                if at >= 64
                {
                    reader.bitPos = bitPos
                    fail InvalidFormatError{"MPEG-4 block codes more coefficients than a block holds"}
                }

                // No table level reaches past the coefficient range once scaled.
                let level = cast #bit(s32, code) >> 16
                let sign  = level >> 31
                levels[cast(u64, scan[at])] = cast(Level, level * step + ((bias ^ sign) - sign))
                at += 1
                if code & 0x400
                {
                    reader.bitPos = bitPos
                    return
                }

                continue
            }

            // The three escapes of clause 7.4.1.3, by the two bits behind the escape code.
            if cast(u32, window >> 57) != TcoefEscapeCod
            {
                break
            }

            var run   = 0_u32
            var level = 0_s32
            var last  = 0_u32
            if (cast(u32, window >> 55) & 3) == 3
            {
                // Spelled out: last, six bits of run, a marker, twelve of level, a marker.
                let fields = cast(u32, (window << 9) >> 43)
                level = cast #bit(s32, fields << 19) >> 20
                if (fields & 0x2001) != 0x2001 or not level
                {
                    break
                }

                last   = fields >> 20
                run    = (fields >> 14) & 63
                bitPos += 30
            }
            else
            {
                // A table code whose level, or else whose run, is widened by the table's largest.
                let widensRun = (cast(u32, window >> 56) & 1) != 0
                let skip      = widensRun ? 9_u64 : 8_u64
                let inner     = window << skip
                let event     = prefixes.codes[coefficientCodeIndex(cast(u32, inner >> 51))]
                if not event
                {
                    break
                }

                last  = (event >> 10) & 1
                run   = (event >> 4) & 63
                level = cast #bit(s32, event) >> 16
                let magnitude = cast(u32, Math.abs(level))
                if widensRun
                {
                    run += runMax(inter, last, magnitude) + 1
                }
                else
                {
                    let widened = cast(s32, magnitude + levelMax(inter, last, run))
                    level = level < 0 ? -widened : widened
                }

                bitPos += skip + (event & 15)
            }

            at += cast(u64, run)
            if at >= 64
            {
                reader.bitPos = bitPos
                fail InvalidFormatError{"MPEG-4 block codes more coefficients than a block holds"}
            }

            // An escape can reach past the coefficient range.
            let sign   = level >> 31
            let scaled = level * step + ((bias ^ sign) - sign)
            levels[cast(u64, scan[at])] = cast(Level, Math.clamp(scaled, CoefficientFloor, CoefficientCeil))
            at += 1
            if last
            {
                reader.bitPos = bitPos
                return
            }
        }

        // One event the tables above do not answer, then back to them.
        reader.bitPos = bitPos
        let event = try readGeneralCoefficient(reader, inter)
        bitPos = reader.bitPos
        at     += cast(u64, event.run)
        if at >= 64
        {
            fail InvalidFormatError{"MPEG-4 block codes more coefficients than a block holds"}
        }

        // An escape can reach past the coefficient range. The bound holds every level an escape
        // can state, so it changes nothing while the level stands unscaled.
        let sign   = event.level >> 31
        let scaled = event.level * step + ((bias ^ sign) - sign)
        levels[cast(u64, scan[at])] = cast(Level, Math.clamp(scaled, CoefficientFloor, CoefficientCeil))
        at += 1
        if event.last
        {
            return
        }
    }
}

// Reads one event through the general readers. It stays out of line so the loop above keeps its
// state in registers.
#[Swag.NoInline]
private func readGeneralCoefficient(reader: *BitReader, inter: bool)->Coefficient fail
{
    var result: #returntype
    if not readCoefficientPrefix(reader, coefficientPrefixes(inter), ref result) and not (try readCoefficient(reader, inter, ref result))
    {
        fail InvalidFormatError{"MPEG-4 block states an unknown coefficient"}
    }

    return result
}

// Reads a longer coefficient code or an escape, clause 7.4.1, also handling a short input tail.
func readCoefficient(reader: *BitReader, inter: bool, result: *Coefficient)->bool fail
{
    if reader.bitPos + TcoefEscapeLen <= reader.bitEnd
    {
        let mark = reader.bitPos
        if reader.read(TcoefEscapeLen) == TcoefEscapeCod
        {
            return try readEscape(reader, inter, result)
        }

        reader.bitPos = mark
    }

    return readTableEvent(reader, inter, result)
}

// Reads one signed event of the coefficient table, by its prefix tables when enough input remains
// and by its tree otherwise.
private func readTableEvent(reader: *BitReader, inter: bool, result: *Coefficient)->bool
{
    if readCoefficientPrefix(reader, coefficientPrefixes(inter), result)
    {
        return true
    }

    let tree: [..] const s16 = inter ? TcoefInterTree : TcoefIntraTree
    let entry = reader.decode(tree)
    if entry < 0
    {
        return false
    }

    let at = cast(u64, entry)
    let lastOf:  [..] const u8  = inter ? TcoefInterLast : TcoefIntraLast
    let runOf:   [..] const u8  = inter ? TcoefInterRun : TcoefIntraRun
    let levelOf: [..] const u16 = inter ? TcoefInterLevel : TcoefIntraLevel

    result.last  = lastOf[at] != 0
    result.run   = cast(u32, runOf[at])
    result.level = cast(s32, levelOf[at])
    if reader.bit() != 0
    {
        result.level = -result.level
    }

    return true
}

// Reads an event the table does not hold, clause 7.4.1.3.
//
// The first form widens the level by the largest the table codes for that run, the second widens
// the run by the largest it codes for that level, and the third states both outright.
private func readEscape(reader: *BitReader, inter: bool, result: *Coefficient)->bool fail
{
    if reader.bit() == 0
    {
        if not readTableEvent(reader, inter, result)
        {
            return false
        }

        let widened = cast(s32, cast(u32, Math.abs(result.level)) + levelMax(inter, result.last ? 1 : 0, result.run))
        result.level = result.level < 0 ? -widened : widened
        return true
    }

    if reader.bit() == 0
    {
        if not readTableEvent(reader, inter, result)
        {
            return false
        }

        result.run += runMax(inter, result.last ? 1 : 0, cast(u32, Math.abs(result.level))) + 1
        return true
    }

    // The third form spells the event out, with a marker on each side of the level so the pair
    // cannot look like a start code.
    result.last = reader.bit() != 0
    result.run  = reader.read(6)
    try reader.marker()
    var level = cast(s32, reader.read(12))
    try reader.marker()
    if level >= 2048
    {
        level -= 4096
    }

    if not level
    {
        return false
    }

    result.level = level
    return true
}

// Reads the events of one block from the reversible codes of a partitioned plane, clause 7.4.1.4,
// into the same places and scales as `readCoefficients`.
func readReversibleCoefficients(reader: *BitReader, inter: bool, scan: [..] const u8, first: u64, levels: [..] s16, step, bias: s32) fail
{
    let events: [..] const ReversibleEvent = inter ? ReversibleInter : ReversibleIntra
    let tree:   [..] const s16 = inter ? ReversibleInterTree : ReversibleIntraTree
    var at = first
    for
    {
        let entry = reader.decode(tree)
        if entry < 0
        {
            fail InvalidFormatError{"MPEG-4 block states an unknown reversible code"}
        }

        var run, level: s32
        var last = false
        if cast(u64, entry) == events.count
        {
            // The escape spells the event out between markers and ends as it began.
            try reader.marker()
            last = reader.bit() != 0
            run  = cast(s32, reader.read(6))
            try reader.marker()
            level = cast(s32, reader.read(11))
            if reader.read(5) != ReversibleEscapeEnd or not level
            {
                fail InvalidFormatError{"MPEG-4 reversible escape is damaged"}
            }
        }
        else
        {
            let event = events[cast(u64, entry)]
            last  = cast(u64, entry) >= ReversibleFirstLast
            run   = event.run
            level = event.level
        }

        at += cast(u64, run)
        if at >= 64
        {
            fail InvalidFormatError{"MPEG-4 block codes more coefficients than a block holds"}
        }

        let scaled = level * step + bias
        levels[cast(u64, scan[at])] = cast(s16, Math.clamp(reader.bit() ? -scaled : scaled, CoefficientFloor, CoefficientCeil))
        at += 1
        if last
        {
            return
        }
    }
}
