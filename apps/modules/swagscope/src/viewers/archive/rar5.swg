#global internal
#global namespace Viewers.Archive

using Core, Swagscope.Viewers.Binary

private const LiteralCodes     = 306
private const DistanceCodes    = 64
private const LowDistanceCodes = 16
private const RepeatCodes      = 44
private const MaxCodeBits      = 15_u32
private const FastCodeBits     = 8_u32
private const FilterBlockLimit = 4_u64 * 1024 * 1024
private const FilterCountLimit = 65536_u64

// A RAR5 block ends at a bit boundary inside its last byte.
private struct RarBits
{
    data:      [..] const u8
    limit:     u64
    at:        u64
    nextByte:  u64
    cache:     u64
    available: u32
}

private impl RarBits
{
    mtd read(count: u32)->u32 fail
    {
        let value = try .peek(count)
        .advance(count)
        return value
    }

    mtd peek(count: u32)->u32 fail
    {
        if count > .limit - .at
        {
            fail Errors.InvalidFormatError{texts().err_RarData}
        }

        while .available < count
        {
            .cache     = (.cache << 8) | cast(u64, .data[.nextByte])
            .nextByte  += 1
            .available += 8
        }

        return cast(u32, (.cache >> (.available - count)) & ((1_u64 << count) - 1))
    }

    mtd advance(count: u32)
    {
        .at        += count
        .available -= count
    }

    // Filter offsets and sizes store a two-bit byte count followed by little-endian bytes.
    mtd filterValue()->u64 fail
    {
        let count = (try .read(2)) + 1
        var value: u64
        for index in count
        {
            value |= cast(u64, try .read(8)) << (8 * index)
        }

        return value
    }
}

// Canonical code ranges, with an eight-bit lookup for the frequent short symbols.
private struct RarCode
{
    first:   [16] u32
    counts:  [16] u32
    offsets: [16] u32
    symbols: [LiteralCodes] u16
    fast:    [1 << FastCodeBits] u16
}

private impl RarCode
{
    mtd build(lengths: [..] const u8) fail
    {
        Memory.clear(ref .counts[0], #sizeof(.counts))
        Memory.clear(ref .fast[0], #sizeof(.fast))
        for length in lengths where length
        {
            .counts[length] += 1
        }

        for length in 1 to MaxCodeBits
        {
            .first[length]   = (.first[length - 1] + .counts[length - 1]) << 1
            .offsets[length] = .offsets[length - 1] + .counts[length - 1]
            if .first[length] + .counts[length] > (1_u32 << length)
            {
                fail Errors.InvalidFormatError{texts().err_RarData}
            }
        }

        var used: [16] u32
        for length, symbol in lengths where length
        {
            let index = .offsets[length] + used[length]
            .symbols[index] = cast(u16, symbol)
            if length <= FastCodeBits
            {
                let tail   = FastCodeBits - length
                let prefix = (.first[length] + used[length]) << tail
                for extra in 1_u32 << tail
                {
                    .fast[prefix + extra] = cast(u16, (symbol << 4) | length)
                }
            }

            used[length] += 1
        }
    }

    mtd const read(bits: *RarBits)->u32 fail
    {
        if bits.limit - bits.at >= FastCodeBits
        {
            let entry = .fast[try bits.peek(FastCodeBits)]
            let count = cast(u32, entry & 15)
            if count
            {
                bits.advance(count)
                return cast(u32, entry >> 4)
            }
        }

        var code: u32
        for length in 1 to MaxCodeBits
        {
            code = (code << 1) | (try bits.read(1))
            let first = .first[length]
            if code >= first and code - first < .counts[length]
            {
                return cast(u32, .symbols[.offsets[length] + code - first])
            }
        }

        fail Errors.InvalidFormatError{texts().err_RarData}
    }
}

private func rarFilterWord(data: [..] const u8, at: u64)->u32
{
    return Math.make32(data[at + 3], data[at + 2], data[at + 1], data[at])
}

private func checkRarCancellation() fail
{
    if Swag.isCancelled()
    {
        fail File.SnapshotCopyCancelledError{}
    }
}

private struct RarFilter
{
    start:    u64
    length:   u64
    kind:     u32
    channels: u32
}

private impl RarFilter
{
    mtd const apply(output: [..] u8)
    {
        let data = output[.start until .start + .length]
        if .kind == 0
        {
            // Delta residuals are grouped by channel. Keep that input separate while interleaving.
            var residuals: Array!{u8}
            residuals.add(data)
            var source: u64
            for channel in .channels
            {
                var previous: u8
                var index = cast(u64, channel)
                while index < data.count
                {
                    previous    -= #wrap residuals[source]
                    data[index] = previous
                    source      += 1
                    index       += .channels
                }
            }
        }
        else if .kind == 3
        {
            for index in data.count / 4 where data[index * 4 + 3] == 0xEB
            {
                let at      = index * 4
                let target  = rarFilterWord(data, at)
                let address = target - #wrap cast(u32, (at + .start) / 4)
                data[at]     = Math.byteAt(address, 0)
                data[at + 1] = Math.byteAt(address, 1)
                data[at + 2] = Math.byteAt(address, 2)
            }
        }
        else
        {
            const AddressRange = 1_u32 << 24
            var at: u64
            while at + 4 < data.count
            {
                let opcode = data[at]
                at += 1
                if opcode == 0xE8 or .kind == 2 and opcode == 0xE9
                {
                    let offset  = cast(u32, (at + .start) % AddressRange)
                    var address = rarFilterWord(data, at)
                    if address & 0x80000000
                    {
                        if (address + #wrap offset) & 0x80000000 == 0
                        {
                            address += #wrap AddressRange
                        }
                    }
                    else if address < AddressRange
                    {
                        address -= #wrap offset
                    }

                    for byte in 4_u32
                    {
                        data[at + byte] = Math.byteAt(address, byte)
                    }

                    at += 4
                }
            }
        }
    }
}

private struct RarDecoder
{
    output:      Array!{u8}
    written:     u64
    window:      u64
    literals:    RarCode
    distances:   RarCode
    lowDistance: RarCode
    repeats:     RarCode
    haveCodes:   bool
    recent:      [4] u64
    lastLength:  u64
    filters:     Array!{RarFilter}
}

private impl RarDecoder
{
    mtd readCodes(bits: *RarBits) fail
    {
        var pretreeLengths: [20] u8
        var index: u64
        while index < pretreeLengths.count
        {
            let literal = try bits.read(4)
            let zeroRun = literal == 15 ? (try bits.read(4)) : 0
            if zeroRun
            {
                index += zeroRun + 2
                if index > pretreeLengths.count
                {
                    fail Errors.InvalidFormatError{texts().err_RarData}
                }
            }
            else
            {
                pretreeLengths[index] = cast(u8, literal)
                index += 1
            }
        }

        var pretree: RarCode
        try pretree.build(pretreeLengths)
        var lengths: [LiteralCodes + DistanceCodes + LowDistanceCodes + RepeatCodes] u8
        index = 0
        while index < lengths.count
        {
            let symbol = try pretree.read(bits)
            if symbol < 16
            {
                lengths[index] = cast(u8, symbol)
                index += 1
                continue
            }

            let short = (symbol & 1) == 0
            let count = (try bits.read(short ? 3 : 7)) + (short ? 3 : 11)
            if count > lengths.count - index or (symbol < 18 and index == 0)
            {
                fail Errors.InvalidFormatError{texts().err_RarData}
            }

            let length = symbol < 18 ? lengths[index - 1] : 0_u8
            for step in count
            {
                lengths[index + step] = length
            }

            index += count
        }

        const AfterDistance = LiteralCodes + DistanceCodes
        const AfterLow      = AfterDistance + LowDistanceCodes
        try .literals.build(lengths[until LiteralCodes])
        try .distances.build(lengths[LiteralCodes until AfterDistance])
        try .lowDistance.build(lengths[AfterDistance until AfterLow])
        try .repeats.build(lengths[AfterLow until])
        .haveCodes = true
    }

    mtd readFilter(bits: *RarBits) fail
    {
        let start = .written + (try bits.filterValue())
        let count = try bits.filterValue()
        let kind  = try bits.read(3)
        if kind > 3 or .filters.count >= FilterCountLimit
        {
            fail Errors.UnsupportedFormatError{texts().err_ForeignMethod}
        }

        if start > .output.count or
           count > .output.count - start or
           count < 4 or
           count > FilterBlockLimit
        {
            fail Errors.InvalidFormatError{texts().err_RarData}
        }

        if not .filters.isEmpty()
        {
            let previous = .filters.back()
            if start < previous.start + previous.length
            {
                fail Errors.InvalidFormatError{texts().err_RarData}
            }
        }

        let channels = kind == 0 ? (try bits.read(5)) + 1 : 0
        .filters.add({start, count, kind, channels})
    }

    mtd const readDistance(bits: *RarBits)->u64 fail
    {
        let slot = try .distances.read(bits)
        if slot < 4
        {
            return 1 + cast(u64, slot)
        }

        let extra = (slot / 2) - 1
        let base  = 1 + (cast(u64, 2 | (slot & 1)) << extra)
        if extra < 4
        {
            return base + cast(u64, try bits.read(extra))
        }

        let high = extra == 4 ? 0_u64 : (cast(u64, try bits.read(extra - 4)) << 4)
        return base + high + (try .lowDistance.read(bits))
    }

    mtd copyMatch(distance, length: u64) fail
    {
        if distance == 0 or
           distance > .written or
           distance > .window or
           length > .output.count - .written
        {
            fail Errors.InvalidFormatError{texts().err_RarData}
        }

        // Copy the initial nonoverlapping run, then double the available repeat in place.
        var copied = Math.min(distance, length)
        Memory.copy(ref .output[.written], ref .output[.written - distance], copied)
        while copied < length
        {
            let next = Math.min(copied, length - copied)
            Memory.copy(ref .output[.written + copied], ref .output[.written], next)
            copied += next
        }

        .written += length
    }

    mtd readMatch(bits: *RarBits, symbol: u32) fail
    {
        if symbol == 257
        {
            if .lastLength
            {
                try .copyMatch(.recent[0], .lastLength)
            }

            return
        }

        if symbol >= 262
        {
            var length   = try rarLength(bits, symbol - 262)
            let distance = try .readDistance(bits)
            if distance > 0x100
            {
                length += 1
                if distance > 0x2000
                {
                    length += 1
                    if distance > 0x40000
                    {
                        length += 1
                    }
                }
            }

            .recent[3]  = .recent[2]
            .recent[2]  = .recent[1]
            .recent[1]  = .recent[0]
            .recent[0]  = distance
            .lastLength = length
        }
        else
        {
            let index    = symbol - 258
            let distance = .recent[index]
            var next     = index
            while next > 0
            {
                .recent[next] = .recent[next - 1]
                next -= 1
            }

            .recent[0]  = distance
            .lastLength = try rarLength(bits, try .repeats.read(bits))
        }

        try .copyMatch(.recent[0], .lastLength)
    }

    mtd readBlock(data: [..] const u8, flags: u8) fail
    {
        var bits = RarBits{data, (data.count - 1) * 8 + (flags & 7) + 1}
        if flags & 0x80
        {
            try .readCodes(ref bits)
        }
        else if not .haveCodes
        {
            fail Errors.InvalidFormatError{texts().err_RarData}
        }

        var commands: u64
        while bits.at < bits.limit
        {
            if (commands & 0xFFF) == 0
            {
                try checkRarCancellation()
            }

            commands += 1
            let symbol = try .literals.read(ref bits)
            if symbol < 256
            {
                if .written == .output.count
                {
                    fail Errors.InvalidFormatError{texts().err_RarData}
                }

                .output[.written] = cast(u8, symbol)
                .written += 1
            }
            else if symbol == 256
            {
                try .readFilter(ref bits)
            }
            else
            {
                try .readMatch(ref bits, symbol)
            }
        }
    }
}

private func rarLength(bits: *RarBits, slot: u32)->u64 fail
{
    if slot < 8
    {
        return 2 + cast(u64, slot)
    }

    let extra = slot / 4 - 1
    let base  = cast(u64, (4 | (slot & 3)) << extra)
    return 2 + base + (try bits.read(extra))
}

// Decodes an independent RAR5 member. Filter ranges stay in the original LZ history until
// every match has been copied, then the filters convert that history to the final bytes.
func decodeRar5(packed: [..] const u8, size: u64, windowBits: u8)->Array!{u8} fail
{
    var decoder: RarDecoder
    decoder.window = 1_u64 << windowBits
    decoder.output.resize(size)
    var at:   u64
    var last: bool
    while at < packed.count and not last
    {
        try checkRarCancellation()
        let flags     = packed[at]
        let sizeBytes = cast(u64, (flags >> 3) & 7) + 1
        if sizeBytes > 3 or 2 + sizeBytes > packed.count - at
        {
            fail Errors.InvalidFormatError{texts().err_RarData}
        }

        var checksum = 0x5A_u8 ^ flags
        var length: u64
        for index in sizeBytes
        {
            let byte = packed[at + 2 + index]
            length   |= cast(u64, byte) << (8 * index)
            checksum ^= byte
        }

        if checksum != packed[at + 1]
        {
            fail Errors.InvalidFormatError{texts().err_RarData}
        }

        at += 2 + sizeBytes
        if length == 0 or length > packed.count - at
        {
            fail Errors.InvalidFormatError{texts().err_RarData}
        }

        try decoder.readBlock(packed[at until at + length], flags)
        at   += length
        last = (flags & 0x40) != 0
    }

    if not last or at != packed.count or decoder.written != size
    {
        fail Errors.InvalidFormatError{texts().err_RarData}
    }

    for ref filter in decoder.filters
    {
        try checkRarCancellation()
        filter.apply(decoder.output.toSlice())
    }

    return #move decoder.output
}
