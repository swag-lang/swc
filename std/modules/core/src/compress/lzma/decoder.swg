#global namespace Compress.Lzma
#global #[Swag.StrictSafety]

using Core.Errors

private const ProbabilityBits   = 11_u32
private const ProbabilityInit   = 1024_u16
private const MoveBits          = 5_u32
private const TopValue          = 0x0100_0000_u32
private const States            = 12_u32
private const PositionStatesMax = 16_u32

// Offsets of the model tables in the one probability array.
private const IsMatchAt    = 0_u32
private const IsRepAt      = 192_u32
private const IsRepG0At    = 204_u32
private const IsRepG1At    = 216_u32
private const IsRepG2At    = 228_u32
private const IsRep0LongAt = 240_u32
private const PosSlotAt    = 432_u32
private const SpecPosAt    = 688_u32
private const AlignAt      = 802_u32
private const LenCoderAt   = 818_u32
private const RepLenAt     = 1332_u32
private const LiteralAt    = 1846_u32
private const LenCoderSize = 514_u32

// The range decoder over a slice of packed bytes.
private struct RangeDecoder
{
    data:  [..] const u8 = cast([..] const u8, "")
    at:    u64
    range: u32
    code:  u32
}

private impl RangeDecoder
{
    mtd nextByte()->u32 fail
    {
        if .at >= .data.count
        {
            fail InvalidFormatError{"LZMA data ends too early"}
        }

        let value = .data[.at]
        .at += 1
        return cast(u32, value)
    }

    mtd start(data: [..] const u8) fail
    {
        .data  = data
        .at    = 0
        .range = 0xFFFF_FFFF
        if try .nextByte() != 0
        {
            fail InvalidFormatError{"LZMA range coder does not start with a zero byte"}
        }

        .code = 0
        for 4
        {
            .code = (.code << 8) | (try .nextByte())
        }
    }

    mtd bit(probabilities: *Array!{u16}, index: u64)->u32 fail
    {
        if .range < TopValue
        {
            .range <<= 8
            .code  = (.code << 8) | (try .nextByte())
        }

        let probability = cast(u32, probabilities[index])
        let bound       = (.range >> ProbabilityBits) * probability
        if .code < bound
        {
            .range = bound
            probabilities[index] = cast(u16, probability + (((1 << ProbabilityBits) - probability) >> MoveBits))
            return 0
        }

        .range -= bound
        .code  -= bound
        probabilities[index] = cast(u16, probability - (probability >> MoveBits))
        return 1
    }

    mtd tree(probabilities: *Array!{u16}, base: u64, bits: u32)->u32 fail
    {
        var symbol = 1_u32
        for bits
        {
            symbol = (symbol << 1) | (try .bit(probabilities, base + symbol))
        }

        return symbol - (1 << bits)
    }

    mtd reverseTree(probabilities: *Array!{u16}, base: u64, bits: u32)->u32 fail
    {
        var symbol = 1_u32
        var result = 0_u32
        for index in bits
        {
            let value = try .bit(probabilities, base + symbol)
            symbol = (symbol << 1) | value
            result |= value << index
        }

        return result
    }

    mtd direct(bits: u32)->u32 fail
    {
        var result = 0_u32
        for bits
        {
            if .range < TopValue
            {
                .range <<= 8
                .code  = (.code << 8) | (try .nextByte())
            }

            .range >>= 1
            var value = 0_u32
            if .code >= .range
            {
                .code -= .range
                value = 1
            }

            result = (result << 1) | value
        }

        return result
    }
}

// The LZMA model: probabilities, state machine and the four last distances. The decoded bytes
// themselves are the dictionary, so a chunk may refer back as far as `dictionaryStart`.
private struct Model
{
    probabilities: Array!{u16}
    lc:            u32
    lp:            u32
    pb:            u32
    state:         u32
    rep0:          u32
    rep1:          u32
    rep2:          u32
    rep3:          u32
}

private impl Model
{
    // Unpacks the properties byte: `lc` up to 8, then `lp` and `pb` up to 4.
    mtd setProperties(packed: u8) fail
    {
        if packed >= 9 * 5 * 5
        {
            fail InvalidFormatError{"LZMA properties are invalid"}
        }

        .lc = packed % 9
        .lp = (packed / 9) % 5
        .pb = packed / 45
    }

    mtd reset()
    {
        .probabilities.resize(cast(u64, LiteralAt) + (0x300_u64 << (.lc + .lp)))
        for index in .probabilities.count
        {
            .probabilities[index] = ProbabilityInit
        }

        .state = 0
        .rep0  = 0
        .rep1  = 0
        .rep2  = 0
        .rep3  = 0
    }

    // Reads a match length, 2 through 273.
    mtd length(coder: *RangeDecoder, base: u32, positionState: u32)->u32 fail
    {
        if try coder.bit(ref .probabilities, base) == 0
        {
            return (try coder.tree(ref .probabilities, base + 2 + (positionState << 3), 3)) + 2
        }

        if try coder.bit(ref .probabilities, base + 1) == 0
        {
            return (try coder.tree(ref .probabilities, base + 130 + (positionState << 3), 3)) + 10
        }

        return (try coder.tree(ref .probabilities, base + 258, 8)) + 18
    }

    // Returns the byte that lies `distance` bytes before the last one of `output`.
    #[Swag.Inline]
    func byteBefore(output: *const Array!{u8}, dictionaryStart: u64, distance: u32)->u8 fail
    {
        if distance >= output.count - dictionaryStart
        {
            fail InvalidFormatError{"LZMA match refers before the dictionary"}
        }

        return output[output.count - distance - 1]
    }

    // Decodes one literal, whose context is its position and the byte before it.
    #[Swag.Inline]
    mtd literal(coder: *RangeDecoder, output: *Array!{u8}, dictionaryStart: u64) fail
    {
        let position = cast(u32, output.count - dictionaryStart)
        let previous = position ? cast(u32, output[output.count - 1]) : 0
        let context  = ((position & ((1_u32 << .lp) - 1)) << .lc) + (previous >> (8 - .lc))
        let base     = LiteralAt + 0x300 * context
        var symbol   = 1_u32

        // A literal after a match differs from the byte that would have continued it. That byte
        // selects the probabilities until the first bit that differs.
        if .state >= 7
        {
            var matched = cast(u32, try byteBefore(output, dictionaryStart, .rep0))
            var offset  = 0x100_u32
            while symbol < 0x100
            {
                matched <<= 1
                let matchBit = matched & offset
                let value    = try coder.bit(ref .probabilities, base + offset + matchBit + symbol)
                symbol = (symbol << 1) | value
                offset &= value ? matchBit : ~matchBit
            }
        }
        else
        {
            while symbol < 0x100
            {
                symbol = (symbol << 1) | (try coder.bit(ref .probabilities, base + symbol))
            }
        }

        output.add(cast(u8, symbol & 0xFF))
        .state = .state < 4 ? 0 : .state < 10 ? .state - 3 : .state - 6
    }

    // Selects one of the four last distances and moves it to the front. Returns whether the match
    // is a single byte at the last distance, which stores no length.
    #[Swag.Inline]
    mtd repeatDistance(coder: *RangeDecoder, positionState: u32)->bool fail
    {
        if not try coder.bit(ref .probabilities, IsRepG0At + .state)
        {
            return not try coder.bit(ref .probabilities, IsRep0LongAt + (.state << 4) + positionState)
        }

        var distance = .rep1
        if try coder.bit(ref .probabilities, IsRepG1At + .state)
        {
            distance = .rep2
            if try coder.bit(ref .probabilities, IsRepG2At + .state)
            {
                distance = .rep3
                .rep3    = .rep2
            }

            .rep2 = .rep1
        }

        .rep1 = .rep0
        .rep0 = distance
        return false
    }

    // Reads the distance of a match of `length` bytes. All bits set is the end marker.
    #[Swag.Inline]
    mtd distance(coder: *RangeDecoder, length: u32)->u32 fail
    {
        let lengthState = Math.min(length - 2, 3)
        let slot        = try coder.tree(ref .probabilities, PosSlotAt + (lengthState << 6), 6)
        if slot < 4
        {
            return slot
        }

        let direct = (slot >> 1) - 1
        let base   = (2 | (slot & 1)) << direct
        if slot < 14
        {
            return base + try coder.reverseTree(ref .probabilities, SpecPosAt + base - slot - 1, direct)
        }

        let middle = (try coder.direct(direct - 4)) << 4
        return base + middle + try coder.reverseTree(ref .probabilities, AlignAt, 4)
    }

    // Decodes symbols into `output` until it holds `target` bytes, or until the end marker.
    // Returns whether the end marker was met.
    mtd decode(coder: *RangeDecoder, output: *Array!{u8}, dictionaryStart, target: u64)->bool fail
    {
        while output.count < target
        {
            let positionState = cast(u32, output.count - dictionaryStart) & ((1_u32 << .pb) - 1)
            if not try coder.bit(ref .probabilities, IsMatchAt + (.state << 4) + positionState)
            {
                try .literal(coder, output, dictionaryStart)
                continue
            }

            var length = 0_u32
            if try coder.bit(ref .probabilities, IsRepAt + .state)
            {
                if try .repeatDistance(coder, positionState)
                {
                    output.add(try byteBefore(output, dictionaryStart, .rep0))
                    .state = .state < 7 ? 9 : 11
                    continue
                }

                length = try .length(coder, RepLenAt, positionState)
                .state = .state < 7 ? 8 : 11
            }
            else
            {
                length = try .length(coder, LenCoderAt, positionState)
                .rep3  = .rep2
                .rep2  = .rep1
                .rep1  = .rep0
                .rep0  = try .distance(coder, length)
                .state = .state < 7 ? 7 : 10
                if .rep0 == 0xFFFF_FFFF
                {
                    return true
                }
            }

            if .rep0 >= output.count - dictionaryStart
            {
                fail InvalidFormatError{"LZMA match refers before the dictionary"}
            }

            if length > target - output.count
            {
                fail InvalidFormatError{"LZMA match runs past the declared size"}
            }

            output.grow(output.count + length)
            copyLzMatch(output.storage() + output.count, cast(u64, .rep0) + 1, length)
            output.resizeUninitialized(output.count + length)
        }

        return false
    }
}

// Decompresses one raw LZMA stream, as 7-Zip stores it, into an owned array.
//
// `properties` are the five coder bytes: the packed `lc`, `lp` and `pb`, then the dictionary
// size. The decoded size `outputSize` comes from the container; a stream may end earlier with
// an end marker, in which case the shorter output is returned. `maxOutputSize` limits the output.
public func decompress(properties: [..] const u8, buffer: [..] const u8, outputSize, maxOutputSize: u64)->Array!{u8} fail
{
    if properties.count < 5
    {
        fail InvalidFormatError{"LZMA properties are invalid"}
    }

    if outputSize > maxOutputSize
    {
        fail OverflowError{}
    }

    var model: Model
    try model.setProperties(properties[0])
    model.reset()
    var result: #returntype
    result.reserve(Math.min(outputSize, 1 << 26))
    var coder: RangeDecoder
    try coder.start(buffer)
    discard try model.decode(ref coder, ref result, 0, outputSize)
    return result
}

// Decompresses one LZMA2 stream, which frames LZMA chunks, into an owned array.
//
// `property` is the one coder byte that names the dictionary size, which this decoder does not
// need because the output is the dictionary. Output beyond `maxOutputSize` fails with
// [[Core.Errors.OverflowError]].
public func decompressLzma2(property: u8, buffer: [..] const u8, maxOutputSize: u64)->Array!{u8} fail
{
    if property > 40
    {
        fail InvalidFormatError{"LZMA2 dictionary size is invalid"}
    }

    var result: #returntype
    discard try decodeLzma2(buffer, maxOutputSize, ref result)
    return result
}

// What an LZMA2 stream keeps between its chunks.
private struct ChunkDecoder
{
    model:           Model
    dictionaryStart: u64
    hasDictionary:   bool
    hasProperties:   bool
}

private impl ChunkDecoder
{
    // Starts a new dictionary, or checks that an earlier chunk has started one.
    mtd selectDictionary(resets: bool, start: u64) fail
    {
        if resets
        {
            .dictionaryStart = start
            .hasDictionary   = true
        }
        else if not .hasDictionary
        {
            fail InvalidFormatError{"LZMA2 stream does not start with a dictionary reset"}
        }
    }

    // Appends the stored chunk at the start of `buffer` to `result`, and returns the bytes it spans.
    mtd copyStored(buffer: [..] const u8, maxOutputSize: u64, result: *Array!{u8})->u64 fail
    {
        const HeaderSize = 3_u64
        if buffer[0] > 2 or buffer.count < HeaderSize
        {
            fail InvalidFormatError{"LZMA2 chunk header is invalid"}
        }

        try .selectDictionary(buffer[0] == 1, result.count)
        let size = cast(u64, Math.make16(buffer[1], buffer[2])) + 1
        if size > buffer.count - HeaderSize
        {
            fail InvalidFormatError{"LZMA2 stream ends inside a chunk"}
        }

        if size > maxOutputSize - result.count
        {
            fail OverflowError{}
        }

        result.add(buffer[HeaderSize until HeaderSize + size])
        return HeaderSize + size
    }

    // Decodes the LZMA chunk at the start of `buffer` into `result`, and returns the bytes it spans.
    mtd decodePacked(buffer: [..] const u8, maxOutputSize: u64, result: *Array!{u8})->u64 fail
    {
        // The control byte says how much of the state starts over.
        const ResetState      = 1_u8
        const ResetProperties = 2_u8
        const ResetDictionary = 3_u8
        let mode       = (buffer[0] >> 5) & 3
        let headerSize = mode >= ResetProperties ? 6_u64 : 5
        if buffer.count < headerSize
        {
            fail InvalidFormatError{"LZMA2 chunk header is invalid"}
        }

        let unpacked = ((cast(u64, buffer[0] & 0x1F) << 16) | Math.make16(buffer[1], buffer[2])) + 1
        let packed   = cast(u64, Math.make16(buffer[3], buffer[4])) + 1
        try .selectDictionary(mode == ResetDictionary, result.count)
        if mode >= ResetProperties
        {
            try .model.setProperties(buffer[5])
            if .model.lc + .model.lp > 4
            {
                fail InvalidFormatError{"LZMA2 properties are out of range"}
            }

            .hasProperties = true
        }
        else if not .hasProperties
        {
            fail InvalidFormatError{"LZMA2 stream has no properties"}
        }

        if mode >= ResetState
        {
            .model.reset()
        }

        if packed > buffer.count - headerSize
        {
            fail InvalidFormatError{"LZMA2 stream ends inside a chunk"}
        }

        if unpacked > maxOutputSize - result.count
        {
            fail OverflowError{}
        }

        var coder: RangeDecoder
        try coder.start(buffer[headerSize until headerSize + packed])
        let target = result.count + unpacked
        if try .model.decode(ref coder, result, .dictionaryStart, target) or result.count != target
        {
            fail InvalidFormatError{"LZMA2 chunk ends before its declared size"}
        }

        return headerSize + packed
    }
}

// Decodes the chunks of one LZMA2 stream from `buffer` and returns the bytes it spans.
public func decodeLzma2(buffer: [..] const u8, maxOutputSize: u64, result: *Array!{u8})->u64 fail
    where ends result
{
    var chunks: ChunkDecoder
    var at = 0_u64
    while at < buffer.count
    {
        let control = buffer[at]
        if not control
        {
            return at + 1
        }

        let chunk = buffer[at to]
        if control < 0x80
        {
            at += try chunks.copyStored(chunk, maxOutputSize, result)
        }
        else
        {
            at += try chunks.decodePacked(chunk, maxOutputSize, result)
        }
    }

    fail InvalidFormatError{"LZMA2 stream ends before its end marker"}
}
