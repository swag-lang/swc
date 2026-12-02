#global namespace Compress.Zstd
#global internal

const CompactWindowLog = 19_u32
private const CompactWindow    = 1_u64 << CompactWindowLog

struct FrameMatchFinder
{
    shortPositions: Array!{u32}
    longPositions:  Array!{u64}
    shortShift:     u32
    longShift:      u32
    blockStart:     u64
}

impl FrameMatchFinder
{
    mtd init(size: u64)
    {
        let shortSlots = Math.roundUpToPowerOf2(cast(u32, Math.clamp(size / 2, 256_u64, 16384_u64)))
        let longSlots  = Math.roundUpToPowerOf2(cast(u32, Math.clamp(size / 2, 256_u64, 32768_u64)))
        Memory.clear(.shortPositions.emplaceAddress(shortSlots), cast(u64, shortSlots) * #sizeof(u32))
        Memory.clear(.longPositions.emplaceAddress(longSlots), cast(u64, longSlots) * #sizeof(u64))
        .shortShift = Math.leadingZeros(shortSlots) + 1
        .longShift  = Math.leadingZeros(longSlots) + 33
    }

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd const hashShort(word: u32)->u32 => (word * 0x9E3779B1_u32) >> .shortShift

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd const hashLong(word: u64)->u32 => cast(u32, (word * 0x9E3779B185EBCA87_u64) >> .longShift)

    mtd find(block: const [*] u8, start, last, endOfMatch: u64)->{ at: u64, distance: u64, length: u64 }
    {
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
            shortPositions[slot] = position

            var distance: u32
            var length: u64
            if canRead8
            {
                let slot8 = .hashLong(word)
                // Keep the newest two positions in one table entry.
                var heads = longPositions[slot8]
                longPositions[slot8] = (cast(u64, cast #wrap (u32, heads)) << 32) | position
                for 2
                {
                    if not heads
                    {
                        break
                    }

                    let prior = cast #wrap (u32, heads)
                    heads >>= 32
                    let delta = position - #wrap prior
                    if prior and delta and delta <= CompactWindow and delta <= at and readLe64(source + at - delta) == word
                    {
                        let match = source + at + 4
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

            if not distance and near
            {
                let delta = position - #wrap near
                if delta and delta <= Swag.U16.Max and delta <= at and readLe32(source + at - delta) == short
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
                    let before = end - 1
                    let store  = cast #wrap (u32, end)
                    shortPositions[.hashShort(readLe32(source + before))] = store
                    if matchEnd - before >= 8
                    {
                        let slot8 = .hashLong(readLe64(source + before))
                        longPositions[slot8] = (cast(u64, cast #wrap (u32, longPositions[slot8])) << 32) | store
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

