#global internal
#global namespace Semantic

using Core

// Tells what a function does with the addresses it receives, as `Swag.BorrowSummary` states it.
//
// Each word has one bit for each parameter. Those of `into` and `intoIndirect` have eight for each destination.
private struct ForeignSummary
{
    returns, returnsIndirect: u64
    stores, storesIndirect:   u64
    into, intoIndirect:       u64
    frees, freesIndirect:     u64
    observes: bool = true     // It can look at the memory of others
}

// The parameters that a summary has bits for.
private const MaxBits     = 64
private const MaxIntoBits = 8

// Evaluates the summaries of the foreign functions that the program calls, and of those that have code, before anything
// counts its functions.
func resolveSummaries(program: *Program)
{
    let count = program.functions.count
    for i in cast(u32, count) where hasCode(program, i)
    {
        let use = summaryUse(program, i)
        if use != 0
        {
            resolveUse(program, use - 1)
        }
    }

    for i in program.foreignHosts.count where program.foreignHosts[i].function != NoValue
    {
        let use = summaryUse(program, program.foreignHosts[i].function)
        if use != 0 and isNative(program, program.foreignHosts[i].function)
        {
            resolveUse(program, use - 1)
        }
    }

    // The declaration of the attribute can be read here for the first time, with functions that nothing has written.
    if program.functions.count != count
    {
        lowerNeeded(program)
    }
}

// Returns whether the program holds the code of a function.
private func hasCode(program: *const Program, function: u32)->bool
{
    let info = ref program.functions[function]
    return info.bodyState == .Done and
           info.target < program.module.functions.count and
           not program.module.functions[info.target].code.isEmpty()
}

// Returns the place of the summary of a function among the uses of the attributes plus one, or zero.
private func summaryUse(program: *Program, function: u32)->u32
{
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

// Reads the summary that the declaration of a function has. Returns false when it has none.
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
        case "returns":          summary.returns = bits
        case "returnsIndirect":  summary.returnsIndirect = bits
        case "stores":           summary.stores = bits
        case "storesIndirect":   summary.storesIndirect = bits
        case "into":             summary.into = bits
        case "intoIndirect":     summary.intoIndirect = bits
        case "frees":            summary.frees = bits
        case "freesIndirect":    summary.freesIndirect = bits
        case "observesExternal": summary.observes = bits & 1 != 0
        default:                 break
        }
    }

    return true
}

// Reads the summary of a function that is not in Swag. Returns false when it has none, or when it is not such a function.
private func readForeign(program: *Program, function: u32, summary: *ForeignSummary)->bool
{
    return function != NoValue and isNative(program, function) and readSummary(program, function, summary)
}

private func hasBit(bits: u64, index: u64)->bool => index < MaxBits and bits >> index & 1 != 0

// Gives the analysis of the views what the foreign functions with a summary do.
func fixForeign(program: *Program, summaries: *BorrowSummaries)
    where ends summaries
{
    let first = cast(u32, program.module.functions.count)
    for i in program.foreignHosts.count
    {
        let host = program.foreignHosts[i]
        var summary: ForeignSummary
        if not readForeign(program, host.function, ref summary)
        {
            continue
        }

        let places = placesOfParams(program, host.function)
        let count  = cast(u32, program.module.hosts[host.host].params.count)
        let target = first + host.host
        summaries.openForeign()
        if summary.observes
        {
            summaries.watchForeign()
        }

        for param, j in places where param != NoValue
        {
            if hasBit(summary.returns, j)
            {
                summaries.returnForeign(param, false)
            }

            if hasBit(summary.returnsIndirect, j)
            {
                summaries.returnForeign(param, true)
            }
        }

        var isKept: Array!{bool}
        isKept.resize(count)
        for param, j in places where param != NoValue
        {
            if hasBit(summary.stores, j)
            {
                summaries.storeForeign(NoValue, param, false)
            }

            if hasBit(summary.storesIndirect, j)
            {
                summaries.storeForeign(NoValue, param, true)
            }

            for goal, i in places where goal != NoValue and i < MaxIntoBits and j < MaxIntoBits
            {
                let bit = i * MaxIntoBits + j
                if hasBit(summary.into, bit)
                {
                    summaries.storeForeign(goal, param, false)
                    isKept[goal] = true
                }

                if hasBit(summary.intoIndirect, bit)
                {
                    summaries.storeForeign(goal, param, true)
                    isKept[goal] = true
                }
            }
        }

        // It can write in what it receives. What it keeps in there stays known.
        for param in count where not isKept[param]
        {
            summaries.loseForeign(param)
        }

        summaries.closeForeign(target)
    }
}

// Gives the analysis of the views what the declarations of the functions that have code add to it.
//
// The code always counts: a declaration never takes back what it shows.
func addStated(program: *Program, summaries: *BorrowSummaries)
    where ends summaries.stated
{
    for index in cast(u32, program.functions.count) where hasCode(program, index)
    {
        var summary: ForeignSummary
        if not readSummary(program, index, ref summary)
        {
            continue
        }

        let info  = ref program.functions[index]
        let isNew = program.module.functions[info.target].hasNewResult
        var place = isNew ? 1_u32 : 0
        var places: Array!{u32}
        for ref param in program.paramsOf(index)
        {
            places.add(place)
            place += TypeTable.isPair(program.types.storageKind(param.type)) ? 2_u32 : 1
        }

        if summary.observes
        {
            summaries.state({info.target, NoValue, NoValue, false})
        }

        for param, j in places
        {
            for isIndirect in [false, true]
            {
                if not isNew and hasBit(isIndirect ? summary.returnsIndirect : summary.returns, j)
                {
                    summaries.state({info.target, StatedResult, param, isIndirect})
                }

                if hasBit(isIndirect ? summary.storesIndirect : summary.stores, j)
                {
                    summaries.state({info.target, NoValue, param, isIndirect})
                }

                for goal, i in places where i < MaxIntoBits and j < MaxIntoBits
                {
                    if hasBit(isIndirect ? summary.intoIndirect : summary.into, i * MaxIntoBits + j)
                    {
                        summaries.state({info.target, goal, param, isIndirect})
                    }
                }
            }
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
        if not readForeign(program, host.function, ref summary) or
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
