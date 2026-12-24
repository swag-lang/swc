#global internal

using Core

// Puts the functions and the data of a module in an order that only depends on what they do.
//
// A program can be checked in several orders, when an earlier build already checked a part of it. The functions follow the
// calls from `kept`, each one with what it uses after it, and the values of the data come the first time that one of
// them is used. Nothing else in the module may be left: call [[Compiler.removeUnusedFunctions]] before, with the data.
//
// Returns the new index of each function.
func orderModule(module: *IrModule, kept: [..] const u32)->Array!{u32}
{
    var order: ModuleOrder
    order.run(module, kept)
    return #move order.functions
}

// Puts the functions of the host in the order of their names, and gives their new places to the code.
func orderHosts(module: *IrModule)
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
    for ref function in module.functions
    {
        for ref inst in function.code where inst.op == .CallHost or inst.op == .HostAddress
        {
            inst.a = places[inst.a]
        }
    }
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
    functions: Array!{u32}             // New index of each function
    values:    Array!{u32}             // New index of each value of the data
    ordered:   Array!{u32}             // Functions in their new order
    placed:    Array!{u32}             // Values in their new order
    first:     Array!{u32}             // For each value, its first link among `links`, then the end of the last one
    links:     Array!{OrderedLink}     // Addresses and distances of the data, by offset
    waiting:   Array!{u64}             // What to visit next, the last one first; a value has the bit [[ValueBit]]
}

// Tells what the data leads to from one of its places.
private struct OrderedLink
{
    offset: u64
    item:   u64     // As in [[ModuleOrder.waiting]]
}

private const ValueBit = 1_u64 << 32

private impl ModuleOrder
{
    mtd run(module: *IrModule, kept: [..] const u32)
    {
        .functions.resize(module.functions.count)
        .functions.fill(NoValue)
        .values.resize(module.variables.count)
        .values.fill(NoValue)
        let targets = readDistances(module)
        let hasData = .readLinks(module, targets.toSlice())
        for i in reversed(kept.count)
        {
            .waiting.add(kept[i])
        }

        for place in [module.interpreted, module.sources] where place != 0 and hasData
        {
            .waiting.insertAt(0, findVariable(module, place - 1) | ValueBit)
        }

        .visit(module, hasData)
        if module.trapped != NoValue
        {
            .waiting.add(module.trapped)
            .visit(module, hasData)
        }

        // Nothing is left when the caller removed what is not used.
        for i in reversed(.functions.count) where .functions[i] == NoValue
        {
            .waiting.add(i)
        }

        .visit(module, hasData)
        for i in cast(u32, .values.count) where .values[i] == NoValue
        {
            .values[i] = cast(u32, .placed.count)
            .placed.add(i)
        }

        .moveFunctions(module)
        if hasData
        {
            .moveData(module, targets.toSlice())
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

    // Finds what each value of the data leads to. Returns whether every address belongs to a value.
    mtd readLinks(module: *IrModule, targets: [..] const u64)->bool
    {
        if module.variables.isEmpty()
        {
            return false
        }

        for ref it in module.relocations where findVariable(module, it.offset) == NoValue or
                                               not it.isFunction and
                                               findVariable(module, it.target) == NoValue
        {
            return false
        }

        for offset, i in module.distances where findVariable(module, offset) == NoValue or findVariable(module, targets[i]) == NoValue
        {
            return false
        }

        for ref function in module.functions
        {
            for ref inst in function.code where inst.op == .GlobalAddress and findVariable(module, inst.imm) == NoValue
            {
                return false
            }
        }

        for ref it in module.relocations
        {
            .links.add({it.offset, it.isFunction ? it.target : findVariable(module, it.target) | ValueBit})
        }

        for offset, i in module.distances
        {
            .links.add({offset, findVariable(module, targets[i]) | ValueBit})
        }

        .links.sort(func(a, b) => a.offset <=> b.offset)
        .first.resize(module.variables.count + 1)
        var at = 0_u32
        for i in module.variables.count
        {
            .first[i] = at
            let end = module.variables[i].offset + module.variables[i].size
            while at < .links.count and .links[at].offset < end
            {
                at += 1
            }
        }

        .first[module.variables.count] = at
        return true
    }

    mtd visit(module: *const IrModule, hasData: bool)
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
                    .waiting.add(.links[i].item)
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
                for ref inst in module.functions[index].code
                {
                    if inst.op == .Call or inst.op == .FuncAddress
                    {
                        if .functions[inst.a] == NoValue
                        {
                            .waiting.add(inst.a)
                        }
                    }
                    else if inst.op == .GlobalAddress and hasData
                    {
                        let value = findVariable(module, inst.imm)
                        if .values[value] == NoValue
                        {
                            .waiting.add(value | ValueBit)
                        }
                    }
                }
            }

            // The first one is visited first.
            Slice.reverse(.waiting.toSlice()[start until .waiting.count])
        }
    }

    mtd moveFunctions(module: *IrModule)
    {
        var functions: Array!{IrFunction}
        functions.reserve(.ordered.count)
        for index in .ordered
        {
            functions.add(#move module.functions[index])
        }

        module.functions = #move functions
        for ref function in module.functions
        {
            for ref inst in function.code where inst.op == .Call or inst.op == .FuncAddress
            {
                inst.a = .functions[inst.a]
            }
        }

        for ref it in module.relocations where it.isFunction
        {
            it.target = .functions[it.target]
        }

        if module.trapped != NoValue
        {
            module.trapped = .functions[module.trapped]
        }
    }

    mtd moveData(module: *IrModule, targets: [..] const u64)
    {
        var data:      Array!{u8}
        var variables: Array!{IrVariable}
        var moved:     Array!{u64}     // What each value gains, by its old index
        moved.resize(.placed.count)
        data.reserve(module.data.count)
        for index in .placed
        {
            var it = module.variables[index]
            data.resize(Memory.align(data.count, it.align))
            let place = data.count
            data.add(module.data.toSlice()[it.offset until it.offset + it.size - 1])
            data.add(0)
            moved[index] = place - #wrap it.offset
            it.offset    = place
            variables.add(it)
        }

        for ref function in module.functions
        {
            for ref inst in function.code where inst.op == .GlobalAddress
            {
                inst.imm += #wrap moved[findVariable(module, inst.imm)]
            }
        }

        for ref it in module.relocations
        {
            if not it.isFunction
            {
                it.target += #wrap moved[findVariable(module, it.target)]
            }

            // The bytes of the address are written later, whatever is there.
            it.offset += #wrap moved[findVariable(module, it.offset)]
            let before = cast(*u64, ref data[it.offset])
            deref before = wordOfParts(it.parts, 0, deref before)
        }

        var ends: Array!{u64}
        for target, i in targets
        {
            ends.add(target + #wrap moved[findVariable(module, target)])
            module.distances[i] += #wrap moved[findVariable(module, module.distances[i])]
        }

        for place in [ref module.interpreted, ref module.sources] where deref place != 0
        {
            deref place += #wrap moved[findVariable(module, deref place - 1)]
        }

        var count = 0_u64
        for i in module.shown.globals.count
        {
            var it    = #copy module.shown.globals[i]
            let owner = findVariable(module, it.offset)
            if owner != NoValue
            {
                it.offset += #wrap moved[owner]
                module.shown.globals[count] = it
                count     += 1
            }
        }

        module.shown.globals.resize(count)
        module.data      = #move data
        module.variables = #move variables
        writeDistances(module, ends.toSlice())
        module.relocations.sort(func(a, b) => a.offset <=> b.offset)
        module.distances.sort()
    }
}
