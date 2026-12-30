#global #[Swag.StrictSafety, Swag.NeverLocks]
#global namespace Compress.Zstd
#global internal

using Core.Errors

struct HuffmanTable
{
    // The width occupies the high byte of each decoded symbol.
    private entries: [2048] u16
    private pairs:   Array!{u32}
    log: u32
}

impl HuffmanTable
{
    const PairLog       = 11_u32
    const PairCount     = 1_u32 << PairLog
    const PairMask      = PairCount - 1
    const PairThreshold = 2048_u64

    // Reads the weights of all symbols but the last, and returns their number and packed size.
    private func readWeights(weights: [..] u8, source: [..] const u8)->struct { count: u32, consumed: u64 } fail
    {
        let header = cast(u32, source[0])
        let bytes  = header >= 128 ? ((header - 127 + 1) >> 1) : header
        if bytes > source.count - 1 or not bytes
        {
            fail InvalidFormatError{"truncated Zstandard Huffman description"}
        }

        let encoded = source[1 until 1 + bytes]
        var count   = 0_u32
        if header >= 128
        {
            count = header - 127
            for index in count
            {
                let packed = encoded[index >> 1]
                weights[index] = (index & 1) ? packed & 15 : packed >> 4
            }
        }
        else
        {
            var table: FseTable
            let offset = try table.read(encoded, 11, 6)
            var bits:  ReverseBits
            try bits.init(encoded[offset to])
            var state0 = try bits.read(table.log)
            var state1 = try bits.read(table.log)
            for
            {
                if count == 255
                {
                    fail InvalidFormatError{"too many Zstandard Huffman weights"}
                }

                let entry = table.entries[state0]
                weights[count] = entry.symbol
                count += 1
                if entry.bits > bits.remaining
                {
                    if count == 255
                    {
                        fail InvalidFormatError{"too many Zstandard Huffman weights"}
                    }

                    weights[count] = table.entries[state1].symbol
                    count += 1
                    break
                }

                let next = cast(u32, entry.base) + (try bits.read(entry.bits))
                state0 = state1
                state1 = next
            }
        }

        return {count: count, consumed: 1 + bytes}
    }

    mtd read(source: [..] const u8)->u64 fail
        where ends .pairs
    {
        if not source.count
        {
            fail InvalidFormatError{"missing Zstandard Huffman description"}
        }

        var weights: [256] u8
        let {count: described, consumed} = try readWeights(weights, source)

        var count = described
        var counts: [12] u32
        var sum   = 0_u32
        for index in count
        {
            let weight = weights[index]
            if weight > 11
            {
                fail InvalidFormatError{"invalid Zstandard Huffman weight"}
            }

            if weight
            {
                sum += 1_u32 << (weight - 1)
                counts[weight] += 1
            }
        }

        if not sum or sum >= 2048
        {
            fail InvalidFormatError{"invalid Zstandard Huffman weight total"}
        }

        let log     = 32 - Math.leadingZeros(sum)
        let missing = (1_u32 << log) - sum
        if missing & (missing - 1)
        {
            fail InvalidFormatError{"invalid final Zstandard Huffman weight"}
        }

        let finalWeight = 32 - Math.leadingZeros(missing)
        weights[count]      = cast(u8, finalWeight)
        counts[finalWeight] += 1
        count += 1

        // Compute each weight bucket once, then fill it in symbol order.
        var positions: [12] u32
        var next = 0_u32
        for weight in 1 to log
        {
            positions[weight] = next
            next += counts[weight] << (weight - 1)
        }

        for symbol in count
        {
            let weight = cast(u32, weights[symbol])
            if not weight
            {
                continue
            }

            let span  = 1_u32 << (weight - 1)
            let slot  = positions[weight]
            let entry = cast(u16, symbol | ((log + 1 - weight) << 8))
            if span == 1
            {
                .entries[slot] = entry
            }
            else if span == 2
            {
                Slice.storeAt(.entries, slot, cast(u32, entry) * 0x0001_0001_u32)
            }
            else
            {
                let pattern = cast(u64, entry) * 0x0001_0001_0001_0001_u64
                for index in span / 4
                {
                    Slice.storeAt(.entries, slot + index * 4, pattern)
                }
            }

            positions[weight] += span
        }

        .pairs.clear()
        .log = log
        return consumed
    }

    #[Swag.Inline]
    private mtd const decodeFullByte(bits: *ReverseBits, width, mask: u32)->u8
    {
        let entry = .entries[bits.peekFull(width, mask)]
        bits.remaining -= (entry >> 8)
        return cast #wrap (u8, entry)
    }

    #[Swag.Inline]
    private mtd const decodeByte(bits: *ReverseBits, mask: u32)->u8 fail
    {
        let entry = .entries[bits.peekPadded(.log, mask)]
        if (entry >> 8) > bits.remaining
        {
            fail InvalidFormatError{"truncated Zstandard Huffman literals"}
        }

        bits.remaining -= (entry >> 8)
        return cast #wrap (u8, entry)
    }

    mtd const decode(output: [..] u8, source: [..] const u8) fail
    {
        var bits: ReverseBits
        try bits.init(source)
        let mask = (1_u32 << .log) - 1
        for index in output.count
        {
            output[index] = try .decodeByte(ref bits, mask)
        }

        if bits.remaining
        {
            fail InvalidFormatError{"unused Zstandard Huffman literal bits"}
        }
    }

    private mtd preparePairs()
    {
        if .pairs.count
        {
            return
        }

        // A prefix can decode two symbols if both fit within the lookup width.
        let extra = PairLog - .log
        .pairs.resize(PairCount)
        for index in PairCount
        {
            let first      = cast(u32, .entries[index >> extra])
            var bits       = first >> 8
            var word       = first & 255
            let rest       = (index << bits) & PairMask
            let second     = cast(u32, .entries[rest >> extra])
            let secondBits = second >> 8
            var bytes      = 1_u32
            if bits + secondBits <= PairLog
            {
                bits  += secondBits
                word  |= (second & 255) << 8
                bytes = 2
            }

            .pairs[index] = word | (bits << 16) | (bytes << 24)
        }
    }

    #[Swag.Inline]
    private mtd const decodePair(bits: *ReverseBits, output: [..] u8, at: u64)->u64
    {
        let entry = .pairs[bits.peekFull(PairLog, PairMask)]

        // The caller has room for two bytes even if this prefix produces one.
        Math.writeLittleEndian!{u16}(output, at, cast #wrap (u16, entry))
        bits.remaining -= (entry >> 16) & 255
        return entry >> 24
    }

    private mtd const decodePairs(bits: *[4] ReverseBits, output: [..] u8, segment, common: u64)->[4] u64
    {
        let output0 = output[until segment]
        let output1 = output[segment until 2 * segment]
        let output2 = output[2 * segment until 3 * segment]
        let output3 = output[3 * segment until]
        var at0, at1, at2, at3: u64
        for
        {
            let available = Math.min(Math.min((deref bits)[0].remaining, (deref bits)[1].remaining),
                                     Math.min((deref bits)[2].remaining, (deref bits)[3].remaining))
            let first  = Math.min(segment - at0, segment - at1)
            let second = Math.min(segment - at2, common - at3)
            let groups = Math.min(Math.min(first, second) / 2, cast(u64, available / PairLog))
            if not groups
            {
                break
            }

            for _ in groups
            {
                at0 += .decodePair(ref (deref bits)[0], output0, at0)
                at1 += .decodePair(ref (deref bits)[1], output1, at1)
                at2 += .decodePair(ref (deref bits)[2], output2, at2)
                at3 += .decodePair(ref (deref bits)[3], output3, at3)
            }
        }

        return [at0, at1, at2, at3]
    }

    mtd decodeFour(output: [..] u8, source: [..] const u8) fail
        where ends .pairs
    {
        let segment = (output.count + 3) / 4
        if source.count < 6 or segment * 3 > output.count
        {
            fail InvalidFormatError{"invalid Zstandard Huffman jump table"}
        }

        var bits: [4] ReverseBits
        var cursor = 6_u64
        for stream in 3
        {
            let size = readLittle(source[stream * 2 until], 2)
            if size > source.count - cursor
            {
                fail InvalidFormatError{"truncated Zstandard Huffman stream"}
            }

            try bits[stream].init(source[cursor until cursor + size])
            cursor += size
        }

        try bits[3].init(source[cursor to])

        let common = output.count - segment * 3
        let width  = .log
        let mask   = (1_u32 << width) - 1
        var decoded: [4] u64
        if output.count >= PairThreshold
        {
            .preparePairs()
            decoded = .decodePairs(ref bits, output, segment, common)
        }
        else
        {
            let output0  = output[until segment]
            let output1  = output[segment until 2 * segment]
            let output2  = output[2 * segment until 3 * segment]
            let output3  = output[3 * segment until]
            var position = 0_u64
            while position < common
            {
                // Bound the run by the longest code that any stream can consume per symbol.
                let firstPair  = Math.min(bits[0].remaining, bits[1].remaining)
                let secondPair = Math.min(bits[2].remaining, bits[3].remaining)
                let run        = cast(u64, Math.min(firstPair, secondPair) / width)
                if not run
                {
                    break
                }

                let end = position + Math.min(run, common - position)
                for index in position until end
                {
                    output0[index] = .decodeFullByte(ref bits[0], width, mask)
                    output1[index] = .decodeFullByte(ref bits[1], width, mask)
                    output2[index] = .decodeFullByte(ref bits[2], width, mask)
                    output3[index] = .decodeFullByte(ref bits[3], width, mask)
                }

                position = end
            }

            decoded = [position, position, position, position]
        }

        for stream in 4_u32
        {
            let end   = stream == 3 ? common : segment
            let start = output[stream * segment until]
            for index in decoded[stream] until end
            {
                start[index] = try .decodeByte(ref bits[stream], mask)
            }
        }

        for stream in bits where stream.remaining
        {
            fail InvalidFormatError{"unused Zstandard Huffman literal bits"}
        }
    }
}

struct LiteralDecoder
{
    table:  HuffmanTable
    buffer: Array!{u8}
}

impl LiteralDecoder
{
    mtd decode(source: [..] const u8, limit: u64)->struct { literals: [..] const u8, consumed: u64 } fail
        where result from me or source
        where ends .table.pairs
        where ends .buffer
    {
        if not source.count
        {
            fail InvalidFormatError{"missing Zstandard literal section"}
        }

        let kind   = source[0] & 3
        let format = (source[0] >> 2) & 3
        if kind < 2
        {
            let headerSize = format & 1 ? (format == 1 ? 2_u32 : 3) : 1_u32
            if headerSize > source.count
            {
                fail InvalidFormatError{"truncated Zstandard literal header"}
            }

            let size   = readLittle(source, headerSize) >> (headerSize == 1 ? 3 : 4)
            let stored = kind == 0 ? size : 1
            if size > limit or stored > source.count - headerSize
            {
                fail InvalidFormatError{"Zstandard literals exceed the block size"}
            }

            if kind == 0
            {
                return {literals: source[headerSize until headerSize + size], consumed: headerSize + size}
            }

            #[Swag.Trusted("The next line writes all the bytes")]
            {
                .buffer.resizeUninitialized(size)
            }

            Slice.fill(.buffer.toSlice(), source[headerSize])
            return {literals: .buffer.toSlice(), consumed: headerSize + 1}
        }

        let headerSize = format < 2 ? 3_u32 : cast(u32, format + 2)
        if headerSize > source.count
        {
            fail InvalidFormatError{"truncated Zstandard Huffman literal header"}
        }

        let width  = 10 + (headerSize - 3) * 4
        let header = readLittle(source, headerSize)
        let size   = (header >> 4) & ((1_u64 << width) - 1)
        let stored = header >> (4 + width)
        if size > limit or stored > source.count - headerSize
        {
            fail InvalidFormatError{"Zstandard Huffman literals exceed the block size"}
        }

        let encoded = source[headerSize until headerSize + stored]
        var streams = 0_u64
        if kind == 2
        {
            streams = try .table.read(encoded)
        }
        else if not .table.log
        {
            fail InvalidFormatError{"Zstandard literal section repeats a missing table"}
        }

        #[Swag.Trusted("The table decodes every byte or fails, and nothing reads the literals after a failure")]
        {
            .buffer.resizeUninitialized(size)
        }

        if format == 0
        {
            try .table.decode(.buffer.toSlice(), encoded[streams to])
        }
        else
        {
            try .table.decodeFour(.buffer.toSlice(), encoded[streams to])
        }

        return {literals: .buffer.toSlice(), consumed: headerSize + stored}
    }
}
