#global namespace Compress
#global internal

#[Swag.Inline]
func readLe32(source: [*] const u8)->u32 => Math.littleEndianToNative(cast([*] const u32, source)[0])

#[Swag.Inline]
func readLe64(source: [*] const u8)->u64 => Math.littleEndianToNative(cast([*] const u64, source)[0])

#[Swag.Inline]
func writeLe32(target: [*] u8, value: u32)
{
    cast([*] u32, target)[0] = Math.nativeToLittleEndian(value)
}

#[Swag.Inline]
func readBe32(source: [*] const u8)->u32 => Math.bigEndianToNative(cast([*] const u32, source)[0])

#[Swag.Inline]
func writeBe32(target: [*] u8, value: u32)
{
    cast([*] u32, target)[0] = Math.nativeToBigEndian(value)
}

// Indexes recent four- and eight-byte prefixes in a bounded history.
struct LzWindowMatchFinder!{WindowLog: u32, IndexWord}
{
    shortPositions: Array!{u32}
    longPositions:  Array!{IndexWord}
    shortShift:     u32
    longShift:      u32
    blockStart:     u64
}

impl LzWindowMatchFinder
{
    const WindowSize   = 1_u64 << WindowLog
    const PositionMask = (1_u32 << (WindowLog + 1)) - 1
    const TagMask      = ~PositionMask
    const OccupiedBit  = 1_u32 << 31

    // The short index keeps a separate wrap period for its 16-bit distances.
    const ShortPositionMask = IndexWord == u64 ? 0xF_FFFF_u32 : Swag.U32.Max
    const ShortTagMask      = ~ShortPositionMask

    mtd init(size: u64, largerLongIndex = false)
    {
        let shortSlots = Math.roundUpToPowerOf2(cast(u32, Math.clamp(size / 2, 256_u64, 16384_u64)))
        let longLimit  = largerLongIndex ? 131072_u64 : 32768_u64
        let longSlots  = Math.roundUpToPowerOf2(cast(u32, Math.clamp(size / 2, 256_u64, longLimit)))
        Memory.clear(.shortPositions.emplaceAddress(shortSlots), cast(u64, shortSlots) * #sizeof(u32))
        Memory.clear(.longPositions.emplaceAddress(longSlots), cast(u64, longSlots) * #sizeof(IndexWord))
        .shortShift = Math.leadingZeros(shortSlots) + 1
        .longShift  = Math.leadingZeros(longSlots) + 33
    }

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd const hashShort(word: u32)->u32 => (word * 0x9E3779B1_u32) >> .shortShift

    #[Swag.Inline]
    mtd const shortTag(word: u32)->u32
        => (word | OccupiedBit) & ShortTagMask

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd const longKey(word: u64)->{slot: u32, tag: u32}
    {
        let hash = word * 0x9E3779B185EBCA87_u64
        let tag  = (cast #wrap (u32, hash >> 16) & TagMask) | OccupiedBit
        return {slot: cast(u32, hash >> .longShift), tag: tag}
    }

    mtd find(block: [*] const u8, start, last, endOfMatch: u64)->{ at: u64, distance: u64, length: u64 }
    {
        const Probes = IndexWord == u64 ? 2 : 1
        let shortPositions = .shortPositions.storage()
        let longPositions  = .longPositions.storage()
        let source         = block - .blockStart
        let lastStart      = .blockStart + last
        let matchEnd       = .blockStart + endOfMatch
        var at             = .blockStart + start
        var misses         = 32_u64
        while at <= lastStart
        {
            // Zero marks an empty slot. The distance and word are checked after wraparound.
            let position = cast #wrap (u32, at) + #wrap 1
            let canRead8 = matchEnd - at >= 8
            let word     = canRead8 ? readLe64(source + at) : cast(u64, readLe32(source + at))
            let short    = cast #wrap (u32, word)
            let slot     = .hashShort(short)
            let near     = shortPositions[slot]
            let tag      = .shortTag(short)

            // The compact parser stores the tag alongside the wrapped position.
            shortPositions[slot] = (position & ShortPositionMask) | tag

            var distance: u32
            var length:   u64
            if canRead8
            {
                // Each recent position shares its word with a hash tag.
                let key   = .longKey(word)
                let entry = key.tag | (position & PositionMask)
                var heads = 0_u64
                #static if IndexWord == u64
                {
                    heads = longPositions[key.slot]
                    longPositions[key.slot] = (cast(u64, cast #wrap (u32, heads)) << 32) | entry
                }
                else
                {
                    heads = longPositions[key.slot]
                    longPositions[key.slot] = entry
                }

                for Probes
                {
                    if not heads
                    {
                        break
                    }

                    let prior = cast #wrap (u32, heads)
                    heads >>= 32

                    // A stale position can wrap back into range, so check the source word.
                    let delta = (position - #wrap prior) & PositionMask
                    if (prior & TagMask) == key.tag and
                       delta and
                       delta <= WindowSize and
                       delta <= at and
                       readLe64(source + at - delta) == word
                    {
                        let match     = source + at + 4
                        let candidate = 4 + matchLength(match, match - delta, matchEnd - at - 4)
                        if candidate > length
                        {
                            distance = delta
                            length   = candidate
                        }

                        if candidate >= 64 or candidate == matchEnd - at
                        {
                            break
                        }
                    }
                }
            }

            if not distance and near and (near & ShortTagMask) == tag
            {
                let delta = (position - #wrap near) & ShortPositionMask

                // Even with a matching tag, the wrapped candidate must match its bytes.
                if delta and
                   delta <= Swag.U16.Max and
                   delta <= at and
                   readLe32(source + at - delta) == short
                {
                    distance = delta
                    length   = matchLength(source + at, source + at - delta, matchEnd - at)
                }
            }

            if distance
            {
                let end = at + length
                if end <= lastStart
                {
                    let before    = end - 1
                    let store     = cast #wrap (u32, end)
                    let preceding = readLe32(source + before)
                    shortPositions[.hashShort(preceding)] = (store & ShortPositionMask) | .shortTag(preceding)
                    if matchEnd - before >= 8
                    {
                        let key   = .longKey(readLe64(source + before))
                        let entry = key.tag | (store & PositionMask)
                        #static if IndexWord == u64
                        {
                            longPositions[key.slot] = (cast(u64, cast #wrap (u32, longPositions[key.slot])) << 32) | entry
                        }
                        else
                        {
                            longPositions[key.slot] = entry
                        }
                    }
                }

                #static if IndexWord == u64
                {
                    // Reclaim preceding literals when they extend the same match.
                    let boundary = Math.max(.blockStart + start, cast(u64, distance))
                    while at > boundary and source[at - 1] == source[at - distance - 1]
                    {
                        at     -= 1
                        length += 1
                    }
                }

                return {at: at - .blockStart, distance: distance, length: length}
            }

            at     += Math.min(misses >> 5, 32_u64)
            misses += 1
        }

        return {at: 0, distance: 0, length: 0}
    }
}
