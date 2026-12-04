#global namespace Compress.Lz4
#global internal

struct(FastSearch: bool = false) ChainMatchFinder
{
    heads:     Array!{u32}
    links:     Array!{u16}
    shift:     u32
    indexedTo: u64
}

impl ChainMatchFinder
{
    const HistorySize = 65536_u64

    mtd init(size: u64)
    {
        let slots = Math.roundUpToPowerOf2(cast(u32, Math.clamp(size, 256_u64, 262144_u64)))
        let heads = .heads.emplaceAddress(slots)
        Memory.clear(heads, cast(u64, slots) * #sizeof(u32))
        discard .links.emplaceAddress(cast(u32, Math.min(size, HistorySize)))
        .shift = Math.leadingZeros(slots) + 1
    }

    // The head stores the most recent position plus one, with zero marking an empty slot.
    // Links store distances within the 64 KiB history ring.
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd insert(at: u64, word: u32)->u64
    {
        let heads = .heads.storage()
        let slot  = (word * 0x9E3779B1_u32) >> .shift
        let prior = cast(u64, heads[slot])
        let delta = at + 1 - prior
        let link  = prior and delta <= Swag.U16.Max ? cast(u16, delta) : 0_u16
        heads[slot] = cast(u32, at + 1)
        .links.storage()[at & (HistorySize - 1)] = link
        return link
    }

    mtd find(source: const [*] u8, start, lastStart, matchEnd: u64)->{at: u64, distance: u64, length: u64}
    {
        // Index bytes consumed by the previous match so they remain available to later matches.
        var indexed = .indexedTo
        while indexed < start
        {
            discard .insert(indexed, cast(const [*] u32, source + indexed)[0])
            indexed += 1
        }

        .indexedTo = indexed

        var at     = start
        var misses = 32_u64
        while at <= lastStart
        {
            let match = .probe(source, at, matchEnd)
            if match.length
            {
                // A short match can hide a better choice just one byte later.
                if at < lastStart and match.length < 12
                {
                    let later = .probe(source, at + 1, matchEnd)
                    if later.length > match.length + 1
                    {
                        return later
                    }
                }

                return match
            }

            #static if FastSearch
            {
                // Increase the probe stride through literal runs instead of indexing every byte.
                let skip = misses >> 5
                misses     += 1
                at         += Math.min(skip, 8_u64)
                .indexedTo = at
            }
            else
            {
                at += 1
            }
        }

        return {at: 0, distance: 0, length: 0}
    }

    #[Swag.Inline]
    mtd probe(source: const [*] u8, at, matchEnd: u64)->{at: u64, distance: u64, length: u64}
    {
        const Probes     = 6
        const NiceLength = 64
        let links    = .links.storage()
        let current  = source + at
        let word     = cast(const [*] u32, current)[0]
        let limit    = matchEnd - at
        var distance = .insert(at, word)
        var best     = 3_u64
        var tail     = word
        var bestDistance: u64
        .indexedTo = at + 1
        for Probes
        {
            if not distance or distance > Swag.U16.Max
            {
                break
            }

            let previous  = at - distance
            let link      = links[previous & (HistorySize - 1)]
            let candidate = source + previous

            // A longer match must agree through the byte after the current best.
            if cast(const [*] u32, candidate + best - 3)[0] == tail and
               (best == 3 or cast(const [*] u32, candidate)[0] == word)
            {
                let length = matchLength(current, candidate, limit)
                if length > best
                {
                    best         = length
                    bestDistance = distance
                    if length == limit or length >= NiceLength
                    {
                        break
                    }

                    tail = cast(const [*] u32, current + best - 3)[0]
                }
            }

            if not link
            {
                break
            }

            distance += link
        }

        return {at: at, distance: bestDistance, length: bestDistance ? best : 0}
    }
}
