#global internal
#global namespace Semantic

using Core, Swag

// Holds what one module does when the program ends: its global variables run their `opDrop` after its own `#drop`.
struct ModuleEnd
{
    module:   u32     // Module, or `NoModule`
    function: u32     // Function that ends its variables
    waiting:  u32     // Function that waits for that one plus one, when the program starts before all its code is there, or zero
}

// Holds a global variable that the end of the program can have to drop.
struct GlobalVariable
{
    unit:     u32         // Source that declares it
    token:    TokenId     // Its name there
    type:     TypeId      // Its type
    offset:   u64         // Its place in the data
    function: u32         // Function that declares it, or `NoValue`
}

private struct EndedVariable
{
    variable:  GlobalVariable
    arguments: String     // Those of the generic declarations around the function that declares it
}

private struct PlacedFunction
{
    rank:  u64         // Place of its module
    unit:  u32         // Source
    token: TokenId     // Place in the source
    index: u32         // The function
}

// Notes a global variable, which the end of the program can have to drop.
func noteGlobal(program: *Program, unit: u32, token: TokenId, type: TypeId, offset: u64, function = NoValue)
    where ends program.globals
{
    if not program.units[unit].isOwn
    {
        program.globals.add({unit: unit, token: token, type: type, offset: offset, function: function})
    }
}

// Lists the functions of a kind in the order where the modules start: each module after those it needs, and in a module
// the order of the sources, whatever condition holds the function.
func startOrder(program: *const Program, kind: FunctionKind)->Array!{u32}
{
    var placed: Array!{PlacedFunction}
    for ref info, i in program.functions where info.kind == kind
    {
        placed.add({rankOf(program, info.unit), info.unit, program.units[info.unit].syntax.tree.node(info.node).token, cast(u32, i)})
    }

    placed.sort(func(a, b)
    {
        let byModule = a.rank <=> b.rank
        let byUnit   = a.unit <=> b.unit
        let byToken  = a.token <=> b.token
        return byModule != 0 ? byModule : byUnit != 0 ? byUnit : byToken != 0 ? byToken : a.index <=> b.index
    })
    var result: #returntype
    for ref it in placed
    {
        result.add(it.index)
    }

    return result
}

// Returns the place of the module of a source among the others: the sources of the compiler, then each module after
// those it needs, then what is in no module.
private func rankOf(program: *const Program, unit: u32)->u64
{
    return program.units[unit].isOwn ? 0 : cast(u64, program.units[unit].module) + 1
}

// Writes the functions that end the variables of each module, once all that the program uses is known.
//
// It can be called again when the program has more code. With `isSplit`, the program starts before: each module then has
// a function that waits for the rest of the code, which can use other variables.
func lowerEnds(program: *Program, isSplit = false)
    where ends program.ends
{
    var isChanged = isSplit
    if isSplit
    {
        for ref info in program.functions where info.bodyState == .Waiting and info.kind == .Normal
        {
            let module = program.units[info.unit].module
            if info.target != NoValue and not program.units[info.unit].isOwn
            {
                discard endOf(program, module)
            }
        }
    }

    // What drops a value can use other variables.
    while program.endedGlobals < program.globals.count
    {
        let first = program.endedGlobals
        program.endedGlobals = program.globals.count
        for i in first until program.endedGlobals
        {
            let it = program.globals[i]
            if lifetimeOf(program, it.type) & .Drop
            {
                discard hookTarget(program, it.type, .Drop)
                discard endOf(program, program.units[it.unit].module)
                isChanged = true
            }
        }

        lowerNeeded(program)
    }

    if not isChanged
    {
        return
    }

    for i in program.ends.count
    {
        discard writeEnd(program, ref program.ends[i])
        if isSplit
        {
            writeWaiting(program, ref program.ends[i])
        }
    }
}

// Returns what ends a module, which is added the first time.
private func endOf(program: *Program, module: u32)->*ModuleEnd
{
    for ref it in program.ends where it.module == module
    {
        return it
    }

    program.ends.add({module: module, function: addEnd(program)})
    return program.ends.backPtr()
}

private func addEnd(program: *Program)->u32
{
    return addFunction(program, {
        kind: .End,
        signatureState: .Done,
        bodyState: .Done,
        container: RootSymbol,
        returnType: Native.Void})
}

// Writes the function that ends the variables of a module: the last declared one first. With `links`, it only ends what
// the program reaches. Returns whether it ends any.
private func writeEnd(program: *Program, end: *const ModuleEnd, links: maybe *const DataLinks = null)->bool
{
    var list: Array!{EndedVariable}
    for ref it in program.globals where program.units[it.unit].module == end.module and lifetimeOf(program, it.type) & .Drop
    {
        if links == null or isAlwaysThere(program, it) or isReached(program, links, it.offset)
        {
            list.add({it, it.function == NoValue ? String{} : argumentsAround(program, it.function)})
        }
    }

    // Two copies of a generic function declare the same one. Which one was written first can change between two builds.
    list.sort(func(a, b)
    {
        let byUnit  = b.variable.unit <=> a.variable.unit
        let byToken = b.variable.token <=> a.variable.token
        let byText  = b.arguments <=> a.arguments
        return byUnit != 0 ? byUnit : byToken != 0 ? byToken : byText != 0 ? byText : b.variable.offset <=> a.variable.offset
    })
    var body = Body.forConstants(program, 0, RootSymbol)
    body.builder.start("Swag.endVariables", .Void)
    for ref it in list
    {
        emitHook(ref body, .Drop, Operand.place(it.variable.type, body.builder.compute(.GlobalAddress, .I64, imm: it.variable.offset)))
    }

    body.builder.leave()
    body.builder.finish()
    deref ref program.module.functions[program.function(end.function).target] = #move body.builder.target
    return not list.isEmpty()
}

// Returns the arguments of the generic declarations around a function, as text.
private func argumentsAround(program: *const Program, function: u32)->String
{
    var result: #returntype
    var place = program.functions[function].container
    while place != 0
    {
        let symbol = ref program.symbols[place]
        if symbol.index != 0 and (symbol.kind == .Block or symbol.kind == .Struct)
        {
            let instance = ref program.instances[symbol.index - 1]
            for i in program.generics[instance.generic].paramCount
            {
                result.append(argumentText(program, program.genericArgs[instance.firstArg + i], isFull: true))
                result.append(",")
            }
        }

        place = symbol.parent
    }

    return result
}

// Returns whether a variable is in the program whatever uses it: the module itself declares it, out of any function.
private func isAlwaysThere(program: *const Program, variable: *const GlobalVariable)->bool
{
    return variable.function == NoValue and not program.units[variable.unit].isLazy
}

private func isReached(program: *const Program, links: *const DataLinks, offset: u64)->bool
{
    let index = findVariable(ref program.module, offset)
    return index == NoValue or links.isReached[index]
}

// Leaves in the program only the end of the variables that it uses, once `result` has everything else.
//
// What an earlier build or another form of a function looked at does not count: only what the code of the module itself
// leads to, and what the end of these variables uses in turn.
func settleEnds(program: *Program, result: *LoweredProgram, isSplit: bool)
    where ends result.variables
{
    if result.errorCount != 0 or not program.describesLinks and program.ends.isEmpty()
    {
        return
    }

    var links: DataLinks
    findReached(program, result, ref links)
    var count = 0_u64
    for ref it in result.variables where not isImported(program, it.module) or isReached(program, ref links, it.offset)
    {
        let kept = deref it
        result.variables[count] = kept
        count += 1
    }

    result.variables.resize(count)
    for ref end in program.ends
    {
        // The first part of a program calls this function whatever it ends.
        if not writeEnd(program, end, ref links) and not isSplit
        {
            let target = program.function(end.function).target
            for i in reversed(result.entries.count) where result.entries[i].function == target
            {
                result.entries.removeAtOrdered(i)
            }

            for i in reversed(result.ends.count) where result.ends[i].function == target
            {
                result.ends.removeAtOrdered(i)
            }
        }
    }
}

private func isImported(program: *const Program, module: u32)->bool
{
    for ref unit in program.units where unit.module == module and module != NoModule
    {
        return unit.isLazy
    }

    return false
}

// Finds the variables that the program uses, from the functions of the module itself and from what runs without being
// called, but for the end of the variables.
private func findReached(program: *Program, result: *const LoweredProgram, links: *DataLinks)
{
    let module = ref program.module
    links.build(module, program.workers)
    for place in [module.interpreted, module.sources] where place != 0
    {
        links.reach(module, place - 1)
    }

    var isKnown: Array!{bool}
    var waiting: Array!{u32}
    isKnown.resize(module.functions.count)
    for ref end in program.ends
    {
        isKnown[program.function(end.function).target] = true
    }

    if module.trapped != NoValue
    {
        waiting.add(module.trapped)
    }

    for ref entry in result.entries
    {
        waiting.add(entry.function)
    }

    for ref info in program.functions where info.kind == .Normal and info.target < module.functions.count
    {
        if not program.units[info.unit].isLazy and
           not program.units[info.unit].isOwn and
           info.bodyState == .Done
        {
            waiting.add(info.target)
        }
    }

    // What drops a variable can use others.
    var isEnded: Array!{bool}
    isEnded.resize(program.globals.count)
    while true
    {
        follow(module, links, ref isKnown, ref waiting, program.workers)
        for ref it, i in program.globals where not isEnded[i] and lifetimeOf(program, it.type) & .Drop
        {
            if isAlwaysThere(program, it) or isReached(program, links, it.offset)
            {
                isEnded[i] = true
                links.reach(module, it.offset)
                waiting.add(hookTarget(program, it.type, .Drop))
            }
        }

        if waiting.isEmpty()
        {
            break
        }
    }
}

// What some functions lead to and that was not known before them.
private struct LedTo
{
    functions: Array!{u32}
    values:    Array!{u32}     // As the ones of [[DataLinks]]
}

// Marks the functions of `waiting` and all that they lead to. Several threads read the code of those that are as far.
private func follow(module: *const IrModule, links: *DataLinks, isKnown: *Array!{bool}, waiting: *Array!{u32}, workers: u32)
    where ends waiting
{
    var current: Array!{u32}
    var parts:   Array!{LedTo}
    links.follow(module, waiting)
    while not waiting.isEmpty()
    {
        current.clear()
        for function in waiting where not isKnown[function]
        {
            isKnown[function] = true
            current.add(function)
        }

        waiting.clear()
        parts.clear()
        parts.resize((current.count + GroupSize - 1) / GroupSize)
        forEachGroup(current.count, workers, func|module, ref links, ref isKnown, ref current, ref parts|(start, end: u64)
        {
            let part = ref parts[start / GroupSize]
            for i in start until end
            {
                for ref inst in module.functions[current[i]].code
                {
                    switch inst.op
                    {
                        case .Call, .FuncAddress where not isKnown[inst.a]:
                        part.functions.add(inst.a)

                        case .GlobalAddress where not links.isWhole:
                        let value = findVariable(module, inst.imm)
                        if value == NoValue or not links.isReached[value]
                        {
                            part.values.add(value)
                        }

                        default:
                        break
                    }
                }
            }
        })
        for ref part in parts
        {
            waiting.add(part.functions.toSlice())
            for value in part.values
            {
                links.reachValue(value)
            }
        }

        links.follow(module, waiting)
    }
}

// Writes the function that the first part of a program runs for a module, which waits for the rest of the code.
private func writeWaiting(program: *Program, end: *ModuleEnd)
{
    if end.waiting == 0
    {
        end.waiting = addEnd(program) + 1
    }

    var body = Body.forConstants(program, 0, RootSymbol)
    body.builder.start("Swag.awaitEnd", .Void)
    discard body.builder.call(.Call, .Void, program.function(end.function).target, [])
    body.builder.leave()
    body.builder.finish()
    deref ref program.module.functions[program.function(end.waiting - 1).target] = #move body.builder.target
}

// Adds what runs when the program ends: the modules in the other order than their starts, and for each one its `#drop`
// functions, then its variables.
func listEnds(program: *const Program, result: *LoweredProgram, isSplit: bool)
    where ends result.ends
    where ends result.entries
{
    let drops = startOrder(program, .Drop)
    var ranks: Array!{u64}
    for index in drops
    {
        ranks.add(rankOf(program, program.functions[index].unit))
    }

    for ref end in program.ends
    {
        ranks.add(cast(u64, end.module) + 1)
    }

    ranks.sort(func(a, b) => b <=> a)
    for rank, i in ranks where i == 0 or ranks[i - 1] != rank
    {
        for j in reversed(drops.count) where rankOf(program, program.functions[drops[j]].unit) == rank
        {
            result.entries.add(LoweredEntry{.Drop, program.functions[drops[j]].target, module: program.units[program.functions[drops[j]].unit].module})
        }

        for ref end in program.ends where cast(u64, end.module) + 1 == rank
        {
            let index  = isSplit and end.waiting != 0 ? end.waiting - 1 : end.function
            let target = program.functions[index].target
            result.entries.add(LoweredEntry{.Drop, target, module: end.module})
            result.ends.add(LinkedEnd{module: end.module, function: target})
        }
    }
}
