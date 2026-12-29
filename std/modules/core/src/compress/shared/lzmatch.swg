#global namespace Compress
#global #[Swag.StrictSafety]
#global internal

alias LzMatchFinder      = LzBlockMatchFinder!{32, true}
alias Lz4FastMatchFinder = LzBlockMatchFinder!{32, true, 8192}

// Returns whether a word occurs twice in a sample spread evenly over `buffer`, whose size must fit
// 32 bits.
func hasRepeatedWordSample(buffer: [..] const u8)->bool
{
    const SampleCount = 512_u64
    if buffer.count < SampleCount * 4
    {
        return false
    }

    let stride = buffer.count / SampleCount
    var seen: [1024] u32
    for sample in SampleCount
    {
        if isRepeatedWord(seen, buffer, sample * stride)
        {
            return true
        }
    }

    return false
}

// Like [[hasRepeatedWordSample]], with groups of consecutive words from a few regions.
func hasRepeatedSparseWordSample(buffer: [..] const u8)->bool
{
    const SampleRegions        = 16_u64
    const SampleWordsPerRegion = 8_u64
    if buffer.count < SampleRegions * SampleWordsPerRegion * 4
    {
        return false
    }

    let stride = buffer.count / SampleRegions
    var seen: [256] u32
    for region in SampleRegions
    {
        for word in SampleWordsPerRegion
        {
            if isRepeatedWord(seen, buffer, region * stride + word * 4)
            {
                return true
            }
        }
    }

    return false
}

// Returns whether the word at `at` equals one seen before, and remembers it otherwise. `seen` is a
// hash table of positions, plus one, whose power-of-two size exceeds the number of words.
private func isRepeatedWord(seen: [..] u32, buffer: [..] const u8, at: u64)->bool
{
    let mask = cast(u32, seen.count - 1)
    let word = Slice.loadAt!{u32}(buffer, at)
    var slot = (word * #wrap 0x9E3779B1_u32) >> (Math.leadingZeros(mask))
    while seen[slot]
    {
        if Slice.loadAt!{u32}(buffer, seen[slot] - 1) == word
        {
            return true
        }

        slot = (slot + 1) & mask
    }

    seen[slot] = cast(u32, at + 1)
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
        where ends .positions
    {
        Swag.assert(size <= (1_u64 << PositionBits))
        let slots = Math.roundUpToPowerOf2(cast(u32, Math.clamp(size, 256_u64, cast(u64, MaxSlots))))
        .positions.clear()
        #[Swag.Trusted("The next line writes all the slots, and it writes nothing else")]
        {
            discard .positions.emplaceSlice(slots)
        }

        Slice.fill(Slice.asMutableBytes(.positions.toSlice()), Swag.U8.Max)
        .shift = Math.leadingZeros(slots) + 1
    }

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd const hash(word: u32)->u32 => (word * #wrap 0x9E3779B1_u32) >> .shift

    // The block bounds every returned match field to 32 bits.
    #[Swag.Inline]
    mtd find(source: [..] const u8, start, lastStart, matchEnd: u64)->struct {at: u32, distance: u32, length: u32}
    {
        // A bounded block leaves high bits in each position for a hash tag.
        const PositionMask = cast(u32, (1_u64 << PositionBits) - 1)
        const TagMask      = ~PositionMask
        let positions = .positions.toSlice()
        var at        = start
        var misses    = 32_u64
        while at <= lastStart
        {
            let word     = Slice.loadAt!{u32}(source, at)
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
               Slice.loadAt!{u32}(source, previous) == word
            {
                var matchBytes: u64
                #static if UnrollMatchLength
                {
                    matchBytes = matchLengthUnrolled(source[at until matchEnd], source[previous until matchEnd])
                }
                else
                {
                    matchBytes = matchLength(source[at until matchEnd], source[previous until matchEnd])
                }

                let end = at + matchBytes
                if end <= lastStart
                {
                    let preceding = Slice.loadAt!{u32}(source, end - 1)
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

// Returns the number of bytes that begin both `current` and `previous`, which holds at least as many. Their first four are known to agree.
func matchLength(current, previous: [..] const u8)->u64
{
    let limit  = current.count
    var length = 4_u64
    while limit - length >= 8
    {
        let different = Slice.loadAt!{u64}(current, length) ^ Slice.loadAt!{u64}(previous, length)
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

// Like [[matchLength]], for matches that are often short.
#[Swag.Inline]
func matchLengthUnrolled(current, previous: [..] const u8)->u64
{
    let limit  = current.count
    var length = 4_u64
    if limit - length >= 16
    {
        let first = Slice.loadAt!{u64}(current, length) ^ Slice.loadAt!{u64}(previous, length)
        if first
        {
            return length + (Math.trailingZeros(Math.littleEndianToNative(first)) >> 3)
        }

        let second = Slice.loadAt!{u64}(current, length + 8) ^ Slice.loadAt!{u64}(previous, length + 8)
        if second
        {
            return length + 8 + (Math.trailingZeros(Math.littleEndianToNative(second)) >> 3)
        }

        length += 16
    }

    while limit - length >= 16
    {
        let equal = Math.Simd.bitmask(Slice.loadAt!{Math.Simd.U8x16}(current, length) == Slice.loadAt!{Math.Simd.U8x16}(previous, length))
        if equal != 0xFFFF
        {
            return length + cast(u64, Math.trailingZeros((~equal) & 0xFFFF))
        }

        length += 16
    }

    while limit - length >= 8
    {
        let different = Slice.loadAt!{u64}(current, length) ^ Slice.loadAt!{u64}(previous, length)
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

// Copies a validated LZ back-reference of `length` bytes to `written`, extending a repeated prefix when it overlaps the output.
//
// `distance` is at least one, and at most the `written` bytes of `output` that are already decoded.
#[Swag.Inline]
func copyLzMatch!{BulkLongMatches: bool = false}(output: [..] u8, written, distance, length: u64)
{
    let from = written - distance

    if length >= 64 and distance >= length
    {
        Slice.copy(output[written until written + length], output[from until from + length])
        return
    }

    if distance >= 16 and length >= 16 and (not BulkLongMatches or length < 256)
    {
        var copied = 0_u64
        while length - copied >= 16
        {
            Slice.storeAt(output, written + copied, Slice.loadAt!{Math.Simd.U8x16}(output, from + copied))
            copied += 16
        }

        if copied < length
        {
            Slice.storeAt(output, written + length - 16, Slice.loadAt!{Math.Simd.U8x16}(output, from + length - 16))
        }

        return
    }

    // Long matches amortize the bulk copies that double the decoded prefix.
    if distance >= 8 and length >= 8 and (not BulkLongMatches or length < 256)
    {
        var copied = 0_u64
        while length - copied >= 8
        {
            Slice.storeAt(output, written + copied, Slice.loadAt!{u64}(output, from + copied))
            copied += 8
        }

        // The last word may overwrite part of the preceding store. Its source has
        // already been produced because the distance is at least a word.
        if copied < length
        {
            Slice.storeAt(output, written + length - 8, Slice.loadAt!{u64}(output, from + length - 8))
        }

        return
    }

    if distance >= 4 and length >= 4 and length <= 8
    {
        Slice.storeAt(output, written, Slice.loadAt!{u32}(output, from))
        Slice.storeAt(output, written + length - 4, Slice.loadAt!{u32}(output, from + length - 4))
        return
    }

    if distance == 1
    {
        Slice.fill(output[written until written + length], output[from])
        return
    }

    #static if not BulkLongMatches
    {
        if distance < 8 and length >= 16 and written >= 8
        {
            let seed    = Slice.loadAt!{u64}(output, written - 8)
            let bytes   = cast #bit(Math.Simd.U8x16, Math.Simd.splat(seed))
            let pattern = Math.Simd.shuffle(bytes, ShortMatchMasks[distance - 2])
            let step    = ShortMatchSteps[distance - 2]
            var cursor  = 0_u64
            while length - cursor >= 16
            {
                Slice.storeAt(output, written + cursor, pattern)
                cursor += step
            }

            // Both positions have the same phase of the repeated byte pattern.
            let overlap = 16 - step
            let decoded = cursor + overlap
            Slice.copy(output[written + decoded until written + length], output[written + overlap until written + overlap + length - decoded])
            return
        }
    }

    var copied = Math.min(distance, length)
    Slice.copy(output[written until written + copied], output[from until from + copied])
    while copied < length
    {
        let amount = Math.min(copied, length - copied)
        Slice.copy(output[written + copied until written + copied + amount], output[written until written + amount])
        copied += amount
    }
}

// Appends a validated LZ back-reference, whose `distance` is at least one and at most the count of `result`.
#[Swag.Inline]
func appendLzMatch(result: *Array!{u8}, distance, length: u64)
    where ends result
{
    let written = result.count
    #[Swag.Trusted("The copy below writes all the new bytes")]
    {
        discard result.emplaceSlice(length)
    }

    copyLzMatch(result.toSlice(), written, distance, length)
}

// Returns whether `input` shares bytes with the storage of `result`, spare capacity included.
#[Swag.Inline]
func overlapsStorage(result: *const Array!{u8}, input: [..] const u8)->bool
    where never locks
{
    #[Swag.Trusted("The storage of the array has this capacity, and the test only compares addresses")]
    {
        let storage: [..] const u8 = Swag.makeSlice(result.storage(), result.capacity)
        return lzBuffersOverlap(storage, input)
    }
}

// Returns whether tasks on the runtime workers can share the current allocator and are worth starting.
func canUseWorkers()->bool => Swag.workerCount() > 1 and Memory.workerAllocator() != null

#[Swag.Inline]
func lzBuffersOverlap(output, input: [..] const u8)->bool
    where never locks
{
    return output.count != 0 and
           input.count != 0 and
           input.buffer < output.buffer + output.count and
           output.buffer < input.buffer + input.count
}
