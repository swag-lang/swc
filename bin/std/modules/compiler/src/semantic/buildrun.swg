#global internal
#global namespace Semantic

using Core

// Runs what the program runs when it is compiled, and keeps in its data what this writes in its variables.
//
// The `#run` of the other modules come first. Those of the program itself only run here when it becomes a file.
func runAtBuild(program: *Program)
{
    if program.hasRuntime or program.errors != 0
    {
        return
    }

    var others: Array!{u32}
    var runs:   Array!{u32}
    for ref info, i in program.functions where info.kind == .Run and info.target != NoValue
    {
        if program.units[info.unit].isLazy
        {
            // What only checks something did it when the module was compiled.
            var used: HashSet!{u64}
            listVariables(program, cast(u32, i), ref used)
            for start in used where isOfModule(program, start, program.units[info.unit].module)
            {
                others.add(cast(u32, i))
                break
            }
        }
        else if program.isFile
        {
            runs.add(cast(u32, i))
        }
    }

    evaluateRuns(program, ref others)
    if program.errors == 0 and not runs.isEmpty()
    {
        addStarts(program, ref runs)
        evaluateRuns(program, ref runs)
    }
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
    lowerNeeded(program)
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
{
    let program = body.program
    let isOther = program.units[program.functions[program.runs.back()].unit].isLazy
    var modules: HashSet!{u32}
    for index in program.runs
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

// Adds before `runs` the functions that start the modules it depends on.
private func addStarts(program: *Program, runs: *Array!{u32})
{
    var starts: Array!{u32}
    for kind in [FunctionKind.Init, FunctionKind.PreMain]
    {
        for ref info, i in program.functions where info.kind == kind and
                                                   info.target != NoValue and
                                                   program.units[info.unit].isLazy
        {
            starts.add(cast(u32, i))
        }
    }

    if starts.isEmpty()
    {
        return
    }

    // Starting a module can need the variables of another one.
    var used:   HashSet!{u64}
    var isUsed: Array!{bool}
    isUsed.resize(starts.count)
    for index in runs
    {
        listVariables(program, index, ref used)
    }

    var isDone = false
    while not isDone
    {
        isDone = true
        for index, i in starts where not isUsed[i]
        {
            var own: HashSet!{u64}
            listVariables(program, index, ref own)
            var isShared = false
            for place in own
            {
                isShared = isShared or used.contains(place)
            }

            if not isShared
            {
                continue
            }

            isUsed[i] = true
            isDone    = false
            for place in own
            {
                used.add(place)
            }
        }
    }

    var all: Array!{u32}
    for index, i in starts where isUsed[i]
    {
        all.add(index)
    }

    all.add(runs.toSlice())
    deref runs = #move all
}

// Lists the variables, by their place in the data, that a function and those it names use.
private func listVariables(program: *const Program, index: u32, places: *HashSet!{u64})
{
    var waiting: Array!{u32}
    var seen:    HashSet!{u32}
    waiting.add(program.functions[index].target)
    seen.add(program.functions[index].target)
    while not waiting.isEmpty()
    {
        for ref inst in program.module.functions[waiting.popBack()].code
        {
            if inst.op == .GlobalAddress and inst.imm < program.module.data.count
            {
                let start = program.dataMap.starts[program.dataMap.indexOf(inst.imm)]
                let known = program.variables.tryFind(start)
                if known != null and not program.units[program.symbols[known.value].unit].isOwn
                {
                    places.add(start)
                }
            }
            else if (inst.op == .Call or inst.op == .FuncAddress) and not seen.contains(inst.a)
            {
                seen.add(inst.a)
                waiting.add(inst.a)
            }
        }
    }
}
