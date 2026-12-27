#global internal
#global namespace Semantic

using Core

// A variable of a loop is another object at each turn: what the last one had, and what its storage had, is nothing that this one can read.
//
// The regions are the same for all the turns. The words in the ones that only the variable leads to are good again once it ended. An address that a
// value or another variable has is not concerned: it has a bit of its own, which stays.

// Holds what the end of a variable makes good again.
struct MemoryTurns
{
    ends:    Array!{TurnEnd}
    words:   Array!{u32}
    owners:  Array!{u32}      // By word: the region that has it, which is the outline for the words of an outline
    regions: Array!{u32}      // Those that the variable under study can be alone to lead to
    isIn:    RegionVisits     // These
}

struct TurnEnd
{
    at:        u32
    firstWord: u32
    wordCount: u32
}

impl MemoryChecker
{
    // Finds the words that each end of a variable in a loop makes good again.
    private mtd readTurns()
    {
        let turns = ref .flow.turns
        turns.ends.clear()
        turns.words.clear()
        var isReady: bool
        for ref event in .events where event.kind == .Leaves
        {
            let whole = .graph.find(event.place.region)
            if .graph.regions[whole].flags != .Local or not .isAlone(whole)
            {
                continue
            }

            if not isReady
            {
                .readLoops()
                .readOwners()
                isReady = true
            }

            if .codeSearch.loops[event.at] <= event.at
            {
                continue
            }

            .findTurn(whole)
            let first = cast(u32, turns.words.count)
            for region in turns.regions
            {
                .addOwnWords(region)
            }

            if turns.words.count != first
            {
                turns.ends.add({event.at, first, cast(u32, turns.words.count) - first})
            }
        }
    }

    private mtd readOwners()
    {
        let turns = ref .flow.turns
        reset(ref turns.owners, .graph.words.count, NoValue)
        for i in .graph.regions.count where .graph.ups[i] == i
        {
            let region = cast(u32, i)
            let end    = .endOfWords(region)
            var word   = .graph.regions[region].firstWord
            while word != end and word != NoValue
            {
                turns.owners[word] = region
                word               = .graph.words[word].next
                .graph.steps       += 1
            }
        }
    }

    // Returns the first word of a region that its outline has for others too.
    private mtd const endOfWords(region: u32)->u32
    {
        let outline = .graph.regions[region].outline
        return outline != NoValue ? .graph.regions[outline].firstWord : NoValue
    }

    private mtd addOwnWords(region: u32)
    {
        let end = .endOfWords(region)
        var word = .graph.regions[region].firstWord
        while word != end and word != NoValue
        {
            if .graph.words[word].use != .None and .graph.words[word].use != .Owned
            {
                .flow.turns.words.add(word)
            }

            word          = .graph.words[word].next
            .graph.steps += 1
        }
    }

    // Finds the regions that a variable is alone to lead to, itself first.
    private mtd findTurn(whole: u32)
    {
        let turns = ref .flow.turns
        turns.regions.clear()
        turns.isIn.start(.graph.regions.count)
        .addTurn(whole)
        var k = 0_u64
        while k < turns.regions.count
        {
            let region = turns.regions[k]
            var word   = .graph.regions[region].firstWord
            k += 1
            if .graph.regions[region].outline != NoValue
            {
                .addTurn(.graph.regions[region].outline)
            }

            while word != NoValue
            {
                .addTurn(.graph.find(.graph.words[word].target))
                word          = .graph.words[word].next
                .graph.steps += 1
            }

            for ref part in rangeOf(ref .backLinks, .backStart[region], .backStart[region + 1] - .backStart[region])
            {
                .addTurn(.graph.find(part.region))
                .graph.steps += 1
            }
        }

        // Each region that goes away can take others with it.
        var isLess = true
        while isLess
        {
            isLess = false
            var kept = 1_u64
            for i in 1 until turns.regions.count
            {
                let region = turns.regions[i]
                if .isOnlyHeldIn(region)
                {
                    turns.regions[kept] = region
                    kept                += 1
                    continue
                }

                isLess = true
            }

            turns.regions.resize(kept)
            if isLess
            {
                turns.isIn.start(.graph.regions.count)
                for region in turns.regions
                {
                    discard turns.isIn.add(region)
                }
            }
        }
    }

    private mtd addTurn(region: u32)
    {
        let item = ref .graph.regions[region]
        if (item.flags == .Zero and item.firstAlias == NoValue or .flow.turns.regions.isEmpty()) and .flow.turns.isIn.add(region)
        {
            .flow.turns.regions.add(region)
        }
    }

    // Returns whether all that leads to a region is in the regions under study.
    private mtd isOnlyHeldIn(region: u32)->bool
    {
        var at = .graph.regions[region].firstLink
        while at != NoValue
        {
            let link = ref .graph.links[at]
            at            = link.next
            .graph.steps += 1
            if (link.kind == .Inside or link.kind == .Same or link.kind == .Shown) and not .flow.turns.isIn.contains(.graph.find(link.region))
            {
                return false
            }
        }

        for h in .flow.holderStart[region] until .flow.holderStart[region + 1]
        {
            .graph.steps += 1
            let holder = .flow.holders[h]
            if holder < .flow.firstWord
            {
                return false
            }

            let owner = .flow.turns.owners[holder - .flow.firstWord]
            if owner == NoValue or not .flow.turns.isIn.contains(owner)
            {
                return false
            }
        }

        return true
    }

    // Makes good again what the end of a variable makes good.
    private mtd applyTurns(at: u32)
    {
        let turns = ref .flow.turns
        for ref turn in turns.ends where turn.at == at
        {
            for word in turns.words[turn.firstWord until turn.firstWord + turn.wordCount]
            {
                .flow.renewWord(word)
            }
        }
    }
}
