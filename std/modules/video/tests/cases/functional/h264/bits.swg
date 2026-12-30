#global #[Swag.StrictSafety]

#global private

using Core

private func referenceCoeffToken(bits: *BitReader, table: u64)->u64
{
    let peek = bits.peek16()
    for index in 68_u64
    {
        let offset = table * 68 + index
        let length = cast(u32, H264.CoeffTokenLen[offset])
        if length and (peek >> (16 - length)) == cast(u32, H264.CoeffTokenBits[offset])
        {
            bits.skip(length)
            return index
        }
    }

    return 68
}

// Check each first-byte prefix with several suffixes, including truncated input.
#test
{
    var data: [2] u8
    for table in 4_u64
    {
        for prefix in 256_u64
        {
            data[0] = cast(u8, prefix)
            for suffix in [0_u8, 1, 0x55, 0xAA, 0xFE, 0xFF]
            {
                data[1] = suffix
                for length in 3_u64
                {
                    var expected: BitReader
                    var actual:   BitReader
                    expected.init(data[0 until length])
                    actual.init(data[0 until length])
                    let reference = referenceCoeffToken(ref expected, table)
                    let result    = H264.matchCoeffToken(ref actual, table)
                    Swag.require(result == reference)
                    Swag.require(actual.bitPos == expected.bitPos and actual.overran == expected.overran)
                }
            }
        }
    }
}

// The prefix lookup also uses the bits at the reader's current alignment.
#test
{
    var data: [3] u8
    for table in 4_u64
    {
        for seed in 256_u64
        {
            data[0] = cast(u8, seed)
            data[1] = cast(u8, ((seed * 73) & 255))
            data[2] = cast(u8, ((seed * 151) & 255))
            for position in 8_u32
            {
                var expected: BitReader
                var actual:   BitReader
                expected.init(data)
                actual.init(data)
                expected.skip(position)
                actual.skip(position)
                let reference = referenceCoeffToken(ref expected, table)
                let result    = H264.matchCoeffToken(ref actual, table)
                Swag.require(result == reference)
                Swag.require(actual.bitPos == expected.bitPos and actual.overran == expected.overran)
            }
        }
    }
}

private func referenceMoreData(bits: *const BitReader)->bool
{
    if bits.overran or bits.bitPos >= bits.data.count * 8
    {
        return false
    }

    var last = bits.data.count * 8
    while last > bits.bitPos
    {
        last -= 1
        if (bits.data[last >> 3] >> cast(u32, (7 - (last & 7)))) & 1
        {
            break
        }
    }

    return last > bits.bitPos
}

private func assertMoreData(data: [..] const u8)
{
    for position in data.count * 8 + 1
    {
        var bits: BitReader
        bits.init(data)
        bits.skip(cast(u32, position))
        let expected = referenceMoreData(ref bits)
        let actual   = bits.moreData()
        Swag.require(actual == expected)
        Swag.require(bits.bitPos == position and not bits.overran)
        bits.overran = true
        Swag.require(not bits.moreData())
        Swag.require(bits.bitPos == position and bits.overran)
    }
}

// The trailing stop bit is found at every bit position, including all-zero tails.
#test
{
    var bytes: [4] u8
    for seed in 256_u32
    {
        for index in 4
        {
            bytes[index] = cast(u8, ((seed * (2 * index + 1) + index * 13) & 255))
        }

        for length in 5_u64
        {
            assertMoreData(bytes[0 until length])
        }
    }

    for bit in 32_u64
    {
        for index in 4
        {
            bytes[index] = 0
        }

        bytes[bit / 8] = cast(u8, (1 << (7 - bit % 8)))
        assertMoreData(bytes)
    }
}

private func referenceUe(bits: *BitReader)->u32
{
    var zeros = 0_u32
    while not bits.bit()
    {
        zeros += 1
        if zeros > 31 or bits.overran
        {
            bits.overran = true
            return 0
        }
    }

    var suffix = 0_u32
    for _ in zeros
    {
        suffix = (suffix << 1) | bits.bit()
    }

    return zeros ? (1_u32 << zeros) - 1 + suffix : 0
}

private func assertExpGolomb(data: [..] const u8)
{
    for position in data.count * 8 + 1
    {
        var expected: BitReader
        var actual:   BitReader
        expected.init(data)
        actual.init(data)
        expected.skip(cast(u32, position))
        actual.skip(cast(u32, position))
        let value = referenceUe(ref expected)
        let read  = actual.ue()
        Swag.require(read == value)
        Swag.require(actual.bitPos == expected.bitPos and actual.overran == expected.overran)
    }
}

// Exp-Golomb reads preserve values and overrun state at every alignment and boundary.
#test
{
    var bytes: [5] u8
    for seed in 32_u32
    {
        for i in 5
        {
            bytes[i] = cast(u8, ((seed * 53 + i * 79) & 255))
        }

        for length in 6_u64
        {
            assertExpGolomb(bytes[0 until length])
        }
    }

    for position in 40_u64
    {
        for i in 5
        {
            bytes[i] = 0
        }

        bytes[position / 8] = cast(u8, (1 << (7 - position % 8)))
        for length in 6_u64
        {
            assertExpGolomb(bytes[0 until length])
        }
    }
}

private func assertBitReads(data: [..] const u8)
{
    for position in data.count * 8 + 1
    {
        var peekReference: BitReader
        var peekReader:    BitReader
        peekReference.init(data)
        peekReader.init(data)
        peekReference.skip(cast(u32, position))
        peekReader.skip(cast(u32, position))
        var peekValue = 0_u32
        for _ in 16
        {
            peekValue = (peekValue << 1) | peekReference.bit()
        }

        let peek = peekReader.peek16()
        Swag.require(peek == peekValue)
        Swag.require(peekReader.bitPos == position and not peekReader.overran)

        for count in 33_u32
        {
            var expected: BitReader
            var actual:   BitReader
            expected.init(data)
            actual.init(data)
            expected.skip(cast(u32, position))
            actual.skip(cast(u32, position))

            var value = 0_u32
            for _ in count
            {
                value = (value << 1) | expected.bit()
            }

            let read = actual.read(count)
            Swag.require(read == value)
            Swag.require(actual.bitPos == expected.bitPos and actual.overran == expected.overran)
        }
    }
}

// Multi-bit reads agree with individual reads at every alignment and truncated boundary.
#test
{
    let bytes: [10] u8 = [0x93, 0x02, 0xD7, 0x61, 0xFC, 0x35, 0x18, 0x80, 0x4D, 0xA2]
    for length in 11_u64
    {
        assertBitReads(bytes[0 until length])
    }

    var unaligned: [18] u8
    for offset in 8_u64
    {
        for index in 10_u64
        {
            unaligned[offset + index] = bytes[index]
        }

        assertBitReads(unaligned[offset until offset + 10])
    }
}

func referenceUnescapeRbsp(data: [..] const u8)->Array!{u8}
{
    var result: #returntype
    var zeros = 0_u32
    for value in data
    {
        if zeros >= 2 and value == 3
        {
            zeros = 0
            continue
        }

        zeros = value == 0 ? zeros + 1 : 0
        result.add(value)
    }

    return result
}

func assertRbspUnescape(data: [..] const u8)
{
    let expected = referenceUnescapeRbsp(data)
    var actual: Array!{u8}
    unescapeRbsp(ref actual, data)
    Swag.require(actual.count == expected.count)
    Swag.require(Slice.equals(actual.toSlice(), expected.toSlice()))
}

// Compare boundary offsets and output against a scalar unescaper.
private func assertRbspBounds(data: [..] const u8, bounds: [..] const u64)
{
    var expected:  Array!{u8}
    var positions: Array!{u64}
    var boundary = 0_u64
    var zeros    = 0_u32
    for index in data.count
    {
        while boundary < bounds.count and bounds[boundary] <= index
        {
            positions.add(expected.count)
            boundary += 1
        }

        let value = data[index]
        if zeros >= 2 and value == 3
        {
            zeros = 0
            continue
        }

        zeros = value == 0 ? zeros + 1 : 0
        expected.add(value)
    }

    while boundary < bounds.count
    {
        positions.add(expected.count)
        boundary += 1
    }

    var actual: Array!{u8}
    var actualPositions: Array!{u64}
    unescapeRbspWithBounds(ref actual, data, bounds, ref actualPositions)
    Swag.require(Slice.equals(actual.toSlice(), expected.toSlice()))
    Swag.require(Slice.equals(actualPositions.toSlice(), positions.toSlice()))
}

// Exercise copied blocks, duplicate boundaries, escapes, and zero runs across block edges.
#test
{
    for length in 81_u64
    {
        var bytes: [80] u8
        for index in length
        {
            bytes[index] = cast(u8, ((index * 37 + length * 13) & 255))
        }

        for split in length + 1
        {
            let bounds: [5] u64 = [0, split, split, length, length + 1]
            assertRbspBounds(bytes[0 until length], bounds)
        }

        for escape in 2_u64 until length
        {
            bytes[escape - 2] = 0
            bytes[escape - 1] = 0
            bytes[escape]     = 3
            let bounds: [6] u64 = [0, escape - 2, escape - 1, escape, escape + 1, length]
            assertRbspBounds(bytes[0 until length], bounds)
            bytes[escape - 2] = 7
            bytes[escape - 1] = 11
            bytes[escape]     = 13
        }
    }

    var zeros: [65] u8
    zeros[64] = 3
    let boundaries: [5] u64 = [15, 16, 31, 32, 64]
    assertRbspBounds(zeros, boundaries)
}

// Exercise every vector alignment and tail, with the escape triplet at every possible byte.
#test
{
    for alignment in 16_u64
    {
        for length in 81_u64
        {
            var storage: Array!{u8}
            storage.resize(alignment + length + 1)
            let data = storage.toSlice()[alignment until alignment + length]
            for index in length
            {
                data[index] = cast(u8, ((index * 37 + 11) & 255))
            }

            assertRbspUnescape(data)

            for escape in 2_u64 until length
            {
                data[escape - 2] = 0
                data[escape - 1] = 0
                data[escape]     = 3
                assertRbspUnescape(data)
                data[escape - 2] = 17
                data[escape - 1] = 29
                data[escape]     = 43
            }
        }
    }

    const Repeated = [0_u8, 0, 3, 0, 0, 3, 0, 0, 0, 3, 1]
    assertRbspUnescape(Repeated)
}

// Compare the lossless NAL writer at the packed threshold and every possible escape position.
#test
{
    var expected, actual: Array!{u8}

    func compare(payload: [..] const u8, expected, actual: *Array!{u8})
        where ends expected.buffer
        where expected.buffer apart from actual, payload
        where ends actual.buffer
        where actual.buffer apart from expected, payload
    {
        expected.clear()
        actual.clear()
        expected.add(7_u8)
        actual.add(7_u8)
        H264.appendEncoderNal(expected, 0x65, payload)
        H264.appendLosslessEncoderNal(actual, 0x65, payload)
        Swag.require(Slice.equals(actual.toSlice(), expected.toSlice()))
    }

    const Lengths = [127_u64, 128, 129, 143, 144, 145, 159, 160, 161]
    for length in Lengths
    {
        var storage: [161] u8
        let payload = storage[until length]
        compare(payload, ref expected, ref actual)
        for index in length
        {
            payload[index] = 127
        }

        for index in 2_u64 until length
        {
            payload[index - 2] = 0
            payload[index - 1] = 0
            for value in 5_u8
            {
                payload[index] = value
                compare(payload, ref expected, ref actual)
            }

            payload[index - 2] = 127
            payload[index - 1] = 127
            payload[index]     = 127
        }
    }
}

// A second level crosses the short-prefix boundary with a one-bit suffix.
#test
{
    const Blocks: [2, 3] u8 = [[0x07, 0x80, 0x3E], [0x07, 0x80, 0x17]]
    const Expected = [-10_s16, 11]
    for index in cast(u32, Expected.count)
    {
        var bits:         BitReader
        var coefficients: [16] s16
        bits.init(Blocks[index])
        let count = expect H264.residualCavlc!{16}(ref bits, 0, coefficients[0 until 16])
        Swag.require(count == 2 and bits.bitPos == 23 + index and not bits.overran)
        Swag.require(coefficients[0] == Expected[index] and coefficients[1] == 2)
        for position in 2_u64 until coefficients.count
        {
            Swag.require(coefficients[position] == 0)
        }
    }

    // At this alignment the stop bit is the final available bit.
    let truncated = [0x00_u8, 0x3C, 0x01]
    var bits:         BitReader
    var coefficients: [16] s16
    bits.init(truncated)
    bits.skip(5)
    requireError(try H264.residualCavlc!{16}(ref bits, 0, coefficients[0 until 16]), Core.Errors.InvalidFormatError)
    Swag.require(bits.overran and bits.bitPos == 24)
}
