//! Format: Joint Photographic Experts Group (JPEG) encoder component.
//! Role: Collect progressive scan symbols and derive bounded canonical Huffman codes.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Core

struct ProgressiveTokens
{
    values: Array!{u32}     // The words of the tape, then the ones that wait for a token.
    used:   u64             // Number of tokens on the tape.
    counts: [256] u32
}

impl ProgressiveTokens
{
    #[Swag.Inline]
    mtd add(symbol, suffix: u32)
        where ends .values
    {
        .counts[symbol] += 1
        if .used == .values.count
        {
            .values.resize(Math.max(.used * 2, 1024))
        }

        .values[.used] = (symbol << 16) | suffix
        .used += 1
    }

    // Returns the tokens in the order of the scan.
    mtd const tokens()->[..] const u32
        where result from .values => .values.toSlice()[until .used]
}

struct ProgressiveHuffmanTable
{
    counts: [16] u8
    values: [256] u8
    codes:  [256] u64
    size:   u32
}

impl Writer
{
    // Annex K shortens an overlong tree, then assigns canonical codes to the ordered symbols.
    func buildProgressiveHuffman!{IsAc: bool}(table: *ProgressiveHuffmanTable, first: [..] const u32, second: [..] const u32 = [])
    {
        const Dummy = 256
        var weights: [513] u32
        var parents: [513] u32
        var leaves = 1_u32
        for symbol in 256
        {
            let count = first[symbol] + (second.count ? second[symbol] : 0)
            weights[symbol] = count
            leaves += cast(u32, count != 0)
        }

        // The extra leaf reserves the all-ones code for byte-boundary padding.
        weights[Dummy] = 1
        var nodes = 257_u32
        for _ in leaves - 1
        {
            var firstIndex, secondIndex: u32
            var firstWeight, secondWeight = 0xFFFF_FFFF_u32
            for i in nodes
            {
                let weight = weights[i]
                if weight and weight < secondWeight
                {
                    if weight <= firstWeight
                    {
                        secondWeight = firstWeight
                        secondIndex  = firstIndex
                        firstWeight  = weight
                        firstIndex   = i
                    }
                    else
                    {
                        secondWeight = weight
                        secondIndex  = i
                    }
                }
            }

            parents[firstIndex]  = nodes
            parents[secondIndex] = nodes
            weights[firstIndex], weights[secondIndex] = 0
            weights[nodes]       = firstWeight + secondWeight
            nodes += 1
        }

        var lengths: [257] u16
        var counts:  [257] u16
        var longest: u32
        for i in 257 where parents[i]
        {
            var depth: u32
            var node = cast(u32, i)
            while parents[node]
            {
                node  = parents[node]
                depth += 1
            }

            lengths[i]    = cast(u16, depth)
            counts[depth] += 1
            longest       = Math.max(longest, depth)
        }

        for var depth = longest; depth > 16; depth -= 1
        {
            while counts[depth]
            {
                // Move the two deepest siblings up by one and split a shorter leaf.
                var shorter = depth - 2
                while not counts[shorter]
                {
                    shorter -= 1
                }

                counts[depth]       -= 2
                counts[depth - 1]   += 1
                counts[shorter]     -= 1
                counts[shorter + 1] += 2
            }
        }

        var last = Math.min(16_u32, longest)
        while last and not counts[last]
        {
            last -= 1
        }

        if last
        {
            counts[last] -= 1
        }

        var size: u32
        for length in 1 to longest
        {
            for symbol in 256 where lengths[symbol] == length
            {
                table.values[size] = cast(u8, symbol)
                size += 1
            }
        }

        table.size = size
        var position: u32
        var code:     u64
        for length in 1 to 16
        {
            let count = counts[length]
            table.counts[length - 1] = cast(u8, count)
            for _ in count
            {
                let symbol = table.values[position]
                var extra  = cast(u32, symbol)
                #static if IsAc
                {
                    extra = symbol & 15
                    if not extra and symbol != 0xF0
                    {
                        extra = symbol >> 4
                    }
                }

                table.codes[symbol] = (cast(u64, (length + extra)) << 32) | (code << extra)
                code     += 1
                position += 1
            }

            code <<= 1
        }
    }

    private mtd writeOptimizedHuffmanTable(identifier: u8, table: *const ProgressiveHuffmanTable)
    {
        .writeByte(identifier)
        .writeBytes(table.counts)
        .writeBytes(table.values[until table.size])
    }

    mtd writeOptimizedHuffmanTables(lumaDc, lumaAc, chromaDc, chromaAc: *const ProgressiveHuffmanTable, grayscale: bool)
        where ends .stream
    {
        var size = 2 + 34 + lumaDc.size + lumaAc.size
        if not grayscale
        {
            size += 34 + chromaDc.size + chromaAc.size
        }

        .writeWord(0xFFC4)
        .writeWord(cast(u16, size))
        .writeOptimizedHuffmanTable(0, lumaDc)
        .writeOptimizedHuffmanTable(0x10, lumaAc)
        if not grayscale
        {
            .writeOptimizedHuffmanTable(1, chromaDc)
            .writeOptimizedHuffmanTable(0x11, chromaAc)
        }
    }

    #[Swag.Inline]
    mtd writeProgressiveToken(token: u32, codes: [..] const u64)
        where ends .stream
    {
        let code = codes[token >> 16]
        let bits = cast(u32, (code & 0xFFFF_FFFF)) | (token & 0xFFFF)
        .appendEntropyBits(cast(u32, (code >> 32)), bits)
    }
}
