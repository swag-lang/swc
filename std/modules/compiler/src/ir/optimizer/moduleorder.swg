#global internal

using Core, Swag

// Removes the functions and the data that the program cannot reach from `kept`, and puts the others in an order that only
// depends on what they do.
//
// A program can be checked in several orders, when an earlier build already checked a part of it. The functions follow the
// calls from `kept`, each one with what it uses after it, and the values of the data come the first time that one of
// them is used. What stays is what [[Compiler.removeUnusedFunctions]] leaves with the data.
//
// Returns the new index of each function, or [[Compiler.NoValue]] for a removed one. `names` is up to date afterwards, with
// its links.
func orderModule(module: *IrModule, names: *ModuleNames, kept: [..] const u32)->Array!{u32}
    where ends names.links.places
    where ends names.links.targets
{
    names.readLinks(module)
    if not module.variables.isEmpty() and not names.hasStray(module)
    {
        var order: ModuleOrder
        order.run(module, names, kept, hasData: true)
        return #move order.functions
    }

    // Some of the data has no known owner. It can be data that nothing uses.
    var moved = removeUnusedFunctions(module, names, kept, dropsData: true)
    var starts: Array!{u32}
    for function in kept
    {
        starts.add(moved[function])
    }

    names.readLinks(module)
    var order: ModuleOrder
    order.run(module, names, starts.toSlice(), hasData: not module.variables.isEmpty() and not names.hasStray(module))
    for i in moved.count where moved[i] != NoValue
    {
        moved[i] = order.functions[moved[i]]
    }

    return moved
}

// Puts the functions of the host in the order of their names, and gives their new places to the code.
func orderHosts(module: *IrModule, names: *ModuleNames)
{
    let count = module.hosts.count
    var order: Array!{u32}
    order.reserve(count)
    for i in cast(u32, count)
    {
        order.add(i)
    }

    let hosts = module.hosts.toSlice()
    order.sort(func|hosts|(a, b) => compareHosts(ref hosts[a], ref hosts[b]))
    var places: Array!{u32}
    places.resize(count)
    var sorted: Array!{IrHostFunction}
    sorted.reserve(count)
    for index in order
    {
        // The same function can be there twice.
        if sorted.isEmpty() or compareHosts(ref sorted[sorted.count - 1], ref hosts[index]) != 0
        {
            sorted.add(hosts[index])
        }

        places[index] = cast(u32, sorted.count) - 1
    }

    module.hosts = #move sorted
    names.moveHosts(places.toSlice())
}

private func compareHosts(a, b: *const IrHostFunction)->s32
{
    let names = [a.library <=> b.library, a.archive <=> b.archive, a.name <=> b.name]
    for order in names where order != 0
    {
        return order
    }

    // The same function can be called in several ways.
    let flags = [cast(u8, a.isIndirect) <=> cast(u8, b.isIndirect),
                 cast(u8, a.isWindows) <=> cast(u8, b.isWindows),
                 a.params.count <=> b.params.count,
                 cast(u16, a.returnType) <=> cast(u16, b.returnType),
                 cast(u16, a.words[0]) <=> cast(u16, b.words[0]),
                 cast(u16, a.words[1]) <=> cast(u16, b.words[1])]
    for order in flags where order != 0
    {
        return order
    }

    for i in a.params.count where a.params[i] != b.params[i]
    {
        return cast(u16, a.params[i]) <=> cast(u16, b.params[i])
    }

    return 0
}

private struct ModuleOrder
{
    functions: Array!{u32}     // New index of each function
    values:    Array!{u32}     // New index of each value of the data
    ordered:   Array!{u32}     // Functions in their new order
    placed:    Array!{u32}     // Values in their new order
    first:     Array!{u32}     // For each value, its first link among `held`, then the end of the last one
    held:      Array!{u32}     // Links of the values, by offset for each one; their indices are those of [[LinkOwners]]
    waiting:   Array!{u64}     // What to visit next, the last one first; a value has the bit [[ValueBit]]
}

private const ValueBit = 1_u64 << 32

private impl ModuleOrder
{
    // Without `hasData`, the data stays as it is, and so does every function.
    mtd run(module: *IrModule, names: *ModuleNames, kept: [..] const u32, hasData: bool)
    {
        .functions.resize(module.functions.count)
        .functions.fill(NoValue)
        .values.resize(module.variables.count)
        .values.fill(NoValue)
        if hasData
        {
            .sortLinks(module, ref names.links)
        }

        for i in reversed(kept.count)
        {
            .waiting.add(kept[i])
        }

        for place in [module.interpreted, module.sources] where place != 0 and hasData
        {
            .waiting.insertAt(0, findVariable(module, place - 1) | ValueBit)
        }

        .visit(module, names, hasData)
        if module.trapped != NoValue
        {
            .waiting.add(module.trapped)
            .visit(module, names, hasData)
        }

        if hasData
        {
            .moveFunctions(module, names)
            let gains = .moveData(module, ref names.links)
            names.move(.functions.toSlice(), .values.toSlice(), gains.toSlice())
            .findLocals(module, names, kept)
        }
        else
        {
            for i in reversed(.functions.count) where .functions[i] == NoValue
            {
                .waiting.add(i)
            }

            .visit(module, names, hasData)
            .moveFunctions(module, names)
            names.move(.functions.toSlice())
        }

        orderTypes(module)
    }

    // Puts what a debugger shows in the order of the functions, and drops the types that nothing needs any more.
    func orderTypes(module: *IrModule)
    {
        let shown = ref module.shown
        if shown.types.isEmpty()
        {
            return
        }

        shown.globals.sort(func(a, b) => a.offset <=> b.offset)
        var places: Array!{u32}
        var kept:   Array!{u32}
        places.resize(shown.types.count)
        places.fill(NoValue)
        let place = func|ref places, ref kept|(type: u32)->u32
        {
            if type != NoValue and places[type] == NoValue
            {
                places[type] = cast(u32, kept.count)
                kept.add(type)
            }

            return type == NoValue ? NoValue : places[type]
        }

        for ref function in module.functions
        {
            for ref it in function.shown
            {
                it.type = place(it.type)
            }

            function.shownResult = place(function.shownResult)
        }

        for ref it in shown.globals
        {
            it.type = place(it.type)
        }

        // A type leads to others, which go after it.
        var types:   Array!{IrShownType}
        var members: Array!{IrShownMember}
        var next = 0_u64
        while next < kept.count
        {
            var type  = shown.types[kept[next]]
            let first = cast(u32, members.count)
            type.element = place(type.element)
            for i in type.first until type.first + type.members
            {
                var member = shown.members[i]
                member.type = place(member.type)
                members.add(member)
            }

            type.first = first
            types.add(type)
            next += 1
        }

        shown.types   = #move types
        shown.members = #move members
    }

    // Lists what each value of the data holds.
    mtd sortLinks(module: *const IrModule, links: *const LinkOwners)
    {
        // The place after each value starts as the number of its links, and ends as the place of the next one.
        .first.resize(module.variables.count + 1)
        .first.fill(0)
        for owner in links.places
        {
            .first[owner + 1] += 1
        }

        for i in module.variables.count
        {
            .first[i + 1] += .first[i]
        }

        var next: Array!{u32} = .first
        .held.resize(links.places.count)
        for owner, link in links.places
        {
            .held[next[owner]] = cast(u32, link)
            next[owner]        += 1
        }

        for i in module.variables.count where .first[i + 1] - .first[i] > 1
        {
            let list     = .held.toSlice()[.first[i] until .first[i + 1]]
            var isSorted = true
            for k in 1 until list.count
            {
                isSorted = isSorted and offsetOf(module, list[k - 1]) < offsetOf(module, list[k])
            }

            if not isSorted
            {
                Slice.sort(list, func|module|(a, b) => offsetOf(module, a) <=> offsetOf(module, b))
            }
        }
    }

    #[Swag.Inline]
    func offsetOf(module: *const IrModule, link: u32)->u64
    {
        let count = module.relocations.count
        return link < count ? module.relocations[link].offset : module.distances[link - count]
    }

    mtd visit(module: *const IrModule, names: *const ModuleNames, hasData: bool)
    {
        while not .waiting.isEmpty()
        {
            let item  = .waiting.popBack()
            let index = cast #wrap (u32, item)
            let start = .waiting.count
            if item & ValueBit != 0
            {
                if .values[index] != NoValue
                {
                    continue
                }

                .values[index] = cast(u32, .placed.count)
                .placed.add(index)
                for i in .first[index] until .first[index + 1]
                {
                    let link       = .held[i]
                    let isFunction = link < module.relocations.count and module.relocations[link].isFunction
                    .waiting.add(isFunction ? module.relocations[link].target : names.links.targets[link] | ValueBit)
                }
            }
            else
            {
                if .functions[index] != NoValue
                {
                    continue
                }

                .functions[index] = cast(u32, .ordered.count)
                .ordered.add(index)
                for ref it in names.lists[index].names
                {
                    if it.op == .Call or it.op == .FuncAddress
                    {
                        if .functions[it.index] == NoValue
                        {
                            .waiting.add(it.index)
                        }
                    }
                    else if it.op == .GlobalAddress and hasData and .values[it.index] == NoValue
                    {
                        .waiting.add(it.index | ValueBit)
                    }
                }
            }

            // The first one is visited first.
            Slice.reverse(.waiting.toSlice()[start until .waiting.count])
        }
    }

    mtd moveFunctions(module: *IrModule, names: *ModuleNames)
    {
        var functions: Array!{IrFunction}
        var lists:     Array!{NameList}
        functions.reserve(.ordered.count)
        lists.reserve(.ordered.count)
        for index in .ordered
        {
            functions.add(#move module.functions[index])
            lists.add(names.lists[index])
        }

        module.functions = #move functions
        names.lists      = #move lists

        for ref it in module.relocations where it.isFunction
        {
            // The data that holds it can be left out.
            it.target = .functions[it.target]
        }

        if module.trapped != NoValue
        {
            module.trapped = .functions[module.trapped]
        }
    }

    // Returns what each value gains, by its old index.
    mtd moveData(module: *IrModule, links: *LinkOwners)->Array!{u64}
    {
        var gains: #returntype
        var size = 0_u64
        gains.resize(module.variables.count)
        for index in .placed
        {
            let it    = module.variables[index]
            let place = Memory.align(size, it.align)
            gains[index] = place - #wrap it.offset
            size         = place + it.size
        }

        var data:        Array!{u8}
        var variables:   Array!{IrVariable}
        var relocations: Array!{IrRelocation}
        var distances:   Array!{u64}
        var moved, last: LinkOwners     // The addresses, then the distances
        data.reserve(size)
        variables.reserve(.placed.count)
        relocations.reserve(module.relocations.count)
        distances.reserve(module.distances.count)
        for index, owner in .placed
        {
            var it = module.variables[index]
            data.resize(it.offset + #wrap gains[index])
            data.add(module.data.toSlice()[it.offset until it.offset + it.size - 1])
            data.add(0)
            it.offset += #wrap gains[index]
            variables.add(it)
            for i in .first[index] until .first[index + 1]
            {
                let link   = .held[i]
                let target = links.targets[link]
                let list   = link < module.relocations.count ? ref moved : ref last
                list.places.add(cast(u32, owner))
                list.targets.add(target == NoValue ? NoValue : .values[target])
                if link >= module.relocations.count
                {
                    let distance = link - module.relocations.count
                    distances.add(module.distances[distance] + #wrap gains[index])
                    moved.ends.add(links.ends[distance] + #wrap gains[target])
                    continue
                }

                var relocation = module.relocations[link]
                relocation.offset += #wrap gains[index]
                relocation.target += #wrap target == NoValue ? 0 : gains[target]
                relocations.add(relocation)

                // The bytes of the address are written later, whatever is there.
                let before = cast(*u64, ref data[relocation.offset])
                deref before = wordOfParts(relocation.parts, 0, deref before)
            }
        }

        moved.places.add(last.places.toSlice())
        moved.targets.add(last.targets.toSlice())
        deref links = #move moved
        for place in [ref module.interpreted, ref module.sources] where deref place != 0
        {
            deref place += #wrap gains[findVariable(module, deref place - 1)]
        }

        var count = 0_u64
        for i in module.shown.globals.count
        {
            var it    = #copy module.shown.globals[i]
            let owner = findVariable(module, it.offset)
            if owner != NoValue and .values[owner] != NoValue
            {
                it.offset += #wrap gains[owner]
                module.shown.globals[count] = it
                count     += 1
            }
        }

        module.shown.globals.resize(count)
        module.data        = #move data
        module.variables   = #move variables
        module.relocations = #move relocations
        module.distances   = #move distances
        writeDistances(module, links.ends.toSlice())
        return gains
    }

    // Tells which functions only direct calls reach, among those that stay.
    mtd const findLocals(module: *IrModule, names: *const ModuleNames, kept: [..] const u32)
    {
        var starts: Array!{u32}
        for function in kept
        {
            starts.add(.functions[function])
        }

        markLocal(module, starts.toSlice())
        for ref list in names.lists
        {
            for ref it in list.names where it.op == .FuncAddress
            {
                module.functions[it.index].isLocal = false
            }
        }
    }
}
