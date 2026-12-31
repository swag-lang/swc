#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Follows the addresses of the variables through the functions that receive them, to find those that code can change.
//
// Each value of each function has a number. The values that can be the same address share a group.
private struct AddressFlow
{
    functions: Array!{u32}             // Functions of the module, the first one and those that it leads to
    places:    HashTable!{u32, u32}     // Place of each one
    first:     Array!{u32}             // Number of the first value of each one. What it returns comes after the last one
    parents:   Array!{u32}             // Another value of the same group, or itself
    isChanged: Array!{bool}            // Something can write at the address, for the first value of each group
    waiting:   Array!{u32}             // Groups that have just changed
    links:     Array!{AddressLink}     // What each group changes in turn
    lastLink:  Array!{u32}             // Last link of each value plus one, or zero
}

// Tells that what can write at one address can write at another one.
private struct AddressLink
{
    target:   u32     // The other one
    previous: u32     // Link of the same value before this one plus one, or zero
}

private impl AddressFlow
{
    mtd find(value: u32)->u32
    {
        var place = value
        while .parents[place] != place
        {
            .parents[place] = .parents[.parents[place]]
            place           = .parents[place]
        }

        return place
    }

    mtd join(a, b: u32)
    {
        .parents[.find(a)] = .find(b)
    }

    mtd change(value: u32)
    {
        let group = .find(value)
        if not .isChanged[group]
        {
            .isChanged[group] = true
            .waiting.add(group)
        }
    }

    mtd link(from, target: u32)
    {
        .links.add({target, .lastLink[from]})
        .lastLink[from] = cast(u32, .links.count)
    }

    // Lists what `function` leads to.
    mtd collect(program: *const Program, function: u32)
    {
        .functions.add(function)
        .places.add(function, 0)
        var count = 0_u32
        var next  = 0_u64
        while next < .functions.count
        {
            let code = ref program.module.functions[.functions[next]]
            .first.add(count)
            count += cast(u32, code.values.count) + 1
            next  += 1
            for ref inst in code.code where (inst.op == .Call or inst.op == .FuncAddress) and not .places.contains(inst.a)
            {
                .places.add(inst.a, cast(u32, .functions.count))
                .functions.add(inst.a)
            }
        }

        .parents.resize(count)
        .isChanged.resize(count)
        .lastLink.resize(count)
        for i in count
        {
            .parents[i] = i
        }
    }

    // Joins the values that can be the same address.
    mtd joinValues(code: *const IrFunction, first: u32)
    {
        let isAddress = addressesOf(code)
        for ref inst in code.code
        {
            switch inst.op
            {
            case .Copy, .BitCast, .Add, .Sub, .And, .Or, .Xor, .Select where isAddress[inst.dst]:
                if isAddress[inst.a]
                {
                    .join(first + inst.dst, first + inst.a)
                }

                if inst.op != .Copy and inst.op != .BitCast and isAddress[inst.b]
                {
                    .join(first + inst.dst, first + inst.b)
                }

            case .Return where inst.type != .Void:
                .join(first + cast(u32, code.values.count), first + inst.a)

            default: break
            }
        }
    }

    // Notes what each instruction does with the addresses.
    mtd readCode(program: *const Program, code: *const IrFunction, first: u32)
    {
        for ref inst in code.code
        {
            switch inst.op
            {
            // An address in memory can come back from anywhere.
            case .Store:
                .change(first + inst.a)
                .change(first + inst.b)

            case .MemCopy, .MemZero, .Vector:
                .change(first + inst.a)

            case .AtomicStore, .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
                .change(first + inst.a)
                .change(first + inst.b)

            case .Packed:
                if inst.a < code.values.count
                {
                    .change(first + inst.a)
                }

            case .CallHost, .CallIndirect:
                for value in code.arguments.toSlice()[inst.b until inst.b + inst.imm]
                {
                    .change(first + value)
                }

            case .Call:
                let place  = .places.find(inst.a).value
                let callee = ref program.module.functions[inst.a]
                for value, i in code.arguments.toSlice()[inst.b until inst.b + inst.imm]
                {
                    if i < callee.values.count
                    {
                        .link(.first[place] + cast(u32, i), first + value)
                    }
                    else
                    {
                        .change(first + value)
                    }
                }

                if inst.dst != NoValue
                {
                    .link(first + inst.dst, .first[place] + cast(u32, callee.values.count))
                }

            default: break
            }
        }
    }

    // Goes from what changes to what this changes in turn.
    mtd follow()
    {
        // The links are those of each value: the ones of a group are together from here.
        var lastLink: Array!{u32}
        var links:    Array!{AddressLink}
        lastLink.resize(.parents.count)
        for i in cast(u32, .parents.count)
        {
            let group = .find(i)
            var link  = .lastLink[i]
            while link != 0
            {
                links.add({.links[link - 1].target, lastLink[group]})
                lastLink[group] = cast(u32, links.count)
                link            = .links[link - 1].previous
            }
        }

        while not .waiting.isEmpty()
        {
            var link = lastLink[.waiting.popBack()]
            while link != 0
            {
                .change(links[link - 1].target)
                link = links[link - 1].previous
            }
        }
    }
}

// Tells which values can be an address: the scaled index of an item is not one.
private func addressesOf(code: *const IrFunction)->Array!{bool}
{
    const MaxRounds = 4
    var result: #returntype
    result.resize(code.values.count)
    for i in code.paramCount
    {
        result[i] = code.values[i] == .I64
    }

    var isDone = false
    for _ in MaxRounds where not isDone
    {
        isDone = true
        for ref inst in code.code where inst.dst < result.count and not result[inst.dst] and code.values[inst.dst] == .I64
        {
            switch inst.op
            {
            case .Copy, .BitCast:
                result[inst.dst] = result[inst.a]

            case .Add, .Sub, .And, .Or, .Xor, .Select:
                result[inst.dst] = result[inst.a] or result[inst.b]

            case .Load, .LoadThread, .SlotAddress, .GlobalAddress, .FuncAddress, .HostAddress, .Packed, .Call, .CallHost, .CallIndirect,
                 .AtomicLoad, .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
                result[inst.dst] = true

            default: break
            }

            isDone = isDone and not result[inst.dst]
        }
    }

    // A value can come before what makes it, in a loop.
    for i in result.count where not isDone
    {
        result[i] = true
    }

    return result
}

// Lists the variables, by their place in the data, that a function and those it names can change.
func listChanged(program: *const Program, index: u32, places: *HashSet!{u64})
    where ends places.table
{
    var flow: AddressFlow
    flow.collect(program, program.functions[index].target)
    for function, i in flow.functions
    {
        flow.joinValues(ref program.module.functions[function], flow.first[i])
    }

    for function, i in flow.functions
    {
        flow.readCode(program, ref program.module.functions[function], flow.first[i])
    }

    flow.follow()
    for function, i in flow.functions
    {
        for ref inst in program.module.functions[function].code where inst.op == .GlobalAddress and
                                                                       flow.isChanged[flow.find(flow.first[i] + inst.dst)]
        {
            let place = variableAt(program, inst.imm)
            if place != Swag.U64.Max
            {
                places.add(place)
            }
        }
    }
}
