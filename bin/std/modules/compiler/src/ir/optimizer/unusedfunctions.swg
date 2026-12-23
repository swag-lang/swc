#global public

using Core

// Removes the functions of `module` that nothing can reach from the ones in `kept`, and returns the
// new index of each function, or [[Compiler.NoValue]] for a removed one.
//
// A function is reached by a call, by an instruction that takes its address, or by an address in the
// data of the module that something reaches as well. The functions that stay keep their order. Those that only
// direct calls reach get [[Compiler.IrFunction.isLocal]], so nothing else can run them afterwards.
//
// With `movesData`, the values that nothing reaches leave the data too, and the others move. Without it, only the
// addresses that they hold do. Both need [[Compiler.IrModule.values]], which is empty afterwards.
//
// Call it before [[Compiler.optimizeModule]], to spare the work, and again after it: a function copied
// in all its callers is no longer reached.
//
// ```swag
// let moved = removeUnusedFunctions(ref module, [entry])
// entry = moved[entry]
// ```
func removeUnusedFunctions(module: *IrModule, kept: [..] const u32, movesData = false)->Array!{u32}
{
    var search: ReachSearch
    search.run(module, kept)
    if not module.values.isEmpty()
    {
        search.dropAddresses(module)
        if movesData
        {
            search.moveValues(module)
        }

        module.values.clear()
    }

    var moved = #move search.moved
    markLocal(module, kept)
    for inst in search.names where inst.op == .FuncAddress
    {
        module.functions[inst.a].isLocal = false
    }

    var count = 0_u32
    for i in cast(u32, module.functions.count) where moved[i] != NoValue
    {
        moved[i] = count
        if count != i
        {
            deref ref module.functions[count] = #move deref ref module.functions[i]
        }

        count += 1
    }

    if count == module.functions.count
    {
        return moved
    }

    module.functions.resize(count)
    module.trapped = module.trapped == NoValue ? NoValue : moved[module.trapped]
    for inst in search.names
    {
        inst.a = moved[inst.a]
    }

    for ref it in module.relocations where it.isFunction
    {
        it.target = moved[cast(u32, it.target)]
    }

    return moved
}

// Finds the functions and the values of the data that a program can reach.
private struct ReachSearch
{
    moved:     Array!{u32}         // Anything but `NoValue` for each function that is reached
    pending:   Array!{u32}         // Functions whose code must still be read
    names:     Array!{*IrInst}     // Instructions that name a function
    places:    Array!{*IrInst}     // Instructions that name a place in the data
    isReached: Array!{bool}        // Whether each value is reached
    waiting:   Array!{u32}         // Values whose addresses must still be read
    first:     Array!{u32}         // Place in `addresses` of the first address of each value, then their number
    addresses: Array!{u32}         // Relocations by value, then distances, counted after all the relocations
    targets:   Array!{u64}         // Offset that each distance leads to
}

private impl ReachSearch
{
    // All the code is read once: this is most of the work.
    mtd run(module: *IrModule, kept: [..] const u32)
    {
        .moved.reserve(module.functions.count)
        for module.functions.count
        {
            .moved.add(NoValue)
        }

        for function in kept
        {
            .reach(function)
        }

        if module.trapped != NoValue
        {
            .reach(module.trapped)
        }

        if module.values.isEmpty()
        {
            for ref it in module.relocations where it.isFunction
            {
                .reach(cast(u32, it.target))
            }
        }
        else
        {
            .sortAddresses(module)

            // The first bytes stay, so that no other value has their address.
            .reachData(module, 0)
            for place in [module.interpreted, module.sources] where place != 0
            {
                .reachData(module, place - 1)
            }
        }

        while .pending.count + .waiting.count != 0
        {
            if .waiting.count != 0
            {
                .readValue(module, .waiting.popBack())
                continue
            }

            for ref inst in module.functions[.pending.popBack()].code
            {
                if inst.op == .Call or inst.op == .FuncAddress
                {
                    .names.add(inst)
                    .reach(inst.a)
                }
                else if inst.op == .GlobalAddress and .isReached.count != 0
                {
                    .places.add(inst)
                    .reachData(module, inst.imm)
                }
            }
        }
    }

    mtd reach(function: u32)
    {
        if .moved[function] == NoValue
        {
            .moved[function] = 0
            .pending.add(function)
        }
    }

    mtd reachData(module: *const IrModule, offset: u64)
    {
        let index = valueAt(module, offset)
        if not .isReached[index]
        {
            .isReached[index] = true
            .waiting.add(index)
        }
    }

    // Groups the addresses of the data by the value that holds them.
    mtd sortAddresses(module: *const IrModule)
    {
        .targets = readDistances(module)
        let count = module.relocations.count
        var holders: Array!{u32}
        holders.reserve(count + module.distances.count)
        .first.resize(module.values.count + 1)
        .isReached.resize(module.values.count)
        for ref it in module.relocations
        {
            holders.add(valueAt(module, it.offset))
        }

        for offset in module.distances
        {
            holders.add(valueAt(module, offset))
        }

        for holder in holders
        {
            .first[holder] += 1
        }

        // From the end of each group back to its start.
        for i in 1 until .first.count
        {
            .first[i] += .first[i - 1]
        }

        .addresses.resize(holders.count)
        for holder, i in holders
        {
            .first[holder] -= 1
            .addresses[.first[holder]] = cast(u32, i)
        }
    }

    mtd readValue(module: *const IrModule, index: u32)
    {
        for i in .first[index] until .first[index + 1]
        {
            let address = .addresses[i]
            if address >= module.relocations.count
            {
                .reachData(module, .targets[address - module.relocations.count])
                continue
            }

            let relocation = ref module.relocations[address]
            if relocation.isFunction
            {
                .reach(cast(u32, relocation.target))
            }
            else
            {
                .reachData(module, relocation.target)
            }
        }
    }

    // Leaves out the addresses held by the values that nothing reaches.
    mtd dropAddresses(module: *IrModule)
    {
        var relocations: Array!{IrRelocation}
        relocations.reserve(module.relocations.count)
        for ref it in module.relocations where .isReached[valueAt(module, it.offset)]
        {
            relocations.add(it)
        }

        module.relocations = #move relocations
        var distances: Array!{u64}
        var targets:   Array!{u64}
        for offset, i in module.distances where .isReached[valueAt(module, offset)]
        {
            distances.add(offset)
            targets.add(.targets[i])
        }

        module.distances = #move distances
        .targets         = #move targets
    }

    // Closes the gaps between the values that are reached.
    //
    // Those that follow each other stay together, since the end of one can be written as the start of the next, and
    // everything keeps its place in a cache line.
    mtd moveValues(module: *IrModule)
    {
        const CacheLine = 64_u64
        var data:   Array!{u8}
        var shifts: Array!{u64}     // What each value moves back by
        shifts.resize(module.values.count)
        data.add(module.data.toSlice()[0 until module.values[0]])
        var i = 0_u64
        while i < module.values.count
        {
            if not .isReached[i]
            {
                i += 1
                continue
            }

            let start = i
            while i < module.values.count and .isReached[i]
            {
                i += 1
            }

            // Two starts can be the same, for a value without any byte.
            let from  = module.values[start]
            let end   = i < module.values.count ? module.values[i] : module.data.count
            let place = data.count + ((from - #wrap data.count) & (CacheLine - 1))
            data.resize(place)
            data.add(module.data.toSlice()[from until end])
            for k in start until i
            {
                shifts[k] = from - place
            }
        }

        let slice = shifts.toSlice()
        for i in module.distances.count
        {
            module.distances[i] -= slice[valueAt(module, module.distances[i])]
            .targets[i]         -= slice[valueAt(module, .targets[i])]
        }

        for inst in .places
        {
            inst.imm -= slice[valueAt(module, inst.imm)]
        }

        for ref it in module.relocations
        {
            it.offset -= slice[valueAt(module, it.offset)]
            if not it.isFunction
            {
                it.target -= slice[valueAt(module, it.target)]
            }
        }

        for place in [ref module.interpreted, ref module.sources] where deref place != 0
        {
            deref place -= slice[valueAt(module, deref place - 1)]
        }

        var variables: Array!{IrVariable}
        for ref it in module.variables where .isReached[valueAt(module, it.offset)]
        {
            variables.add(IrVariable{it.offset - slice[valueAt(module, it.offset)], it.size})
        }

        module.variables = #move variables
        module.data      = #move data
        writeDistances(module, .targets.toSlice())
    }
}

// Returns the value that byte `offset` belongs to: the last one that starts there or before it.
private func valueAt(module: *const IrModule, offset: u64)->u32
{
    var first = 0_u64
    var end   = module.values.count
    while end - first > 1
    {
        let middle = (first + end) / 2
        if module.values[middle] <= offset
        {
            first = middle
        }
        else
        {
            end = middle
        }
    }

    return cast(u32, first)
}

// Finds the functions that are not in `kept`, and whose address is not in the data.
private func markLocal(module: *IrModule, kept: [..] const u32)
{
    for ref function in module.functions
    {
        function.isLocal = true
    }

    for function in kept
    {
        module.functions[function].isLocal = false
    }

    if module.trapped != NoValue
    {
        module.functions[module.trapped].isLocal = false
    }

    for ref it in module.relocations where it.isFunction
    {
        module.functions[cast(u32, it.target)].isLocal = false
    }
}
