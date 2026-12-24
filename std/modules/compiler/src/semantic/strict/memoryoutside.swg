#global internal
#global namespace Semantic

using Core

// Tells who can reach a region beside the function.
const OnlyLocal = 0_u8
const OfParam   = 1_u8     // It belongs to what a parameter shows, and the caller keeps the parameters apart
const OfOthers  = 2_u8     // Something else can show it too

impl MemoryChecker
{
    // Finds who can reach each region: what belongs to it, or shows it, says so. Each way is followed once.
    private mtd readOutside()
    {
        let count = .graph.regions.count
        reset(ref .outside, count, OnlyLocal)
        reset(ref .stamps, 2 * count, 0_u32)
        .stamp = 0
        for i in count where .graph.regions[i].up == i
        {
            .outside[i] = .outsideOf(cast(u32, i))
        }
    }

    // A way is a region, and whether something on the way to it only shows what comes before.
    private mtd outsideOf(region: u32)->u8
    {
        .stamp += 1
        .queue.clear()
        .queue.add(2 * region)
        .stamps[2 * region] = .stamp
        var result = OnlyLocal
        while not .queue.isEmpty() and result != OfOthers
        {
            let way     = .queue.popBack()
            let item    = deref ref .graph.regions[way / 2]
            let isShown = way % 2 != 0
            result = Math.max(result, outsideBy(item.flags, isShown))
            var other = item.firstAlias
            while other != NoValue
            {
                result = Math.max(result, outsideBy(.graph.aliases[other].flags, isShown))
                other = .graph.aliases[other].next
            }

            var link = item.firstLink
            while link != NoValue
            {
                let part = .graph.links[link]
                let next = 2 * .graph.find(part.region) + (isShown or part.kind == .Shown ? 1_u32 : 0)
                if .stamps[next] != .stamp
                {
                    .stamps[next] = .stamp
                    .queue.add(next)
                }

                link = part.next
            }
        }

        return result
    }
}

private func outsideBy(flags: RegionFlags, isShown: bool)->u8
{
    if flags == .Zero or flags == .Local or flags == .Fixed or flags == .Result
    {
        return OnlyLocal
    }

    return flags == .Global or isShown ? OfOthers : flags & .Given ? OnlyLocal : OfParam
}
