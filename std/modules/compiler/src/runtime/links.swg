#global internal

using Core

// Describes how a program shares its state with the others of the same process that this compiler made.
//
// Each file has its own copy of the runtime, and of the modules that it takes from their sources. Their variables must
// still be the same ones everywhere: the first file that has one owns it, and the others reach it through a slot, which
// their start fills. The variables of a library belong to it. The program comes before its libraries, then each library
// before those that need it, so the program owns the state of the runtime and pays nothing to reach it.
//
// A module that several files hold starts and ends once too. A mark that they share, as they do a variable, tells whether
// it started. The libraries start before the modules of the program, so the first of them that has the module starts it.
// The file that owns the mark ends it: it ends after all the others.
struct ProgramLinks
{
    libraries: [..] const string = []          // Libraries of other programs that this one starts, each one after those it needs
    modules:   [..] const u32    = []          // Modules of the program that these libraries hold
    own:       u32               = NoValue     // Module that this library gives to other programs, or `NoValue` for a program
    name:      string            = ""          // Name of this library
}

// Names the functions of a library that a program calls when it starts and when it ends.
const StartSuffix = "#start"
const StopSuffix  = "#stop"

// Names the runtime function that finds the shared variables.
const LinkerName = "Swag.__linkVariables"

private struct LinkedSlot
{
    key:    u64
    place:  u64     // Where to write the address
    offset: u64     // What to add to the address of the variable
}

// Holds the mark of a module that other programs can hold too.
private struct ModuleMark
{
    module: u32     // Its index
    place:  u64     // Where the mark of this program is
    claim:  u64     // In a library, where it keeps whether it starts the module
}

private struct ProgramLinker
{
    program:   *LoweredProgram
    links:     ProgramLinks
    variables: Array!{LinkedVariable}     // In the order of their places
    known:     HashTable!{u64, u64}       // Slot of each variable that another program owns, by the place of the variable
    slots:     Array!{LinkedSlot}
    copies:    Array!{u32}            // Relocations that stay the address of the copy here
    marks:     Array!{ModuleMark}     // One for each module that starts or ends here, unless only this program can hold it
    claim:     u32 = NoValue          // In a library, function that sets the marks
}

// Makes a program share its variables with its libraries, or a library with the programs that use it.
//
// `exports` receives what the programs call in a library.
func linkProgram(program: *LoweredProgram, links: ProgramLinks, runtime: *NativeRuntime, exports: *Array!{NativeExport}, names: *Array!{String})
{
    var linker = ProgramLinker{program: program, links: links, variables: program.variables}
    linker.addMarks()
    linker.variables.sort(func(a, b) => a.offset <=> b.offset)
    let functions = ref program.module.functions
    linker.keepOwnEnds()
    linker.guardModules()
    for i in functions.count
    {
        linker.redirect(ref functions[i])
    }

    linker.redirectData()

    let table  = linker.writeTables()
    let finder = findNamed(ref program.module, LinkerName)
    if links.own == NoValue
    {
        linker.startLibraries(table, finder, runtime)
        return
    }

    // The program that uses the library starts the runtime.
    dropEntry(program, "Swag.__startProgram")
    names.reserve(2)
    for suffix in [StartSuffix, StopSuffix]
    {
        names.add(String.join(links.name, suffix))
    }

    exports.add(NativeExport{addStart(program, table, finder, linker.claim), names[0].toString()})
    exports.add(NativeExport{addStop(program), names[1].toString()})
}

private impl ProgramLinker
{
    // Returns the variable that holds a place of the data when another program owns it, or null.
    mtd const foreignAt(offset: u64)->maybe *const LinkedVariable
    {
        var first = 0_u64
        var last  = .variables.count
        while first < last
        {
            let middle = (first + last) / 2
            if .variables[middle].offset <= offset
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        if first == 0
        {
            return null
        }

        let found = ref .variables[first - 1]
        return offset <= found.offset + found.size and .isForeign(found.module) ? found : null
    }

    mtd const isForeign(module: u32)->bool
    {
        return .links.own != NoValue ? module != .links.own : Slice.findLinear(.links.modules, module) != Swag.U64.Max
    }

    // Gives a mark to each module that starts or ends here and that another program can hold.
    mtd addMarks()
    {
        let program = .program
        for ref entry in program.entries where entry.module < program.moduleKeys.count
        {
            let key = program.moduleKeys[entry.module]
            if key == 0 or
               Slice.findLinear(.links.modules, entry.module) != Swag.U64.Max or
               .markOf(entry.module) != null
            {
                continue
            }

            let place = addVariable(ref program.module, 8, 8)
            .marks.add({entry.module, place, 0})
            .variables.add(LinkedVariable{key, place, 8, entry.module})
        }
    }

    mtd const markOf(module: u32)->maybe *const ModuleMark
    {
        for ref mark in .marks where mark.module == module
        {
            return mark
        }

        return null
    }

    // Makes the code that starts or ends such a module depend on its mark.
    //
    // A program owns the marks of its modules, and starts those that no library started. A library starts those that
    // [[claimModules]] gives it, and ends those whose mark it owns.
    mtd guardModules()
    {
        let program   = .program
        let isLibrary = .links.own != NoValue
        if isLibrary
        {
            .claimModules()
        }

        for ref entry in program.entries where entry.kind == .Need or entry.kind == .Init or entry.kind == .Drop
        {
            let mark = .markOf(entry.module)
            if mark == null or entry.kind == .Drop and (not isLibrary or .isEnd(entry.function))
            {
                continue
            }

            var guarded: IrFunction
            guarded.name = "guardModule"
            let first = guarded.addBlock()
            guarded.beginBlock(first)
            let isMet = entry.kind == .Drop ? .isOwned(ref guarded, mark) : isLibrary ? readData(ref guarded, .I8, mark.claim) : isNotSet(ref guarded, mark)
            let work  = guarded.addBlock()
            let next  = guarded.addBlock()
            guarded.emit(first, IrInst{op: .Branch, type: .I8, dst: isMet, a: work, b: next, position: NoValue})
            guarded.beginBlock(work)
            addCall(ref guarded, work, .Call, entry.function, [])
            guarded.emit(work, IrInst{op: .Jump, type: .Void, dst: NoValue, a: next, b: NoValue, position: NoValue})
            guarded.beginBlock(next)
            endFunction(ref guarded, next)
            entry.function = cast(u32, program.module.functions.count)
            program.module.functions.add(#move guarded)
        }
    }

    // Adds the function that sets every mark at once, before any module starts, and keeps which ones were not set: a
    // module can start in several times.
    mtd claimModules()
    {
        let module = ref .program.module
        var claim: IrFunction
        claim.name = "claimModules"
        claim.beginBlock(claim.addBlock())
        for ref mark in .marks
        {
            mark.claim = addVariable(module, 1, 1)
            writeData(ref claim, .I8, mark.claim, isNotSet(ref claim, mark))
            writeData(ref claim, .I64, mark.place, addNumber(ref claim, 1))
        }

        endFunction(ref claim, 0)
        .claim = cast(u32, module.functions.count)
        module.functions.add(#move claim)
    }

    // Returns whether a function ends the variables of a module: it looks at the owner of each one.
    mtd const isEnd(function: u32)->bool
    {
        for ref end in .program.ends where end.function == function
        {
            return true
        }

        return false
    }

    // Adds the test of a mark that no program before this one has.
    mtd isOwned(function: *IrFunction, mark: *const ModuleMark)->IrValue
    {
        let own   = .addressOfCopy(function, 0, mark.place)
        let place = function.addValue(.I64)
        let isMet = function.addValue(.I8)
        function.emit(0, IrInst{op: .GlobalAddress, type: .I64, dst: place, a: NoValue, b: NoValue, position: NoValue, imm: mark.place})
        function.emit(0, IrInst{op: .Eq, type: .I64, dst: isMet, a: place, b: own, position: NoValue})
        return isMet
    }

    // Returns the place of the slot that holds the address of a variable, which starts with that of the copy here.
    mtd slotOf(variable: *const LinkedVariable)->u64
    {
        let known = .known.tryFind(variable.offset)
        if known != null
        {
            return known.value
        }

        let module = ref .program.module
        let place  = addVariable(module, 8, 8)
        module.relocations.add(IrRelocation{offset: place, target: variable.offset})
        .known.add(variable.offset, place)
        .slots.add(LinkedSlot{variable.key, place, 0})
        return place
    }

    // Reads the address of the variables of other programs in their slots.
    mtd redirect(function: *IrFunction)
    {
        var isFound: bool
        for ref inst in function.code where inst.op == .GlobalAddress and .foreignAt(inst.imm) != null
        {
            isFound = true
            break
        }

        if not isFound
        {
            return
        }

        let code = #move function.code
        for ref block in function.blocks
        {
            let first = block.first
            let count = block.count
            block.first = cast(u32, function.code.count)
            for ref inst in code.toSlice()[first until first + count]
            {
                let variable = inst.op == .GlobalAddress ? .foreignAt(inst.imm) : null
                if variable == null
                {
                    function.code.add(inst)
                    continue
                }

                let offset  = inst.imm - variable.offset
                let slot    = function.addValue(.I64)
                let address = offset != 0 ? function.addValue(.I64) : inst.dst
                function.code.add(IrInst{op: .GlobalAddress, type: .I64, dst: slot, a: NoValue, b: NoValue, position: inst.position, imm: .slotOf(variable)})
                function.code.add(IrInst{op: .Load, type: .I64, dst: address, a: slot, b: NoValue, position: inst.position})
                if offset != 0
                {
                    let distance = function.addValue(.I64)
                    function.code.add(IrInst{op: .Const, type: .I64, dst: distance, a: NoValue, b: NoValue, position: inst.position, imm: offset})
                    function.code.add(IrInst{op: .Add, type: .I64, dst: inst.dst, a: address, b: distance, position: inst.position})
                }
            }

            block.count = cast(u32, function.code.count) - block.first
        }
    }

    // Leaves to each program the end of the variables that it owns.
    //
    // Those of a library end with it. Those of a module that several files hold belong to the first one, which only the
    // start tells: a library compares the address in the slot with the one of its copy.
    mtd keepOwnEnds()
    {
        let functions = ref .program.module.functions
        for ref end in .program.ends where .isForeign(end.module)
        {
            if .links.own == NoValue
            {
                var empty: IrFunction
                empty.name = functions[end.function].name
                discard empty.addBlock()
                empty.beginBlock(0)
                endFunction(ref empty, 0)
                functions[end.function] = #move empty
                continue
            }

            // Its code is a list of addresses, each one given to the function that ends what is there.
            let given = #move functions[end.function]
            var made: IrFunction
            made.name = given.name
            var block = made.addBlock()
            made.beginBlock(block)
            var place = 0_u64
            for ref inst in given.code where inst.op == .GlobalAddress or inst.op == .Call
            {
                if inst.op == .GlobalAddress
                {
                    place = inst.imm
                    continue
                }

                let variable = .foreignAt(place)
                let own      = .addressOfCopy(ref made, block, place)
                if variable == null
                {
                    addCall(ref made, block, .Call, inst.a, [own])
                    continue
                }

                let slot = made.addValue(.I64)
                let held = made.addValue(.I64)
                let same = made.addValue(.I8)
                made.emit(block, IrInst{op: .GlobalAddress, type: .I64, dst: slot, a: NoValue, b: NoValue, position: NoValue, imm: .slotOf(variable)})
                made.emit(block, IrInst{op: .Load, type: .I64, dst: held, a: slot, b: NoValue, position: NoValue})
                made.emit(block, IrInst{op: .Eq, type: .I64, dst: same, a: held, b: own, position: NoValue})
                let ended = made.addBlock()
                let next  = made.addBlock()
                made.emit(block, IrInst{op: .Branch, type: .I8, dst: same, a: ended, b: next, position: NoValue})
                made.beginBlock(ended)
                addCall(ref made, ended, .Call, inst.a, [own])
                made.emit(ended, IrInst{op: .Jump, type: .Void, dst: NoValue, a: next, b: NoValue, position: NoValue})
                block = next
                made.beginBlock(block)
            }

            endFunction(ref made, block)
            functions[end.function] = #move made
        }
    }

    // Reads the address of the copy that this program has of a variable, which its data holds: the code that names it
    // reads the slot instead.
    mtd addressOfCopy(function: *IrFunction, block: u32, place: u64)->IrValue
    {
        let module = ref .program.module
        let cell   = addVariable(module, 8, 8)
        .copies.add(cast(u32, module.relocations.count))
        module.relocations.add(IrRelocation{offset: cell, target: place})
        let address = function.addValue(.I64)
        let result  = function.addValue(.I64)
        function.emit(block, IrInst{op: .GlobalAddress, type: .I64, dst: address, a: NoValue, b: NoValue, position: NoValue, imm: cell})
        function.emit(block, IrInst{op: .Load, type: .I64, dst: result, a: address, b: NoValue, position: NoValue})
        return result
    }

    // The data can hold the address of such a variable too, which the start then changes.
    mtd redirectData()
    {
        let module = ref .program.module
        for i in module.relocations.count where not module.relocations[i].isFunction and module.relocations[i].parts == 0xFF
        {
            let it       = module.relocations[i]
            let variable = Slice.findLinear(.copies.toSlice(), cast(u32, i)) == Swag.U64.Max ? .foreignAt(it.target) : null
            if variable == null
            {
                continue
            }

            .slots.add(LinkedSlot{variable.key, it.offset, it.target - variable.offset})
            for ref place in module.variables where it.offset >= place.offset and it.offset < place.offset + place.size
            {
                place.isConstant = false
                break
            }
        }
    }

    // Writes what the start reads: `Swag.__ProgramLinks`, the variables of this program and the slots of the others.
    mtd writeTables()->u64
    {
        let module = ref .program.module
        var owned: Array!{LinkedVariable}
        for ref it in .variables where Slice.findLinear(.links.modules, it.module) == Swag.U64.Max
        {
            // The copy here serves when no program before this one has the variable.
            owned.add(it)
        }

        owned.sort(func(a, b) => a.key <=> b.key)
        let variables = addVariable(module, Math.max(owned.count, 1) * 16, 8)
        for ref it, i in owned
        {
            Math.writeLittleEndian(module.data.storage() + variables + i * 16, it.key)
            module.relocations.add(IrRelocation{offset: variables + i * 16 + 8, target: it.offset})
        }

        let slots = addVariable(module, Math.max(.slots.count, 1) * #sizeof(LinkedSlot), 8)
        for ref it, i in .slots
        {
            let place = slots + i * #sizeof(LinkedSlot)
            Math.writeLittleEndian(module.data.storage() + place, it.key)
            Math.writeLittleEndian(module.data.storage() + place + 16, it.offset)
            module.relocations.add(IrRelocation{offset: place + 8, target: it.place})
        }

        let table = addVariable(module, 40, 8)
        Math.writeLittleEndian(module.data.storage() + table + 16, owned.count)
        Math.writeLittleEndian(module.data.storage() + table + 32, .slots.count)
        module.relocations.add(IrRelocation{offset: table + 8, target: variables})
        module.relocations.add(IrRelocation{offset: table + 24, target: slots})
        return table
    }

    // Adds the function that starts the libraries once the runtime is ready, and the one that stops them.
    mtd startLibraries(table: u64, finder: u32, runtime: *NativeRuntime)
    {
        let module = ref .program.module
        var starts, stops: Array!{u32}
        for library in .links.libraries
        {
            for suffix, i in [StartSuffix, StopSuffix]
            {
                var host = IrHostFunction{name: String.join(library, suffix), library: library}
                if i == 0
                {
                    host.params.add(.I64)
                }

                (i ? ref stops : ref starts).add(cast(u32, module.hosts.count))
                module.hosts.add(#move host)
                runtime.imports.add(NativeImport{})
            }
        }

        var start: IrFunction
        start.name = "startLibraries"
        let block = start.addBlock()
        start.beginBlock(block)
        let chain = start.addValue(.I64)
        start.emit(block, IrInst{op: .GlobalAddress, type: .I64, dst: chain, a: NoValue, b: NoValue, position: NoValue, imm: table})
        for host in starts
        {
            addCall(ref start, block, .CallHost, host, [chain])
        }

        addCall(ref start, block, .Call, finder, [chain, chain])
        endFunction(ref start, block)
        module.functions.add(#move start)

        // The runtime must be ready first, and nothing of the program can run before.
        let entries = #move .program.entries
        let first   = cast(u32, module.functions.count - 1)
        var left    = stops.count
        for ref entry in entries
        {
            // A library ends after the modules that use it, and before those that it uses.
            while entry.kind == .Drop and left != 0 and entry.module < .links.modules[left - 1]
            {
                left -= 1
                .program.entries.add(LoweredEntry{.Drop, .addStopOf(stops[left])})
            }

            .program.entries.add(entry)
            if entry.kind == .Need and module.functions[entry.function].name == "Swag.__startProgram"
            {
                .program.entries.add(LoweredEntry{.Need, first})
            }
        }

        while left != 0
        {
            left -= 1
            .program.entries.add(LoweredEntry{.Drop, .addStopOf(stops[left])})
        }
    }

    // Adds the function that ends a library.
    mtd addStopOf(host: u32)->u32
    {
        var stop: IrFunction
        stop.name = "stopLibrary"
        discard stop.addBlock()
        stop.beginBlock(0)
        addCall(ref stop, 0, .CallHost, host, [])
        endFunction(ref stop, 0)
        .program.module.functions.add(#move stop)
        return cast(u32, .program.module.functions.count - 1)
    }
}

// Adds the function that a program calls to start this library, before the `#init` of the library.
private func addStart(program: *LoweredProgram, table: u64, finder, claim: u32)->u32
{
    var function: IrFunction
    function.name = "startLibrary"
    let chain = function.addValue(.I64)
    function.paramCount = 1
    let block = function.addBlock()
    function.beginBlock(block)
    let own = function.addValue(.I64)
    function.emit(block, IrInst{op: .GlobalAddress, type: .I64, dst: own, a: NoValue, b: NoValue, position: NoValue, imm: table})
    addCall(ref function, block, .Call, finder, [own, chain])
    addCall(ref function, block, .Call, claim, [])
    for kind in [EntryKind.Need, .Run, .Init]
    {
        for entry in program.entries where entry.kind == kind
        {
            addCall(ref function, block, .Call, entry.function, [])
        }
    }

    endFunction(ref function, block)
    program.module.functions.add(#move function)
    return cast(u32, program.module.functions.count - 1)
}

// Adds the function that a program calls to end this library.
private func addStop(program: *LoweredProgram)->u32
{
    var function: IrFunction
    function.name = "stopLibrary"
    let block = function.addBlock()
    function.beginBlock(block)
    for entry in program.entries where entry.kind == .Drop
    {
        addCall(ref function, block, .Call, entry.function, [])
    }

    endFunction(ref function, block)
    program.module.functions.add(#move function)
    return cast(u32, program.module.functions.count - 1)
}

// Adds the test of a mark that no program set yet, in the first block.
private func isNotSet(function: *IrFunction, mark: *const ModuleMark)->IrValue
{
    let state = readData(function, .I64, mark.place)
    let zero  = addNumber(function, 0)
    let isMet = function.addValue(.I8)
    function.emit(0, IrInst{op: .Eq, type: .I64, dst: isMet, a: state, b: zero, position: NoValue})
    return isMet
}

// Reads a value of the data, in the first block.
private func readData(function: *IrFunction, type: IrType, place: u64)->IrValue
{
    let address = function.addValue(.I64)
    let result  = function.addValue(type)
    function.emit(0, IrInst{op: .GlobalAddress, type: .I64, dst: address, a: NoValue, b: NoValue, position: NoValue, imm: place})
    function.emit(0, IrInst{op: .Load, type: type, dst: result, a: address, b: NoValue, position: NoValue})
    return result
}

// Writes a value in the data, in the first block.
private func writeData(function: *IrFunction, type: IrType, place: u64, value: IrValue)
{
    let address = function.addValue(.I64)
    function.emit(0, IrInst{op: .GlobalAddress, type: .I64, dst: address, a: NoValue, b: NoValue, position: NoValue, imm: place})
    function.emit(0, IrInst{op: .Store, type: type, dst: NoValue, a: address, b: value, position: NoValue})
}

private func addNumber(function: *IrFunction, value: u64)->IrValue
{
    let result = function.addValue(.I64)
    function.emit(0, IrInst{op: .Const, type: .I64, dst: result, a: NoValue, b: NoValue, position: NoValue, imm: value})
    return result
}

private func addCall(function: *IrFunction, block: u32, op: IrOp, callee: u32, arguments: [..] const IrValue)
{
    let first = cast(u32, function.arguments.count)
    function.arguments.add(arguments)
    function.emit(block, IrInst{op: op, type: .Void, dst: NoValue, a: callee, b: first, position: NoValue, imm: arguments.count})
}

private func endFunction(function: *IrFunction, block: u32)
{
    function.emit(block, IrInst{op: .Return, type: .Void, dst: NoValue, a: NoValue, b: NoValue, position: NoValue})
}

private func dropEntry(program: *LoweredProgram, name: string)
{
    let entries = #move program.entries
    for ref entry in entries where program.module.functions[entry.function].name != name
    {
        program.entries.add(entry)
    }
}

// Reserves zeroed bytes that the program can write.
private func addVariable(module: *IrModule, size: u64, align: u32)->u64
{
    let place = Memory.align(module.data.count, align)
    module.data.resize(place + size + 1)
    module.variables.add(IrVariable{place, size + 1, align, false})
    return place
}

private func findNamed(module: *const IrModule, name: string)->u32
{
    for ref function, i in module.functions where function.name == name
    {
        return cast(u32, i)
    }

    unreachable
}
