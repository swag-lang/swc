#global namespace Compress
#global internal

alias LzMatchFinder      = LzBlockMatchFinder!{32, true}
alias Lz4FastMatchFinder = LzBlockMatchFinder!{32, true, 8192}

// The multiplicative hash wraps by design.
func hasRepeatedWordSample(buffer: [..] const u8)->bool
{
    const SampleCount = 512
    const TableSlots  = 1024
    const TableMask   = TableSlots - 1
    if buffer.count < SampleCount * 4
    {
        return false
    }

    let stride = buffer.count / SampleCount
    var seen: [TableSlots] u32
    Memory.clear(ref seen[0], #sizeof(seen))
    for sample in SampleCount
    {
        let at   = cast(u64, sample) * stride
        let word = cast([*] const u32, buffer.buffer + at)[0]
        var slot = (word * #wrap 0x9E3779B1_u32) >> (32 - 10)
        while seen[slot]
        {
            let previousAt = cast(u64, seen[slot] - 1) * stride
            if cast([*] const u32, buffer.buffer + previousAt)[0] == word
            {
                return true
            }

            slot = (slot + 1) & TableMask
        }

        seen[slot] = sample + 1
    }

    return false
}

func hasRepeatedSparseWordSample(buffer: [..] const u8)->bool
{
    const SampleRegions        = 16
    const SampleWordsPerRegion = 8
    const SampleCount          = SampleRegions * SampleWordsPerRegion
    const TableSlots           = 256
    const TableMask            = TableSlots - 1
    if buffer.count < SampleCount * 4
    {
        return false
    }

    let regionStride = buffer.count / SampleRegions
    var seen: [TableSlots] u32
    Memory.clear(ref seen[0], #sizeof(seen))
    for sample in SampleCount
    {
        let region       = sample / SampleWordsPerRegion
        let wordInRegion = sample % SampleWordsPerRegion
        let at           = cast(u64, region) * regionStride + cast(u64, wordInRegion) * 4
        let word         = cast([*] const u32, buffer.buffer + at)[0]
        var slot         = (word * #wrap 0x9E3779B1_u32) >> (32 - 8)
        while seen[slot]
        {
            let previous             = seen[slot] - 1
            let previousRegion       = previous / SampleWordsPerRegion
            let previousWordInRegion = previous % SampleWordsPerRegion
            let previousAt           = cast(u64, previousRegion) * regionStride +
                                       cast(u64, previousWordInRegion) * 4
            if cast([*] const u32, buffer.buffer + previousAt)[0] == word
            {
                return true
            }

            slot = (slot + 1) & TableMask
        }

        seen[slot] = sample + 1
    }

    return false
}

struct LzBlockMatchFinder!{PositionBits: u32, UnrollMatchLength: bool = true, MaxSlots: u32 = 16384, SkipShift: u32 = 5}
{
    positions: Array!{u32}
    shift:     u32
}

impl LzBlockMatchFinder
{
    mtd init(size: u64)
    {
        Swag.assert(size <= (1_u64 << PositionBits))
        let slots = Math.roundUpToPowerOf2(cast(u32, Math.clamp(size, 256_u64, cast(u64, MaxSlots))))
        .positions.clear()
        let table = .positions.emplaceAddress(slots)
        Memory.set(table, Swag.U8.Max, cast(u64, slots) * #sizeof(u32))
        .shift = Math.leadingZeros(slots) + 1
    }

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd const hash(word: u32)->u32 => (word * #wrap 0x9E3779B1_u32) >> .shift

    // The block bounds every returned match field to 32 bits.
    #[Swag.Inline]
    mtd find(source: [*] const u8, start, lastStart, matchEnd: u64)->{at: u32, distance: u32, length: u32}
    {
        // A bounded block leaves high bits in each position for a hash tag.
        const PositionMask = cast(u32, (1_u64 << PositionBits) - 1)
        const TagMask      = ~PositionMask
        let positions = .positions.storage()
        var at        = start
        var misses    = 32_u64
        while at <= lastStart
        {
            let word     = cast([*] const u32, source + at)[0]
            let slot     = .hash(word)
            let entry    = positions[slot]
            let previous = cast(u64, entry & PositionMask)
            let tag      = word & TagMask
            positions[slot] = tag | cast(u32, at)

            // An empty slot has all its position bits set, beyond any valid match.
            // It fails the same wrapped distance check as an expired position.
            let distance = at - #wrap previous
            if (entry & TagMask) == tag and
               distance <= Swag.U16.Max and
               cast([*] const u32, source + previous)[0] == word
            {
                var matchBytes: u64
                #static if UnrollMatchLength
                {
                    matchBytes = matchLengthUnrolled(source + at, source + previous, matchEnd - at)
                }
                else
                {
                    matchBytes = matchLength(source + at, source + previous, matchEnd - at)
                }

                let end = at + matchBytes
                if end <= lastStart
                {
                    let preceding = cast([*] const u32, source + end - 1)[0]
                    positions[.hash(preceding)] = (preceding & TagMask) | cast(u32, end - 1)
                }

                return {at: cast(u32, at), distance: cast(u32, distance), length: cast(u32, matchBytes)}
            }

            // Probe sparsely through long literal runs, resuming at full density after a match.
            at     += Math.min(misses >> SkipShift, 32_u64)
            misses += 1
        }

        return {at: 0, distance: 0, length: 0}
    }
}

func matchLength(current, previous: [*] const u8, limit: u64)->u64
{
    var length = 4_u64
    while limit - length >= 8
    {
        let different = cast([*] const u64, current + length)[0] ^ cast([*] const u64, previous + length)[0]
        if different
        {
            return length + (Math.trailingZeros(Math.littleEndianToNative(different)) >> 3)
        }

        length += 8
    }

    while length < limit and current[length] == previous[length]
    {
        length += 1
    }

    return length
}

#[Swag.Inline]
func matchLengthUnrolled(current, previous: [*] const u8, limit: u64)->u64
{
    var length = 4_u64
    if limit - length >= 16
    {
        let first = cast([*] const u64, current + length)[0] ^ cast([*] const u64, previous + length)[0]
        if first
        {
            return length + (Math.trailingZeros(Math.littleEndianToNative(first)) >> 3)
        }

        let second = cast([*] const u64, current + length + 8)[0] ^ cast([*] const u64, previous + length + 8)[0]
        if second
        {
            return length + 8 + (Math.trailingZeros(Math.littleEndianToNative(second)) >> 3)
        }

        length += 16
    }

    while limit - length >= 32
    {
        let equal = Math.Simd.bitmask(Math.Simd.loadWide(current + length) == Math.Simd.loadWide(previous + length))
        if equal != 0xFFFFFFFF
        {
            return length + cast(u64, Math.trailingZeros(~equal))
        }

        length += 32
    }

    while limit - length >= 16
    {
        let equal = Math.Simd.bitmask(Math.Simd.load(current + length) == Math.Simd.load(previous + length))
        if equal != 0xFFFF
        {
            return length + cast(u64, Math.trailingZeros((~equal) & 0xFFFF))
        }

        length += 16
    }

    while limit - length >= 8
    {
        let different = cast([*] const u64, current + length)[0] ^ cast([*] const u64, previous + length)[0]
        if different
        {
            return length + (Math.trailingZeros(Math.littleEndianToNative(different)) >> 3)
        }

        length += 8
    }

    while length < limit and current[length] == previous[length]
    {
        length += 1
    }

    return length
}

// Repeat the final distance bytes of the previous eight output bytes.
const ShortMatchMasks = #run
{
    var masks: [6] Math.Simd.U8x16
    for index in 6
    {
        let distance = index + 2
        var lanes: [16] u8
        for lane in 16
        {
            lanes[lane] = cast(u8, (8 - distance + lane % distance))
        }

        masks[index] = cast(Math.Simd.U8x16, lanes)
    }

    return masks
}

// Largest number of whole repetitions that one vector can contain.
const ShortMatchSteps = [16_u64, 15, 16, 15, 12, 14]

// Copies a validated LZ back-reference, extending a repeated prefix when it overlaps the output.
#[Swag.Inline]
func copyLzMatch!{BulkLongMatches: bool = false}(output: [*] u8, distance, length: u64, history = 0_u64)
{
    let from = output - distance

    if length >= 64 and distance >= length
    {
        Memory.copy(output, from, length)
        return
    }

    // A distance of a full vector keeps every source byte already produced.
    if distance >= 32 and length >= 32 and (not BulkLongMatches or length < 256)
    {
        var copied = 0_u64
        while length - copied >= 32
        {
            Math.Simd.store(output + copied, Math.Simd.loadWide(from + copied))
            copied += 32
        }

        if copied < length
        {
            Math.Simd.store(output + length - 32, Math.Simd.loadWide(from + length - 32))
        }

        return
    }

    if distance >= 16 and length >= 16 and (not BulkLongMatches or length < 256)
    {
        var copied = 0_u64
        while length - copied >= 16
        {
            Math.Simd.store(output + copied, Math.Simd.load(from + copied))
            copied += 16
        }

        if copied < length
        {
            Math.Simd.store(output + length - 16, Math.Simd.load(from + length - 16))
        }

        return
    }

    // Long matches amortize the bulk copies that double the decoded prefix.
    if distance >= 8 and length >= 8 and (not BulkLongMatches or length < 256)
    {
        var copied = 0_u64
        while length - copied >= 8
        {
            cast([*] u64, output + copied)[0] = cast([*] const u64, from + copied)[0]
            copied += 8
        }

        // The last word may overwrite part of the preceding store. Its source has
        // already been produced because the distance is at least a word.
        if copied < length
        {
            cast([*] u64, output + length - 8)[0] = cast([*] const u64, from + length - 8)[0]
        }

        return
    }

    if distance >= 4 and length >= 4 and length <= 8
    {
        cast([*] u32, output)[0] = cast([*] const u32, from)[0]
        cast([*] u32, output + length - 4)[0] = cast([*] const u32, from + length - 4)[0]
        return
    }

    if distance == 1
    {
        Memory.set(output, from[0], length)
        return
    }

    #static if not BulkLongMatches
    {
        if distance < 8 and length >= 16 and history >= 8
        {
            let seed    = cast([*] const u64, output - 8)[0]
            let bytes   = cast #bit(Math.Simd.U8x16, Math.Simd.splat(seed))
            let pattern = Math.Simd.shuffle(bytes, ShortMatchMasks[distance - 2])
            let step    = ShortMatchSteps[distance - 2]
            var cursor  = 0_u64
            while length - cursor >= 16
            {
                Math.Simd.store(output + cursor, pattern)
                cursor += step
            }

            // Both positions have the same phase of the repeated byte pattern.
            let overlap = 16 - step
            let decoded = cursor + overlap
            Memory.copy(output + decoded, output + overlap, length - decoded)
            return
        }
    }

    var copied = Math.min(distance, length)
    Memory.copy(output, from, copied)
    while copied < length
    {
        let amount = Math.min(copied, length - copied)
        Memory.copy(output + copied, output, amount)
        copied += amount
    }
}

#[Swag.Inline]
func lzBuffersOverlap(output: [..] u8, input: [..] const u8)->bool
{
    return output.count != 0 and
           input.count != 0 and
           input.buffer < output.buffer + output.count and
           output.buffer < input.buffer + input.count
}
