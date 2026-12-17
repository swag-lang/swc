#global namespace Compress.Lzma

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
    mtd setProperties(lc, lp, pb: u32) fail
    {
        if lc > 8 or lp > 4 or pb > 4
        {
            fail InvalidFormatError{"LZMA properties are out of range"}
        }

        .lc = lc
        .lp = lp
        .pb = pb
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

    // Decodes symbols into `output` until it holds `target` bytes, or until the end marker.
    // Returns whether the end marker was met.
    mtd decode(coder: *RangeDecoder, output: *Array!{u8}, dictionaryStart, target: u64)->bool fail
    {
        let positionMask = (1_u32 << .pb) - 1
        let literalMask  = (1_u32 << .lp) - 1
        while output.count < target
        {
            let position      = cast(u32, output.count - dictionaryStart)
            let positionState = position & positionMask
            if try coder.bit(ref .probabilities, IsMatchAt + (.state << 4) + positionState) == 0
            {
                let previous = output.count > dictionaryStart ? cast(u32, output[output.count - 1]) : 0
                let literal  = ((position & literalMask) << .lc) + (previous >> (8 - .lc))
                let base     = cast(u64, LiteralAt) + 0x300_u64 * cast(u64, literal)
                var symbol   = 1_u32
                if .state >= 7
                {
                    if cast(u64, .rep0) >= output.count - dictionaryStart
                    {
                        fail InvalidFormatError{"LZMA match refers before the dictionary"}
                    }

                    var matched = cast(u32, output[output.count - cast(u64, .rep0) - 1])
                    var offset  = 0x100_u32
                    while symbol < 0x100
                    {
                        matched <<= 1
                        let matchBit = matched & offset
                        let value    = try coder.bit(ref .probabilities, base + cast(u64, offset + matchBit + symbol))
                        symbol = (symbol << 1) | value
                        if value == 0
                        {
                            offset &= ~matchBit
                        }
                        else
                        {
                            offset &= matchBit
                        }
                    }
                }
                else
                {
                    while symbol < 0x100
                    {
                        symbol = (symbol << 1) | (try coder.bit(ref .probabilities, base + cast(u64, symbol)))
                    }
                }

                output.add(cast(u8, symbol & 0xFF))
                if .state < 4
                {
                    .state = 0
                }
                else if .state < 10
                {
                    .state -= 3
                }
                else
                {
                    .state -= 6
                }

                continue
            }

            var length = 0_u32
            if try coder.bit(ref .probabilities, IsRepAt + .state) != 0
            {
                if try coder.bit(ref .probabilities, IsRepG0At + .state) == 0
                {
                    if try coder.bit(ref .probabilities, IsRep0LongAt + (.state << 4) + positionState) == 0
                    {
                        if cast(u64, .rep0) >= output.count - dictionaryStart
                        {
                            fail InvalidFormatError{"LZMA match refers before the dictionary"}
                        }

                        .state = .state < 7 ? 9 : 11
                        output.add(output[output.count - cast(u64, .rep0) - 1])
                        continue
                    }
                }
                else
                {
                    var distance = 0_u32
                    if try coder.bit(ref .probabilities, IsRepG1At + .state) == 0
                    {
                        distance = .rep1
                    }
                    else
                    {
                        if try coder.bit(ref .probabilities, IsRepG2At + .state) == 0
                        {
                            distance = .rep2
                        }
                        else
                        {
                            distance = .rep3
                            .rep3    = .rep2
                        }

                        .rep2 = .rep1
                    }

                    .rep1 = .rep0
                    .rep0 = distance
                }

                length = try .length(coder, RepLenAt, positionState)
                .state = .state < 7 ? 8 : 11
            }
            else
            {
                .rep3  = .rep2
                .rep2  = .rep1
                .rep1  = .rep0
                length = try .length(coder, LenCoderAt, positionState)
                .state = .state < 7 ? 7 : 10
                let lengthState = Math.min(length - 2, 3)
                let slot        = try coder.tree(ref .probabilities, PosSlotAt + (lengthState << 6), 6)
                if slot < 4
                {
                    .rep0 = slot
                }
                else
                {
                    let direct = (slot >> 1) - 1
                    .rep0 = (2 | (slot & 1)) << direct
                    if slot < 14
                    {
                        .rep0 += try coder.reverseTree(ref .probabilities, cast(u64, SpecPosAt + .rep0) - cast(u64, slot) - 1, direct)
                    }
                    else
                    {
                        .rep0 += (try coder.direct(direct - 4)) << 4
                        .rep0 += try coder.reverseTree(ref .probabilities, AlignAt, 4)
                    }
                }

                if .rep0 == 0xFFFF_FFFF
                {
                    return true
                }
            }

            if cast(u64, .rep0) >= output.count - dictionaryStart
            {
                fail InvalidFormatError{"LZMA match refers before the dictionary"}
            }

            if cast(u64, length) > target - output.count
            {
                fail InvalidFormatError{"LZMA match runs past the declared size"}
            }

            var source = output.count - cast(u64, .rep0) - 1
            for length
            {
                output.add(output[source])
                source += 1
            }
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
    if properties.count < 5 or properties[0] >= 225
    {
        fail InvalidFormatError{"LZMA properties are invalid"}
    }

    if outputSize > maxOutputSize
    {
        fail OverflowError{}
    }

    var model: Model
    let packed = cast(u32, properties[0])
    try model.setProperties(packed % 9, (packed / 9) % 5, packed / 45)
    if model.lc + model.lp > 12
    {
        fail InvalidFormatError{"LZMA properties are out of range"}
    }

    model.reset()
    var result: #returntype
    result.reserve(Math.min(outputSize, 1 << 26))
    var coder = RangeDecoder{}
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

// Decodes the chunks of one LZMA2 stream from `buffer` and returns the bytes it spans.
public func decodeLzma2(buffer: [..] const u8, maxOutputSize: u64, result: *Array!{u8})->u64 fail
{
    var model: Model
    var at = 0_u64
    var dictionaryStart = result.count
    var needDictionary  = true
    var needProperties  = true
    while true
    {
        if at >= buffer.count
        {
            fail InvalidFormatError{"LZMA2 stream ends before its end marker"}
        }

        let control = cast(u32, buffer[at])
        at += 1
        if control == 0
        {
            return at
        }

        if control < 0x80
        {
            if control > 2 or at + 2 > buffer.count
            {
                fail InvalidFormatError{"LZMA2 chunk header is invalid"}
            }

            let size = ((cast(u64, buffer[at]) << 8) | cast(u64, buffer[at + 1])) + 1
            at += 2
            if control == 1
            {
                dictionaryStart = result.count
                needDictionary  = false
            }
            else if needDictionary
            {
                fail InvalidFormatError{"LZMA2 stream does not start with a dictionary reset"}
            }

            if at + size > buffer.count
            {
                fail InvalidFormatError{"LZMA2 stream ends inside a chunk"}
            }

            if size > maxOutputSize - result.count
            {
                fail OverflowError{}
            }

            result.add(buffer[at until at + size])
            at += size
            continue
        }

        if at + 4 > buffer.count
        {
            fail InvalidFormatError{"LZMA2 chunk header is invalid"}
        }

        let unpacked = (((cast(u64, control) & 0x1F) << 16) | (cast(u64, buffer[at]) << 8) | cast(u64, buffer[at + 1])) + 1
        let packed   = ((cast(u64, buffer[at + 2]) << 8) | cast(u64, buffer[at + 3])) + 1
        at += 4
        let mode = (control >> 5) & 3
        if mode == 3
        {
            dictionaryStart = result.count
            needDictionary  = false
        }
        else if needDictionary
        {
            fail InvalidFormatError{"LZMA2 stream does not start with a dictionary reset"}
        }

        if mode >= 2
        {
            if at >= buffer.count
            {
                fail InvalidFormatError{"LZMA2 chunk header is invalid"}
            }

            let value = cast(u32, buffer[at])
            at += 1
            if value >= 225
            {
                fail InvalidFormatError{"LZMA2 properties are invalid"}
            }

            try model.setProperties(value % 9, (value / 9) % 5, value / 45)
            if model.lc + model.lp > 4
            {
                fail InvalidFormatError{"LZMA2 properties are out of range"}
            }

            needProperties = false
        }
        else if needProperties
        {
            fail InvalidFormatError{"LZMA2 stream has no properties"}
        }

        if mode >= 1
        {
            model.reset()
        }

        if at + packed > buffer.count
        {
            fail InvalidFormatError{"LZMA2 stream ends inside a chunk"}
        }

        if unpacked > maxOutputSize - result.count
        {
            fail OverflowError{}
        }

        var coder = RangeDecoder{}
        try coder.start(buffer[at until at + packed])
        let target = result.count + unpacked
        if try model.decode(ref coder, result, dictionaryStart, target) or result.count != target
        {
            fail InvalidFormatError{"LZMA2 chunk ends before its declared size"}
        }

        at += packed
    }

    return at
}
