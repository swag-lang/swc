#global namespace Compress.Zstd
#global #[Swag.StrictSafety, Swag.NeverLocks]
#global internal

private const MaxBits  = 11_u32
private const CodeMask = (1_u32 << MaxBits) - 1

// One fixed distribution encodes the complete weight alphabet. Its table log is six.
private const WeightDistribution: [12] s16 = [22, 10, 6, 6, 4, 4, 3, 3, 2, 2, 1, 1]
private const WeightEncoding = #run prepareEncoding!{12, 64}(WeightDistribution, 6)

struct HuffmanEncoder
{
    private lengths: [256] u8
    private entries: [256] u16
    private encoded: Array!{u8}
}

#[Swag.Inline]
private func takeNode(nodes: [..] const u32, leaves, count: u32, leafAt, branchAt: *u32)->u32
{
    if deref leafAt < leaves and (deref branchAt == count or nodes[deref leafAt] <= nodes[deref branchAt])
    {
        let index = deref leafAt
        deref leafAt += 1
        return index
    }

    let index = deref branchAt
    deref branchAt += 1
    return index
}

private func countLiterals(counts: [..] u32, input: [..] const u8)
{
    var cursor = 0_u64
    if input.count >= 2048
    {
        // Separate the counters for neighboring bytes.
        var lanes: [3, 256] u32
        let end = input.count & ~3_u64
        while cursor < end
        {
            counts[input[cursor]]       += 1
            lanes[0, input[cursor + 1]] += 1
            lanes[1, input[cursor + 2]] += 1
            lanes[2, input[cursor + 3]] += 1
            cursor += 4
        }

        for symbol in 256
        {
            counts[symbol] += lanes[0, symbol] + lanes[1, symbol] + lanes[2, symbol]
        }
    }

    for index in cursor until input.count
    {
        counts[input[index]] += 1
    }
}

impl HuffmanEncoder
{
    private mtd makeCodes(input: [..] const u8)->struct { width: u32, lastSymbol: u32 }
    {
        var counts: [256] u32
        countLiterals(counts, input)

        var nodes: [511] u32
        var leaves     = 0_u32
        var lastSymbol = 0_u32
        for symbol in counts.count where counts[symbol]
        {
            nodes[leaves] = (counts[symbol] << 8) | cast(u32, symbol)
            leaves        += 1
            lastSymbol    = cast(u32, symbol)
        }

        if leaves < 2
        {
            return {width: 0, lastSymbol: 0}
        }

        Slice.sort(nodes[until leaves])
        var symbols: [256] u8
        for index in leaves
        {
            symbols[index] = cast #wrap (u8, nodes[index])
            nodes[index]   >>= 8
        }

        // The sorted leaves and the newly merged branches are two ordered queues.
        var parents: [511] u16
        var leafAt   = 0_u32
        var branchAt = leaves
        var count    = leaves
        while count < leaves * 2 - 1
        {
            let left  = takeNode(nodes, leaves, count, ref leafAt, ref branchAt)
            let right = takeNode(nodes, leaves, count, ref leafAt, ref branchAt)
            nodes[count]   = nodes[left] + nodes[right]
            parents[left]  = cast(u16, count)
            parents[right] = cast(u16, count)
            count          += 1
        }

        var depths: [511] u8
        for index in count - 1
        {
            let node = count - 2 - index
            depths[node] = depths[parents[node]] + 1
        }

        const Slots = 1_u32 << MaxBits
        var countsByLength: [MaxBits + 1] u32
        var width = 0_u32
        var used  = 0_u32
        for index in leaves
        {
            let depth = Math.min(cast(u32, depths[index]), MaxBits)
            countsByLength[depth] += 1
            width = Math.max(width, depth)
            used  += 1_u32 << (MaxBits - depth)
        }

        // Splitting a shorter code and deleting one longest code frees one slot.
        // This restores the prefix sum without changing the number of symbols.
        while used > Slots
        {
            var depth = MaxBits - 1
            while not countsByLength[depth]
            {
                depth -= 1
            }

            countsByLength[depth]     -= 1
            countsByLength[depth + 1] += 2
            countsByLength[MaxBits]   -= 1
            used -= 1
        }

        Slice.clear(.lengths)
        var bits = 0_u32
        var leaf = 0_u32
        for index in width
        {
            let depth = width - index
            for _ in countsByLength[depth]
            {
                let symbol = symbols[leaf]
                .lengths[symbol] = cast(u8, depth)
                bits += counts[symbol] * depth
                leaf += 1
            }
        }

        if ((bits + 7) >> 3) + 16 >= input.count
        {
            return {width: 0, lastSymbol: 0}
        }

        // Compute the first canonical code of each width.
        var codes: [MaxBits + 1] u32
        var slot = 0_u32
        for index in width
        {
            let bits = width - index
            codes[bits] = slot >> index
            slot        += countsByLength[bits] << index
        }

        for symbol in lastSymbol + 1 where .lengths[symbol]
        {
            let bits = .lengths[symbol]
            .entries[symbol] = cast(u16, codes[bits] | (cast(u32, bits) << MaxBits))
            codes[bits]      += 1
        }

        return {width: width, lastSymbol: lastSymbol}
    }

    private mtd const weight(symbol, width: u32)->u32
    {
        let length = .lengths[symbol]
        return length ? width + 1 - length : 0
    }

    private mtd writeDescription(lastSymbol, width: u32)->bool
    {
        if lastSymbol <= 128
        {
            .encoded.add(cast(u8, 127 + lastSymbol))
            for index in (lastSymbol + 1) >> 1
            {
                let first = index * 2
                let high  = .weight(first, width) << 4
                let low   = first + 1 < lastSymbol ? .weight(first + 1, width) : 0
                .encoded.add(cast(u8, high | low))
            }

            return true
        }

        .encoded.add(0)
        var probabilities: ReverseWriter
        probabilities.write(ref .encoded, 1, 4)
        var remaining = 65_u32
        var threshold = 64_u32
        var count     = 7_u32
        for frequency in WeightDistribution
        {
            let actual  = cast(u32, frequency) + 1
            let maximum = 2 * threshold - 1 - remaining
            if actual < maximum
            {
                probabilities.write(ref .encoded, actual, count - 1)
            }
            else
            {
                let encoded = actual < threshold ? actual : actual + maximum
                probabilities.write(ref .encoded, encoded, count)
            }

            remaining -= cast(u32, frequency)
            while remaining < threshold
            {
                threshold >>= 1
                count     -= 1
            }
        }

        probabilities.flush(ref .encoded)

        var states:  [2] u32
        var weights: ReverseWriter
        for reverseIndex in lastSymbol
        {
            let symbol = lastSymbol - 1 - reverseIndex
            let lane   = symbol & 1
            let weight = .weight(symbol, width)
            if reverseIndex < 2
            {
                states[lane] = WeightEncoding.first[weight]
            }
            else
            {
                let next  = states[lane]
                let state = WeightEncoding.inverse[weight, next]
                let entry = WeightEncoding.entries[state]
                weights.write(ref .encoded, next - entry.base, entry.bits)
                states[lane] = state
            }
        }

        weights.write(ref .encoded, states[1], WeightEncoding.log)
        weights.write(ref .encoded, states[0], WeightEncoding.log)
        weights.finish(ref .encoded)

        let size = .encoded.count - 1
        if size >= 128
        {
            return false
        }

        .encoded[0] = cast(u8, size)
        return true
    }

    private mtd writeStream(input: [..] const u8)
    {
        var writer: ReverseWriter
        var cursor = input.count
        while cursor >= 2
        {
            cursor -= 2
            let first      = cast(u32, .entries[input[cursor + 1]])
            let second     = cast(u32, .entries[input[cursor]])
            let firstWidth = first >> MaxBits
            let pairWidth  = firstWidth + (second >> MaxBits)
            let pair       = (first & CodeMask) | ((second & CodeMask) << firstWidth)
            writer.write(ref .encoded, pair, pairWidth)
        }

        if cursor
        {
            let entry = .entries[input[0]]
            writer.write(ref .encoded, entry & CodeMask, entry >> MaxBits)
        }

        writer.finish(ref .encoded)
    }

    mtd write(output: *Array!{u8}, input: [..] const u8)->bool
        where ends .encoded
        where ends output
    {
        let codes = .makeCodes(input)
        if not codes.width
        {
            return false
        }

        .encoded.clear()
        if not .writeDescription(codes.lastSymbol, codes.width)
        {
            return false
        }

        let single = input.count < 256
        if single
        {
            .writeStream(input)
        }
        else
        {
            let segment = (input.count + 3) / 4
            let jump    = .encoded.count
            appendLittle(ref .encoded, 0, 6)
            for stream in 4_u32
            {
                let start  = stream * segment
                let end    = Math.min(start + segment, input.count)
                let before = .encoded.count
                .writeStream(input[start until end])
                if stream != 3
                {
                    let size = .encoded.count - before
                    .encoded[jump + stream * 2]     = Math.byteAt(size, 0)
                    .encoded[jump + stream * 2 + 1] = Math.byteAt(size, 1)
                }
            }
        }

        let stored     = .encoded.count
        let headerSize = input.count < 1024 and stored < 1024 ? 3_u32 : input.count < 16384 and stored < 16384 ? 4_u32 : 5_u32
        if stored + headerSize >= input.count
        {
            return false
        }

        let format = headerSize == 3 ? (single ? 0_u64 : 1_u64) : cast(u64, headerSize - 2)
        let width  = 10 + (headerSize - 3) * 4
        let header = (stored << (width + 4)) | (input.count << 4) | (format << 2) | 2
        appendLittle(output, header, headerSize)
        output.add(.encoded.toSlice())
        return true
    }
}
