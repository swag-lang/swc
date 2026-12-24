#global internal
#global namespace Semantic

using Core

// Tells what a foreign function does with the addresses it receives, as `Swag.BorrowSummary` states it.
//
// Each word has one bit for each parameter. Those of `into` and `intoIndirect` have eight for each destination.
private struct ForeignSummary
{
    returns, returnsIndirect: u64
    stores, storesIndirect:   u64
    into, intoIndirect:       u64
    frees, freesIndirect:     u64
}

// The parameters that a summary has bits for.
private const MaxBits     = 64
private const MaxIntoBits = 8

// Evaluates the summaries of the foreign functions that the program calls, before anything counts its functions.
func resolveSummaries(program: *Program)
{
    for i in program.foreignHosts.count where program.foreignHosts[i].function != NoValue
    {
        let use = summaryUse(program, program.foreignHosts[i].function)
        if use != 0
        {
            resolveUse(program, use - 1)
        }
    }
}

// Returns the place of the summary of a foreign function among the uses of the attributes plus one, or zero.
private func summaryUse(program: *Program, function: u32)->u32
{
    if not isNative(program, function)
    {
        return 0
    }

    var use = program.function(function).attributes.uses
    while use != 0
    {
        let known = program.attributeUses[use - 1].known
        if known != 0 and program.names.get(known) == "BorrowSummary"
        {
            return use
        }

        use = program.attributeUses[use - 1].previous
    }

    return 0
}

// Reads the summary that the declaration of a foreign function has. Returns false when it has none.
private func readSummary(program: *Program, function: u32, summary: *ForeignSummary)->bool
{
    let use = summaryUse(program, function)
    if use == 0
    {
        return false
    }

    let item = program.attributeUses[use - 1]
    if item.state != .Done
    {
        return false
    }

    for i in item.firstValue until item.firstValue + item.valueCount
    {
        let value = program.attributeValues[i]
        let bits  = value.value.bits
        switch program.names.get(value.name)
        {
        case "returns":         summary.returns = bits
        case "returnsIndirect": summary.returnsIndirect = bits
        case "stores":          summary.stores = bits
        case "storesIndirect":  summary.storesIndirect = bits
        case "into":            summary.into = bits
        case "intoIndirect":    summary.intoIndirect = bits
        case "frees":           summary.frees = bits
        case "freesIndirect":   summary.freesIndirect = bits
        default: break
        }
    }

    return true
}

private func hasBit(bits: u64, index: u64)->bool => index < MaxBits and bits >> index & 1 != 0

// Gives the analysis of the views what the foreign functions with a summary do.
func fixForeign(program: *Program, summaries: *BorrowSummaries)
{
    let first = cast(u32, program.module.functions.count)
    for i in program.foreignHosts.count
    {
        let host = program.foreignHosts[i]
        var summary: ForeignSummary
        if host.function == NoValue or not readSummary(program, host.function, ref summary)
        {
            continue
        }

        let places = placesOfParams(program, host.function)
        let count  = cast(u32, program.module.hosts[host.host].params.count)
        let target = first + host.host
        summaries.openForeign(target)
        for param, j in places where param != NoValue
        {
            if hasBit(summary.returns, j)
            {
                summaries.returnForeign(target, param, false)
            }

            if hasBit(summary.returnsIndirect, j)
            {
                summaries.returnForeign(target, param, true)
            }
        }

        var isKept: Array!{bool}
        isKept.resize(count)
        for param, j in places where param != NoValue
        {
            if hasBit(summary.stores, j)
            {
                summaries.storeForeign(target, NoValue, param, false)
            }

            if hasBit(summary.storesIndirect, j)
            {
                summaries.storeForeign(target, NoValue, param, true)
            }

            for goal, i in places where goal != NoValue and i < MaxIntoBits and j < MaxIntoBits
            {
                let bit = i * MaxIntoBits + j
                if hasBit(summary.into, bit)
                {
                    summaries.storeForeign(target, goal, param, false)
                    isKept[goal] = true
                }

                if hasBit(summary.intoIndirect, bit)
                {
                    summaries.storeForeign(target, goal, param, true)
                    isKept[goal] = true
                }
            }
        }

        // It can write in what it receives. What it keeps in there stays known.
        for param in count where not isKept[param]
        {
            summaries.loseForeign(target, param)
        }
    }
}

// Gives the analysis of the releases the foreign functions that release what they receive.
func fixReleases(program: *Program, summaries: *Array!{ReleaseSummary})
{
    let first = program.module.functions.count
    for i in program.foreignHosts.count
    {
        let host = program.foreignHosts[i]
        var summary: ForeignSummary
        if host.function == NoValue or
           not readSummary(program, host.function, ref summary) or
           summary.frees | summary.freesIndirect == 0
        {
            continue
        }

        let places = placesOfParams(program, host.function)
        let target = ref summaries[first + host.host]
        target.isKnown = true
        target.isWild  = true
        for param, j in places where param != NoValue
        {
            if hasBit(summary.frees, j)
            {
                target.releases.add({param: param})
            }

            if hasBit(summary.freesIndirect, j)
            {
                target.releases.add({param: param, count: 1})
            }

            if not hasBit(summary.frees, j)
            {
                target.exposed.add(param)
            }
        }
    }
}
