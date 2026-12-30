#global internal
#global namespace Semantic

using Core

// Runs what the program runs when it is compiled, and keeps in its data what this writes in its variables.
//
// The `#run` of the other modules come first. Those of the program itself only run here when it becomes a file.
func runAtBuild(program: *Program)
{
    // A program of tests can expect some errors: the rest of it runs.
    if program.hasRuntime or program.errors != 0 and not program.guardsTests
    {
        return
    }

    // What only checks something did it when the module was compiled.
    var others: Array!{u32}
    for index in startOrder(program, .Run) where program.functions[index].target != NoValue and
                                                 program.units[program.functions[index].unit].isLazy
    {
        var used: HashSet!{u64}
        listVariables(program, index, ref used)
        for start in used where isOfModule(program, start, program.units[program.functions[index].unit].module)
        {
            others.add(index)
            break
        }
    }

    var runs: Array!{u32}
    for ref info, i in program.functions where program.isFile and
                                               info.kind == .Run and
                                               info.target != NoValue and
                                               not program.units[info.unit].isLazy
    {
        runs.add(cast(u32, i))
    }

    evaluateOthers(program, ref others)
    program.ranImports = true
    if (program.errors == 0 or program.guardsTests) and not runs.isEmpty()
    {
        evaluateStarted(program, ref runs)
    }
}

// Reports the variables of a module that a `#run` changes while a `#run` of another file uses them.
//
// The `#run` of one file run in the order they are written. Those of two files run in an order that depends on the
// names of the files, which must not change any value. What a `#run` writes in another module is not kept.
func checkSharedRuns(program: *Program)
{
    if program.hasRuntime
    {
        return
    }

    // What already failed has no code to read.
    var broken: HashSet!{u32}
    if program.errors != 0
    {
        for function in brokenFunctions(program)
        {
            broken.add(function)
        }
    }

    var runs: Array!{u32}
    var files: HashSet!{u32}
    for ref info, i in program.functions where info.kind == .Run and
                                               info.target != NoValue and
                                               not program.units[info.unit].isLazy and
                                               not program.units[info.unit].isOwn and
                                               not reachesAny(program, cast(u32, i), ref broken)
    {
        runs.add(cast(u32, i))
        files.add(info.unit)
    }

    if files.count < 2
    {
        return
    }

    // The place of the error follows the names of the files, not the order in which they were loaded.
    runs.sort(func|program|(a, b)
    {
        let first  = ref program.functions[a]
        let second = ref program.functions[b]
        let order  = program.units[first.unit].source.path <=> program.units[second.unit].source.path
        return order != 0 ? order : first.node <=> second.node
    })

    var used:    Array!{HashSet!{u64}}
    var changed: Array!{HashSet!{u64}}
    used.resize(runs.count)
    changed.resize(runs.count)
    for index, i in runs
    {
        listVariables(program, index, ref used[i])
        listChanged(program, index, ref changed[i])
    }

    // Each variable is reported once.
    var told: HashSet!{u64}
    for writer, i in runs
    {
        var places: Array!{u64}
        for place in changed[i] where isOfModule(program, place, program.units[program.functions[writer].unit].module)
        {
            places.add(place)
        }

        places.sort()
        let unit = program.functions[writer].unit
        for place in places where not told.contains(place)
        {
            for other, j in runs where program.functions[other].unit != unit and used[j].contains(place)
            {
                let symbol = ref program.symbols[program.variables.find(place).value]
                let name   = program.names.get(symbol.name)
                reportRun(program, writer, .SemaErrRunSharedVariable, name)
                reportRun(program, other, .SemaNoteOtherRun, name)
                told.add(place)
                break
            }
        }
    }
}

private func reportRun(program: *Program, index: u32, id: DiagnosticId, name: string)
{
    let info = ref program.functions[index]
    program.reportToken(info.unit, id, program.treeOf(info.unit).node(info.node).token, {"tok", name})
}

// Runs the `#run` of the imported modules, in one evaluation but for those that need the start of another module.
private func evaluateOthers(program: *Program, others: *Array!{u32})
{
    var waiting: Array!{u32}
    for index in others
    {
        if startsOfRuns(program, [index]).isEmpty()
        {
            waiting.add(index)
            continue
        }

        evaluateAll(program, ref waiting)
        waiting.clear()
        var one: Array!{u32}
        one.add(index)
        evaluateStarted(program, ref one)
    }

    evaluateAll(program, ref waiting)
}

// Runs functions of one module after the starts of the others that they need.
private func evaluateStarted(program: *Program, runs: *Array!{u32})
{
    // A function that starts a module can need a library that is not here: the others run again without it.
    for
    {
        let count = program.unstarted.count
        var all   = startsOfRuns(program, runs.toSlice())
        all.add(runs.toSlice())
        evaluateAll(program, ref all)
        if program.unstarted.count == count
        {
            break
        }
    }
}

// Notes that the function which was running starts a module with a library that is not on this machine, if it does.
//
// The variables that it would give a value have none, so what reads them cannot run here either.
func leaveStart(program: *Program, marker: *const void)->bool
    where ends program.unstarted
{
    if program.system == #os or program.runs.isEmpty()
    {
        return false
    }

    return leaveStart(program, program.runs[Math.min(deref cast(*const u32, marker), cast(u32, program.runs.count - 1))])
}

// Does the same for a function of the program.
func leaveStart(program: *Program, index: u32)->bool
    where ends program.unstarted
{
    let kind = program.functions[index].kind
    if kind != .Init and kind != .PreMain
    {
        return false
    }

    program.unstarted.add(index)
    listChanged(program, index, ref program.unset)
    return true
}

// Runs functions in one evaluation, or each one alone in a program of tests when one of them has an error.
private func evaluateAll(program: *Program, runs: *Array!{u32})
{
    if program.errors == 0
    {
        evaluateRuns(program, runs)
        if program.errors == 0 or not program.guardsTests or runs.count == 1
        {
            return
        }
    }

    for index in runs
    {
        // What already failed changes from one turn to the next.
        var broken: HashSet!{u32}
        for function in brokenFunctions(program)
        {
            broken.add(function)
        }

        if not reachesAny(program, index, ref broken)
        {
            var one: Array!{u32}
            one.add(index)
            evaluateRuns(program, ref one)
        }
    }
}

// Adds the function that an instruction calls or gives the address of to those that wait, the first time.
func queueNamed(inst: *const IrInst, seen: *HashSet!{u32}, waiting: *Array!{u32})
{
    if (inst.op == .Call or inst.op == .FuncAddress) and not seen.contains(inst.a)
    {
        seen.add(inst.a)
        waiting.add(inst.a)
    }
}

// Tells whether a function, or one that it names, is in `targets`.
private func reachesAny(program: *const Program, index: u32, targets: *const HashSet!{u32})->bool
{
    var waiting: Array!{u32}
    var seen:    HashSet!{u32}
    waiting.add(program.functions[index].target)
    seen.add(program.functions[index].target)
    while not waiting.isEmpty()
    {
        let next = waiting.popBack()
        if targets.contains(next)
        {
            return true
        }

        for ref inst in program.module.functions[next].code
        {
            queueNamed(inst, ref seen, ref waiting)
        }
    }

    return false
}

// Tells whether the variable at `start` belongs to a module.
private func isOfModule(program: *const Program, start: u64, module: u32)->bool
{
    let known = program.variables.tryFind(start)
    return known != null and program.units[program.symbols[known.value].unit].module == module
}

// Runs functions, in one evaluation: most of them call the same ones.
private func evaluateRuns(program: *Program, runs: *Array!{u32})
{
    if runs.isEmpty()
    {
        return
    }

    let first = deref ref program.functions[runs.back()]
    let node  = first.node
    var body  = Body.forConstants(program, first.unit, first.container)
    body.readsGlobals = true
    let place = Memory.align(program.module.data.count, 16)
    for index, i in runs
    {
        // Tells which one runs, for the messages.
        let builder = ref body.builder
        let address = builder.compute(.GlobalAddress, .I64, imm: place)
        body.store(Operand.place(Native.U32, address), Operand.constant(Native.U32, i))
        discard emitCall(ref body, .Call, targetOf(program, index), [], Native.Void, {}, node)
    }

    program.runs = #copy deref runs
    discard runExpression(ref body, Operand.constant(Native.U32, runs.count - 1), node)
    program.runs.clear()

    // The evaluation can use a function that nothing did.
    if program.observed == null
    {
        lowerNeeded(program)
    }
}

// Runs functions without any effect on the program, and adds to `places` the variables that they change. Returns false,
// without a message, when they do not end well.
func observeRuns(program: *Program, runs: *Array!{u32}, places: *HashSet!{u64})->bool
{
    let hadErrors = program.errors
    program.observed = places
    program.isObserved = false
    evaluateRuns(program, runs)
    program.observed = null
    return program.isObserved and program.errors == hadErrors
}

// Returns the node of the `#run` that an evaluation was in, and gives its source to `body`.
//
// Without one, this returns `node`.
func placeOfRun(body: *Body, marker: *const void, node: NodeId)->NodeId
{
    let program = body.program
    if program.runs.isEmpty()
    {
        return node
    }

    let index = deref cast(*const u32, marker)
    let info  = ref program.functions[program.runs[Math.min(index, cast(u32, program.runs.count - 1))]]
    body.unit = info.unit
    return info.node
}

// Copies to the data of the program the variables that an evaluation changed.
//
// Those of a module without a `#run` that ran keep the values that this module gives them.
func keepVariables(body: *Body, reader: *ResultReader)
    where ends reader.doubts
{
    let program = body.program
    if let places = program.observed
    {
        for start, id in program.variables
        {
            let symbol = ref program.symbols[id]
            if not program.units[symbol.unit].isOwn and reader.isChanged(start, program.types.sizeOf(symbol.type))
            {
                places.add(start)
            }
        }

        program.isObserved = true
        return
    }

    let isOther = program.units[program.functions[program.runs.back()].unit].isLazy
    var modules: HashSet!{u32}
    for index in program.runs where program.functions[index].kind == .Run
    {
        let unit = ref program.units[program.functions[index].unit]
        if unit.isLazy == isOther
        {
            modules.add(unit.module)
        }
    }

    var changed: Array!{u64}
    for start, id in program.variables
    {
        let symbol = ref program.symbols[id]
        let unit   = ref program.units[symbol.unit]
        if not unit.isOwn and
           unit.isLazy == isOther and
           modules.contains(unit.module) and
           reader.isChanged(start, program.types.sizeOf(symbol.type))
        {
            changed.add(start)
        }
    }

    for start in changed
    {
        let symbol = deref ref program.symbols[program.variables.find(start).value]
        let size   = program.types.sizeOf(symbol.type)
        discard program.forgetAddresses(start, size)
        Memory.clear(program.module.data.storage() + start, size)
        if not reader.read(symbol.type, reader.start + start, start)
        {
            program.reportToken(symbol.unit, .SemaErrConstantStorageNotStatic, symbol.token)
        }
    }
}

// Keeps for the next `#run`, and for the program, the variables of its module that one with a value changed.
//
// They are kept together or not at all: one can tell what another one holds, such as a table made once.
func keepWrites(body: *Body, reader: *ResultReader)
{
    let program = body.program
    let own     = ref program.units[body.unit]
    if not body.keepsWrites or own.isLazy
    {
        return
    }

    var changed: Array!{u64}
    for start, id in program.variables
    {
        let symbol = ref program.symbols[id]
        let unit   = ref program.units[symbol.unit]

        // The threads of the program do not see what this one leaves in its copy of a `tls` variable, which has a key.
        if not unit.isOwn and
           not unit.isLazy and
           unit.module == own.module and
           symbol.value.count == 0 and
           reader.isChanged(start, program.types.sizeOf(symbol.type))
        {
            changed.add(start)
        }
    }

    if changed.isEmpty()
    {
        return
    }

    changed.sort()
    var copies: Array!{u64}
    reader.isWhole = true
    for start in changed
    {
        let type = program.symbols[program.variables.find(start).value].type
        let copy = program.addData(program.types.sizeOf(type), Math.max(cast(u64, program.types.get(type).align), 1))
        if not reader.read(type, reader.start + start, copy)
        {
            return
        }

        copies.add(copy)
    }

    for start, i in changed
    {
        let size = program.types.sizeOf(program.symbols[program.variables.find(start).value].type)
        discard program.forgetAddresses(start, size)
        program.copyData(start, copies[i], size)
    }

    program.changeCount += 1
}

// Lists the functions that start the modules on which `runs` depend, all of the same module.
private func startsOfRuns(program: *Program, runs: [..] const u32)->Array!{u32}
{
    var used: HashSet!{u64}
    for index in runs
    {
        listVariables(program, index, ref used)
    }

    return chooseStarts(program, program.units[program.functions[runs[0]].unit].module, ref used, withRuns: false)
}

// Lists the variables, by their place in the data, that a function and those it names use.
func listVariables(program: *const Program, index: u32, places: *HashSet!{u64})
{
    var waiting: Array!{u32}
    var seen:    HashSet!{u32}
    waiting.add(program.functions[index].target)
    seen.add(program.functions[index].target)
    while not waiting.isEmpty()
    {
        for ref inst in program.module.functions[waiting.popBack()].code
        {
            if inst.op == .GlobalAddress
            {
                let place = variableAt(program, inst.imm)
                if place != Swag.U64.Max
                {
                    places.add(place)
                }
            }
            else
            {
                queueNamed(inst, ref seen, ref waiting)
            }
        }
    }
}

// Returns the place of the variable of the program that holds a byte of the data, or the maximum.
func variableAt(program: *const Program, offset: u64)->u64
{
    if offset >= program.module.data.count
    {
        return Swag.U64.Max
    }

    let start = program.dataMap.starts[program.dataMap.indexOf(offset)]
    let known = program.variables.tryFind(start)
    return known != null and not program.units[program.symbols[known.value].unit].isOwn ? start : Swag.U64.Max
}
