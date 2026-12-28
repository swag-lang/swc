#global namespace Compress.Zstd
#global #[Swag.StrictSafety]
#global internal

using Core.Errors

const LiteralBase: [36] u32 = [
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096,
    8192, 16384, 32768, 65536]
const LiteralExtra: [36] u8 = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12,
    13, 14, 15, 16]
const MatchBase: [53] u32 = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18,
    19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34,
    35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051,
    4099, 8195, 16387, 32771, 65539]
const MatchExtra: [53] u8 = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11,
    12, 13, 14, 15, 16]

const LiteralDistribution: [36] s16 = [
    4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1,
    -1, -1, -1, -1]
const MatchDistribution: [53] s16 = [
    1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
    -1, -1, -1, -1, -1]
const OffsetDistribution: [29] s16 = [
    1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1]

private struct SequenceTable
{
    entries: [512] u64
    preset:  maybe [..] const u64     // Static table for predefined and repeated modes.
    log:     u32
    valid:   bool
}

struct SequenceDecoder
{
    literal: SequenceTable
    offset:  SequenceTable
    match:   SequenceTable
    repeats: [3] u64 = [1, 4, 8]
}

private enum SequenceField
{
    Literal
    Offset
    Match
}

// A lookup supplies the next state's base and width, plus the decoded value's base and extra-bit width.
private const StateBaseMask  = 0xFFFF_u64
private const WidthMask      = 0xFF_u64
private const StateBitsShift = 16_u32
private const ExtraBitsShift = 24_u32
private const ValueBaseShift = 32_u32

#[Swag.Inline]
private func packSequenceEntry!{Field: SequenceField}(entry: FseEntry)->u64
{
    var valueBase: u32
    var extraBits: u8
    #static if Field == .Literal
    {
        valueBase = LiteralBase[entry.symbol]
        extraBits = LiteralExtra[entry.symbol]
    }
    else
    {
        #static if Field == .Offset
        {
            valueBase = 1_u32 << entry.symbol
            extraBits = entry.symbol
        }
        else
        {
            valueBase = MatchBase[entry.symbol]
            extraBits = MatchExtra[entry.symbol]
        }
    }

    return (cast(u64, valueBase) << ValueBaseShift) | (cast(u64, extraBits) << ExtraBitsShift) |
           (cast(u64, entry.bits) << StateBitsShift) | entry.base
}

private func buildSequencePreset!{Field: SequenceField, Log: u32}(distribution: [..] const s16)->[1 << Log] u64
{
    var table: FseTable
    expect table.build(distribution, Log)
    var result: #returntype
    for state in result.count
    {
        result[state] = packSequenceEntry!{Field}(table.entries[state])
    }

    return result
}

private const LiteralPreset = #run buildSequencePreset!{SequenceField.Literal, 6}(LiteralDistribution)
private const OffsetPreset  = #run buildSequencePreset!{SequenceField.Offset, 5}(OffsetDistribution)
private const MatchPreset   = #run buildSequencePreset!{SequenceField.Match, 6}(MatchDistribution)

private func loadTable!{Field: SequenceField}(table: *SequenceTable, source: [..] const u8, mode: u8, preset: [..] const u64, defaultLog, maxSymbol, maxLog: u32)->u32 fail
{
    if mode == 3
    {
        if not table.valid
        {
            fail InvalidFormatError{"Zstandard sequence section repeats a missing table"}
        }

        return 0
    }

    if not mode
    {
        table.preset = preset
        table.log    = defaultLog
        table.valid  = true
        return 0
    }

    if mode == 1
    {
        if not source.count or source[0] > maxSymbol
        {
            fail InvalidFormatError{"invalid Zstandard run-length sequence symbol"}
        }

        table.entries[0] = packSequenceEntry!{Field}(FseEntry{symbol: source[0]})
        table.preset     = null
        table.log        = 0
        table.valid      = true
        return 1
    }

    var fse: FseTable
    let used = try fse.read(source, maxSymbol, maxLog)
    for state in 1_u32 << fse.log
    {
        table.entries[state] = packSequenceEntry!{Field}(fse.entries[state])
    }

    table.preset = null
    table.log    = fse.log
    table.valid  = true
    return used
}

private func failBlockCapacity(limited: bool) fail
{
    if limited
    {
        fail UnsupportedFormatError{"Zstandard output exceeds the configured limit"}
    }

    fail InvalidFormatError{"Zstandard sequences exceed the block size"}
}

// Copies the first `count` literals of a sequence to `written`, whose match of `matchBytes` follows. The match
// overwrites any extra bytes from a wide store.
#[Swag.Inline]
private func copySequenceLiterals(output: [..] u8, written: u64, literals: [..] const u8, count, matchBytes: u64)
{
    // Every match is at least three bytes, so one literal always allows four bytes.
    if count <= 4 and literals.count >= 4
    {
        Slice.storeAt(output, written, Slice.loadAt!{u32}(literals))
    }
    else if count <= 8 and literals.count >= 8 and count + matchBytes >= 8
    {
        Slice.storeAt(output, written, Slice.loadAt!{u64}(literals))
    }
    else if count <= 16 and literals.count >= 16 and count + matchBytes >= 16
    {
        Slice.storeAt(output, written, Slice.loadAt!{Math.Simd.U8x16}(literals))
    }
    else if count > 16 and count <= 32 and literals.count >= 32 and count + matchBytes >= 32
    {
        Slice.storeAt(output, written, Slice.loadAt!{Math.Simd.U8x16}(literals))
        Slice.storeAt(output, written + 16, Slice.loadAt!{Math.Simd.U8x16}(literals, 16))
    }
    else
    {
        Slice.copy(output[written until written + count], literals[until count])
    }
}

impl SequenceDecoder
{
    #[Swag.Inline]
    private mtd distance(value, literalCount: u64)->u64 fail
    {
        var offset: u64
        var index = 3_u64
        if value > 3
        {
            offset = value - 3
        }
        else
        {
            index = value - 1 + (literalCount ? 0 : 1)
            if index == 3
            {
                if .repeats[0] <= 1
                {
                    fail InvalidFormatError{"invalid Zstandard repeat offset"}
                }

                offset = .repeats[0] - 1
            }
            else
            {
                offset = .repeats[index]
            }
        }

        if index >= 2
        {
            .repeats[2] = .repeats[1]
        }

        if index >= 1
        {
            .repeats[1] = .repeats[0]
            .repeats[0] = offset
        }

        return offset
    }

    // Reads the number of sequences, which must not be zero, and the three tables that code them.
    private mtd readHeader(source: [..] const u8)->struct { count: u32, end: u64 } fail
    {
        let first  = cast(u32, source[0])
        var count  = first
        var cursor = 1_u64
        if first >= 128
        {
            let width = first == 255 ? 2_u32 : 1_u32
            if width > source.count - cursor
            {
                fail InvalidFormatError{"truncated Zstandard sequence count"}
            }

            let tail = cast(u32, readLittle(source[cursor until], width))
            count  = first == 255 ? tail + 0x7F00 : ((first - 128) << 8) | tail
            cursor += width
        }

        if cursor == source.count or not count
        {
            fail InvalidFormatError{"invalid Zstandard sequence count or mode"}
        }

        let modes = source[cursor]
        if modes & 3
        {
            fail InvalidFormatError{"Zstandard sequence mode has reserved bits set"}
        }

        cursor += 1

        cursor += try loadTable!{SequenceField.Literal}(ref .literal, source[cursor to], modes >> 6, LiteralPreset, 6, 35, 9)
        cursor += try loadTable!{SequenceField.Offset}(ref .offset, source[cursor to], (modes >> 4) & 3, OffsetPreset, 5, 31, 8)
        cursor += try loadTable!{SequenceField.Match}(ref .match, source[cursor to], (modes >> 2) & 3, MatchPreset, 6, 52, 9)
        return {count: count, end: cursor}
    }

    mtd decode(output: [..] u8, history, window: u64, literals, source: [..] const u8, limited: bool)->u64 fail
    {
        if not source.count
        {
            fail InvalidFormatError{"missing Zstandard sequence count"}
        }

        let first = cast(u32, source[0])
        if not first
        {
            if source.count != 1
            {
                fail InvalidFormatError{"unused Zstandard sequence bytes"}
            }

            if literals.count > output.count - history
            {
                try failBlockCapacity(limited)
            }

            Slice.copy(output[history until history + literals.count], literals)
            return literals.count
        }

        let header = try .readHeader(source)
        let count  = header.count

        let litEntries   = .literal.preset orelse .literal.entries
        let offEntries   = .offset.preset orelse .offset.entries
        let matchEntries = .match.preset orelse .match.entries
        var bits: ReverseBits
        try bits.init(source[header.end to])
        let litState   = try bits.read(.literal.log)
        let offState   = try bits.read(.offset.log)
        let matchState = try bits.read(.match.log)
        var litEntry   = litEntries[litState]
        var offEntry   = offEntries[offState]
        var matchEntry = matchEntries[matchState]
        var written    = history
        var literalAt  = 0_u64
        for index in count
        {
            let litBits    = cast(u32, (litEntry >> ExtraBitsShift) & WidthMask)
            let matchBits  = cast(u32, (matchEntry >> ExtraBitsShift) & WidthMask)
            let lengthBits = litBits + matchBits
            let offsetBits = cast(u32, (offEntry >> ExtraBitsShift) & WidthMask)
            let valueBits  = lengthBits + offsetBits
            let hasNext    = index + 1 != count
            let lowBits    = cast(u32, (offEntry >> StateBitsShift) & WidthMask)
            let midBits    = cast(u32, (matchEntry >> StateBitsShift) & WidthMask)
            let lowAndMid  = lowBits + midBits
            let stateBits  = hasNext ? lowAndMid + cast(u32, (litEntry >> StateBitsShift) & WidthMask) : 0_u32
            var fields:      u64
            var offsetExtra: u64
            var states:      u32

            // Most sequences and their state transitions fit in one cached read.
            if valueBits + stateBits <= 56
            {
                let group = try bits.readGroup(valueBits + stateBits)
                fields      = group >> stateBits
                offsetExtra = fields >> lengthBits
                states      = cast(u32, (group & ((1_u64 << stateBits) - 1)))
            }
            else
            {
                if valueBits <= 56
                {
                    fields      = try bits.readGroup(valueBits)
                    offsetExtra = fields >> lengthBits
                }
                else
                {
                    offsetExtra = try bits.read(offsetBits)
                    fields      = try bits.readGroup(lengthBits)
                }

                states = stateBits ? (try bits.read(stateBits)) : 0
            }

            let offsetValue  = (offEntry >> ValueBaseShift) + offsetExtra
            let matchExtra   = (fields >> litBits) & ((1_u64 << matchBits) - 1)
            let literalExtra = fields & ((1_u64 << litBits) - 1)
            let matchBytes   = (matchEntry >> ValueBaseShift) + matchExtra
            let litBytes     = (litEntry >> ValueBaseShift) + literalExtra
            let distance     = try .distance(offsetValue, litBytes)

            if litBytes > literals.count - literalAt or
               distance > window or
               distance > written + litBytes
            {
                fail InvalidFormatError{"Zstandard sequence exceeds its literals or history"}
            }

            if litBytes + matchBytes > output.count - written
            {
                try failBlockCapacity(limited)
            }

            var nextLitEntry:   u64
            var nextOffEntry:   u64
            var nextMatchEntry: u64
            if hasNext
            {
                let nextLitState   = cast(u32, (litEntry & StateBaseMask)) + (states >> lowAndMid)
                let nextMatchState = cast(u32, (matchEntry & StateBaseMask)) +
                                     ((states >> lowBits) & ((1_u32 << midBits) - 1))
                let nextOffState = cast(u32, (offEntry & StateBaseMask)) +
                                   (states & ((1_u32 << lowBits) - 1))
                nextLitEntry   = litEntries[nextLitState]
                nextOffEntry   = offEntries[nextOffState]
                nextMatchEntry = matchEntries[nextMatchState]
            }

            if litBytes
            {
                copySequenceLiterals(output, written, literals[literalAt to], litBytes, matchBytes)
                literalAt += litBytes
                written   += litBytes
            }

            if matchBytes >= 32 and distance >= matchBytes
            {
                Slice.copy(output[written until written + matchBytes], output[written - distance until written - distance + matchBytes])
            }
            else
            {
                Compress.copyLzMatch!{true}(output, written, distance, matchBytes)
            }

            written += matchBytes

            if hasNext
            {
                litEntry   = nextLitEntry
                offEntry   = nextOffEntry
                matchEntry = nextMatchEntry
            }
        }

        if bits.remaining
        {
            fail InvalidFormatError{"unused Zstandard sequence bits"}
        }

        let remaining = literals.count - literalAt
        if remaining > output.count - written
        {
            try failBlockCapacity(limited)
        }

        Slice.copy(output[written until written + remaining], literals[literalAt until])
        return written + remaining - history
    }
}
