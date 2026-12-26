#global internal
#global namespace Semantic

using Core

// Holds a function that starts an imported module, with the variables of the program that it needs.
struct ModuleStart
{
    function:  u32               // The function
    isListed:  bool              // The variables are known
    isListing: bool              // They are being looked for
    used:      HashSet!{u64}     // Those that it can read or change, by their place in the data
    changed:   HashSet!{u64}     // Those that it changes, or that it can change when it does not run here
}

// Tells whether a function uses a variable that has no value, because what gives it one cannot run on this machine.
struct UnsetUse
{
    version: u64      // Version of the function
    count:   u32      // Number of these variables
    isUser:  bool     // It uses one
}

// Lists the functions that must run before an expression of `module`, which uses the variables `used` of the others, so
// that these have the value that the program finds in them.
//
// A module does not start before its own expressions: they see its variables as they are at first. Without `withRuns`,
// the `#run` of the modules already ran. With `last`, the expression is this function, which starts `module` itself:
// what comes after it does not count.
func chooseStarts(program: *Program, module: u32, used: *HashSet!{u64}, withRuns: bool, last = NoValue)->Array!{u32}
{
    findStarts(program)
    let isNeeded = neededModules(program, module, used)
    var isUsed: Array!{bool}
    for ref start in program.starts
    {
        if start.function == last
        {
            break
        }

        isUsed.add(false)
    }

    let count  = program.starts.count
    var isDone = used.isEmpty()
    while not isDone
    {
        isDone = true
        for i in isUsed.count where not isUsed[i]
        {
            let index = program.starts[i].function
            let info  = ref program.functions[index]
            let other = program.units[info.unit].module
            if other == module and last == NoValue or other != NoModule and not isNeeded[other] or info.kind == .Run and not withRuns or program.unstarted.contains(index)
            {
                continue
            }

            let isListed = listStart(program, i, withRuns)
            if program.starts.count != count
            {
                // Writing the function found others.
                return chooseStarts(program, module, used, withRuns, last)
            }

            if not isListed or program.unstarted.contains(index)
            {
                continue
            }

            // It can need what another module starts.
            let start = ref program.starts[i]
            for place in start.changed where used.contains(place)
            {
                isUsed[i] = true
                isDone    = false
                break
            }

            for place in start.used where isUsed[i]
            {
                used.add(place)
            }
        }
    }

    var result: #returntype
    for i in isUsed.count where isUsed[i]
    {
        result.add(program.starts[i].function)
    }

    return result
}

// Tells which modules an expression of `module` needs: the ones that it imports, those of the variables that it uses, which
// the arguments of a generic function can bring, and those behind them. The others of the program change nothing for it.
private func neededModules(program: *const Program, module: u32, used: *const HashSet!{u64})->Array!{bool}
{
    var result:  #returntype
    var waiting: Array!{u32}
    result.resize(program.modules.count)
    if module != NoModule
    {
        waiting.add(module)
    }

    for place in used
    {
        waiting.add(program.units[program.symbols[program.variables.find(place).value].unit].module)
    }

    while not waiting.isEmpty()
    {
        let next = waiting.popBack()
        if next == NoModule or result[next]
        {
            continue
        }

        result[next] = true
        waiting.add(program.modules[next].needs)
    }

    return result
}

// Adds to the list what was declared since the last time.
//
// The `#run` of a module comes after the `#init` of those it needs, and before its own, as when this module is compiled.
// Each `#premain` comes after them, as in the program.
private func findStarts(program: *Program)
{
    var places: HashTable!{u32, u64}
    for i in cast(u32, program.seenStarts) until cast(u32, program.functions.count)
    {
        let info = ref program.functions[i]
        if (info.kind == .Run or info.kind == .Init or info.kind == .PreMain) and program.units[info.unit].isLazy
        {
            places.add(i, Swag.U64.Max)
        }
    }

    program.seenStarts = program.functions.count
    if places.count == 0
    {
        return
    }

    for ref start, i in program.starts
    {
        places.add(start.function, i)
    }

    let runs  = startOrder(program, .Run)
    let inits = startOrder(program, .Init)
    var order: Array!{u32}
    var next  = 0_u64
    for index in inits
    {
        while next != runs.count and moduleOf(program, runs[next]) <= moduleOf(program, index)
        {
            order.add(runs[next])
            next += 1
        }

        order.add(index)
    }

    order.add(runs.toSlice()[next until runs.count])
    order.add(startOrder(program, .PreMain).toSlice())
    var known = #move program.starts
    for index in order where program.units[program.functions[index].unit].isLazy
    {
        let place = places.find(index).value
        if place == Swag.U64.Max
        {
            program.starts.add({function: index})
        }
        else
        {
            program.starts.add(#move known[place])
        }
    }
}

// Lists now the variables of the functions that start a module and that are in `wanted`.
//
// What a function changes can depend on what it asks the system: it is then looked for in each program.
func listStarts(program: *Program, wanted: *const HashSet!{u32})
{
    findStarts(program)
    let asksSystem = program.asksSystem
    var i = 0_u64
    while i < program.starts.count
    {
        let start = ref program.starts[i]
        if start.isListed or not wanted.contains(start.function)
        {
            i += 1
            continue
        }

        var known: HashSet!{u32}
        for ref it in program.starts where it.isListed
        {
            known.add(it.function)
        }

        let function = start.function
        program.asksSystem = false
        discard listStart(program, i, withRuns: true)
        for ref it in program.starts where program.asksSystem and it.isListed and not known.contains(it.function)
        {
            deref it = {function: it.function}
        }

        // Writing the function can have found others, and moved it.
        i = 0
        while program.starts[i].function != function
        {
            i += 1
        }

        i += 1
    }

    program.asksSystem = asksSystem
}

private func moduleOf(program: *const Program, function: u32)->u32 => program.units[program.functions[function].unit].module

// Writes what a start runs, then lists its variables. Returns false when it cannot run before the expression, which it
// needs itself.
private func listStart(program: *Program, place: u64, withRuns: bool)->bool
{
    let index = program.starts[place].function
    if program.starts[place].isListed or program.starts[place].isListing
    {
        return program.starts[place].isListed
    }

    program.starts[place].isListing = true
    let isWhole = writeStart(program, index)
    var used, changed: HashSet!{u64}
    if isWhole
    {
        listVariables(program, index, ref used)
        listChanged(program, index, ref changed)
        if not changed.isEmpty()
        {
            keepObserved(program, index, ref used, ref changed, withRuns)
        }
    }

    // Writing these functions can have found others that start a module.
    for ref start in program.starts where start.function == index
    {
        start.isListing = false
        start.isListed  = isWhole
        start.used      = #move used
        start.changed   = #move changed
        break
    }

    return isWhole
}

// Writes the functions that a start can call. Returns false when one of them is being written.
private func writeStart(program: *Program, index: u32)->bool
{
    var waiting: Array!{u32}
    var seen:    HashSet!{u32}
    waiting.add(targetOf(program, index))
    seen.add(waiting[0])
    while not waiting.isEmpty()
    {
        let target = waiting.popBack()
        let owner  = program.owners[target]
        if program.function(owner).bodyState == .Running
        {
            return false
        }

        writeFunction(program, owner)
        for ref inst in program.module.functions[target].code where (inst.op == .Call or inst.op == .FuncAddress) and not seen.contains(inst.a)
        {
            seen.add(inst.a)
            waiting.add(inst.a)
        }
    }

    return true
}

// Runs a start once, after those that it needs, and leaves in `changed` what it really changes.
//
// Most functions can lead to a variable that is only filled when something asks for it, such as the culture, which would
// make each start a need of each expression. What does not run here keeps all that it can change.
private func keepObserved(program: *Program, index: u32, used, changed: *HashSet!{u64}, withRuns: bool)
{
    var observed: HashSet!{u64}
    while true
    {
        // Another one that cannot start here is left out the next time.
        let count  = program.unstarted.count
        var needed = #copy deref used
        var runs   = chooseStarts(program, program.units[program.functions[index].unit].module, ref needed, withRuns, index)
        runs.add(index)
        if observeRuns(program, ref runs, ref observed)
        {
            break
        }

        if program.unstarted.count == count or program.unstarted.contains(index)
        {
            return
        }
    }

    var kept: HashSet!{u64}
    for place in changed where observed.contains(place)
    {
        kept.add(place)
    }

    deref changed = #move kept
}
