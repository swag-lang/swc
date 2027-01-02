#global public

using Core

// Tells where a function declared by a host source comes from.
struct HostOrigin
{
    public name:   string           // Full name in the source, as [[Compiler.IrHostFunction.name]]
    public origin: NativeImport     // Where the program finds it; without a symbol, by the last part of `name`
}

// Gives a function of the sources a name that other files can refer to.
struct FunctionExport
{
    public name:   string     // Full name in the source, as [[Compiler.IrFunction.name]]
    public symbol: maybe string = null     // Name for the other files, or null for the last part of `name`
}

// Selects how [[Compiler.compileProgram]] turns sources into a file.
struct ProgramOptions
{
    public lowering:     LoweringOptions                       // Mistakes that the program detects
    public level:        OptimizationLevel         = .Full     // Work of the optimizer
    public hosts:        [..] const HostOrigin     = []        // Functions of the sources without a body
    public exports:      [..] const FunctionExport = []        // Functions that other files can call
    public hasDebugInfo: bool                                  // Let a debugger show the lines of the sources
    public isTest:       bool                                  // Run the `#test` functions in place of `#main`
    public workers:      u32                                   // Largest number of threads, or zero for one per processor; the bytes do not depend on it
    public countsChecks: bool                                  // Fill [[Compiler.CompiledProgram.checks]]

    // Directory of the archives that the sources name, when they do not give a whole path, or nothing for the current one.
    public directory: string = ""

    // Name under which other programs of this compiler use this library, with the interface that
    // [[Compiler.writeInterface]] makes, or nothing. The program must be lowered with [[Compiler.LoweringOptions.describesLinks]].
    public interfaceName: string = ""

    // Libraries made that way which the program uses, each one after those it needs itself, with the module of the
    // program that holds the interface of each one.
    public libraries:       [..] const string = []
    public libraryModules:  [..] const u32    = []
    public libraryArchives: [..] const string = []     // Path of each one that is an archive, or nothing for a shared library
    public ownModule:       u32

    // File that keeps the optimized code for the next time, or nothing. Another one next to it, whose name also ends with
    // `.machine`, keeps the machine code. They are written again when much of them changed, and
    // change nothing to the bytes of the program. `keptState` must change with the compiler and with its options.
    public keptPath:  string = ""
    public keptState: u64

    // Kind of file, and the names in it.
    //
    // Its functions, its imports, its exports and its sources are chosen by [[Compiler.compileProgram]], which
    // ignores the ones given here.
    public native: NativeOptions = {output: .Executable}
}

// Holds the result of [[Compiler.compileProgram]].
struct CompiledProgram
{
    public bytes:      Array!{u8}         // The file, empty when the sources have an error
    public debugFile:  Array!{u8}         // Content of [[Compiler.NativeOptions.debugName]], or nothing
    public errorCount: u32                // Number of errors added to the sources
    public linked:     Array!{String}     // Paths of the archives and of the libraries that it looked for, with those that are not there
    public checks:     KeptChecks         // The tests that the program makes while it runs, when [[Compiler.ProgramOptions.countsChecks]] asks for them
}

// Compiles parsed sources to the bytes of a program that runs alone, or of a library.
//
// The process runs the `#run`, the `#init`, the `#main` then the `#drop` functions of the sources, and
// ends with code 0. A shared library runs the `#run` and the `#init` ones when it is loaded, and the
// `#drop` ones when it is unloaded. Nothing runs them for an object.
//
// [[Compiler.addNativeRuntime]] states what the functions print and how they stop on a mistake.
// [[Compiler.lowerSources]] states the machine parameters of an exported function.
//
// The errors of the sources are added to their syntax units, as [[Compiler.lowerSources]] does. It
// fails for what [[Compiler.buildNative]] refuses, when an executable has no `#main`, `#init` or `#drop`, or when no
// function has the name of an export.
//
// ```swag
// let source = try SourceFile.fromFile("hello.swg")
// var syntax: SyntaxUnit
// syntax.parse(ref source)
// if not syntax.diagnostics.hasErrors()
// {
//     let program = try compileProgram([LoweringSource{ref source, ref syntax}])
//     discard try File.writeAllBytes("hello", program.bytes.toSlice())
// }
// ```
func compileProgram(sources: [..] const LoweringSource, options: ProgramOptions = {})->CompiledProgram fail
{
    var lowering = options.lowering
    lowering.isFile   = true
    lowering.isLoaded = options.native.output == .SharedLibrary and options.interfaceName.count == 0
    lowering.system   = options.native.format == .Pe ? .Windows : .Linux
    var program = lowerSources(sources, lowering)
    return program.errorCount ? {errorCount: program.errorCount} : try finishProgram(ref program, sources, options)
}

// Turns a program without errors, which [[Compiler.lowerSources]] made from `sources`, into the bytes of a file.
//
// It does what [[Compiler.compileProgram]] does after the sources are checked, and ignores
// [[Compiler.ProgramOptions.lowering]]. The program is changed: it cannot be used again.
func finishProgram(program: *LoweredProgram, sources: [..] const LoweringSource, options: ProgramOptions = {})->CompiledProgram fail
{
    // What the analysis of the program used goes back to the system before the optimizer asks for as much.
    Swag.defaultAllocator().trim()

    var result: CompiledProgram
    let module    = ref program.module
    let isWindows = options.native.format == .Pe

    // The code is read once here, and once more when the optimizer changed it.
    var names: ModuleNames
    names.read(module, options.workers, program.lentCount)
    orderHosts(module, ref names)
    var runtime = addNativeRuntime(module, ref names, [], isWindows ? .Windows : .Linux, options.isTest)
    for i in runtime.imports.count
    {
        for ref it in options.hosts where module.hosts[i].name == it.name
        {
            runtime.imports[i]        = it.origin
            runtime.imports[i].symbol = it.origin.symbol orelse lastPart(it.name)
        }
    }

    var exports:   Array!{NativeExport}
    var linkNames: Array!{String}
    let isShared = options.interfaceName.count != 0
    if isShared or options.libraries.count
    {
        linkProgram(program,
                    {libraries: options.libraries, modules: options.libraryModules, own: isShared ? options.ownModule : NoValue, name: options.interfaceName},
                    ref runtime,
                    ref exports,
                    ref linkNames)
        names.read(module, options.workers)
    }

    // The interface of a library names it without what the system adds.
    for ref host in module.hosts
    {
        let place = Slice.findLinear(options.libraries, host.library.toString())
        if place == Swag.U64.Max
        {
            continue
        }

        if options.libraryArchives[place].count
        {
            host.archive = options.libraryArchives[place]
            host.library = ""
            continue
        }

        host.library.append(isWindows ? ".dll" : ".so")
    }

    // What the program writes through the streams of the C library only leaves them when it ends.
    var end = NoValue
    for i in module.hosts.count
    {
        if end == NoValue and isCLibrary(module.hosts[i].library.toString())
        {
            end = cast(u32, i)
        }
    }

    // The objects of other languages have constructors, and destructors that the C library runs.
    var inputs: LinkInputs
    var first = NoValue
    if options.native.output != .Object
    {
        inputs        = try readLinkInputs(program, options.directory, isWindows)
        result.linked = #move inputs.places
    }

    var writers: [..] const Semantic.PrivateWriter = []
    if options.native.output == .Executable and
       options.level != .None and
       options.hosts.count == 0 and
       options.exports.count == 0 and
       options.libraries.count == 0 and
       options.interfaceName.count == 0 and
       inputs.archives.isEmpty() and
       inputs.libraries.isEmpty()
    {
        dropFreeWrites(module, ref names, program.freeWrites)
        writers = program.privateWriters.toSlice()
    }

    if not inputs.archives.isEmpty()
    {
        first = cast(u32, module.hosts.count)
        module.hosts.add(IrHostFunction{name: Native.LinkedStart, archive: inputs.archives[0].name})
        runtime.imports.add(NativeImport{})
        if end == NoValue
        {
            // Only its library matters.
            end = first
        }
    }

    // Windows has no other way to end a process whose other threads still run.
    if (end != NoValue or isWindows) and options.native.output == .Executable
    {
        var host = isWindows and first != NoValue
                   ? IrHostFunction{name: Native.LinkedExit, archive: inputs.archives[0].name}
                   : end == NoValue
                   ? IrHostFunction{name: "ExitProcess", library: "kernel32.dll"}
                   : IrHostFunction{name: "exit", library: end == first ? Elf.LibraryC : module.hosts[end].library.toString()}
        host.params.add(.I32)
        end = cast(u32, module.hosts.count)
        module.hosts.add(#move host)
        runtime.imports.add(NativeImport{})
    }
    else
    {
        end = NoValue
    }

    // The names are those of the hosts, which do not move from here on.
    for i in runtime.imports.count where not module.hosts[i].library.isEmpty()
    {
        runtime.imports[i] = NativeImport{library: module.hosts[i].library.toString()}
    }

    for i in runtime.imports.count where not module.hosts[i].archive.isEmpty() and options.native.output != .Object
    {
        runtime.imports[i] = NativeImport{library: module.hosts[i].archive.toString()}
    }

    for ref it in options.exports
    {
        exports.add(NativeExport{try findFunction(module, it.name), it.symbol orelse lastPart(it.name)})
    }

    for ref it in program.functions where isShared and it.module == options.ownModule
    {
        exports.add(NativeExport{it.function, it.symbol.toString()})
    }

    var debugged: Array!{NativeSource}
    for ref source in sources where options.hasDebugInfo
    {
        debugged.add(NativeSource{source.file})
    }

    var native = options.native
    native.runPath    = options.libraries.count and not isWindows ? "$ORIGIN" : ""
    native.archives   = inputs.archives.toSlice()
    native.libraries  = inputs.libraries.toSlice()
    native.sources    = debugged.toSlice()
    native.entry      = NoValue
    native.exit       = end
    native.initialize = NoValue
    native.finalize   = NoValue
    native.trap       = runtime.trap
    native.fault      = runtime.fault
    native.imports    = runtime.imports.toSlice()
    native.exports    = exports.toSlice()
    switch native.output
    {
    case .Executable:
        let work = options.isTest ? EntryKind.Test : EntryKind.Main
        if not options.isTest and
           not hasEntry(program, .Main) and
           not hasEntry(program, .Init) and
           not hasEntry(program, .Drop)
        {
            fail Errors.BadParameterError{"the program has no `#main`"}
        }

        native.entry = addEntry(program, "main", [.Need, .Run, .Init, work, .Drop], ref runtime, sources, first, watch: runtime.watch)

    case .SharedLibrary:

        // The program that uses the library through its interface calls its start and its end. The loader only calls those
        // of the objects of other languages.
        let isAlone = not isShared
        let starts: [..] const EntryKind = isAlone ? [.Need, .Run, .Init] : []
        let stops:  [..] const EntryKind = isAlone ? [.Drop, .Stop] : []
        if isAlone and (hasEntry(program, .Need) or hasEntry(program, .Run) or hasEntry(program, .Init)) or first != NoValue
        {
            native.initialize = addEntry(program, "initialize", starts, ref runtime, sources, first)
        }

        var last = NoValue
        if first != NoValue
        {
            last = cast(u32, module.hosts.count)
            module.hosts.add(IrHostFunction{name: Native.LinkedStop, archive: inputs.archives[0].name})
            runtime.imports.add(NativeImport{library: inputs.archives[0].name})
            native.imports = runtime.imports.toSlice()
        }

        if isAlone and (hasEntry(program, .Drop) or hasEntry(program, .Stop)) or last != NoValue
        {
            native.finalize = addEntry(program, "finalize", stops, ref runtime, sources, NoValue, last)
        }

    case .Object where not isShared:

        // What holds the object can be a program in C, which only knows the lists that a linker joins.
        let hasStart = hasEntry(program, .Need) or hasEntry(program, .Run) or hasEntry(program, .Init)
        let hasStop  = hasEntry(program, .Drop) or hasEntry(program, .Stop)
        if hasStart
        {
            native.initialize = addEntry(program, "initialize", [.Need, .Run, .Init], ref runtime, sources)
        }

        if hasStop
        {
            native.finalize = addEntry(program, "finalize", [.Drop, .Stop], ref runtime, sources)
        }

    case .Object:
        break
    }

    names.readMore(module)
    dropInterpreter(module, ref names)
    let relays = options.level != .None ? ref program.borrowRelays : null
    dropUnused(module, ref names, ref native, ref exports, ordersData: true, writers: writers, relays: relays)

    // Any instruction can fault, and a debugger shows them all.
    let comparesPlaces = options.hasDebugInfo or native.fault != NoValue
    let isOptimized    = options.level != .None
    if isOptimized
    {
        splitConstants(module, ref names)
        markConstants(module, ref names)
    }

    var kept = KeptCode{state: options.keptState}
    native.constantSize = placeData(module, ref names, ref kept.places)
    if isOptimized and mergeFunctions(module, ref names, comparesPlaces)
    {
        dropUnused(module, ref names, ref native, ref exports)
    }

    // A debugger needs more than what the file has.
    let keepsCode = options.keptPath.count != 0 and options.level == .Full and not options.hasDebugInfo
    if keepsCode
    {
        kept.path = options.keptPath
        for ref source in sources
        {
            kept.addSource(source.file.path.toString(), cast([..] const u8, source.file.text()))
        }
    }

    optimizeModule(module, ref names, options.level, options.workers, code: keepsCode ? ref kept : null, places: kept.places.toSlice())
    if isOptimized
    {
        if not comparesPlaces
        {
            mergeTails(module, options.workers)
        }

        // Some functions are now copied in all their callers.
        names.read(module, options.workers)
        discard mergeFunctions(module, ref names, comparesPlaces)
        dropUnused(module, ref names, ref native, ref exports)
        shareWriteGuards(module, options.workers)
        specializeSmallWriteGuards(module, options.workers)
        if options.level == .Full and not options.hasDebugInfo
        {
            splitEntries(module, isWindows, options.workers)
            carryCopies(module, options.workers)
            shareSlots(module, options.workers)
            keepArguments(module, options.workers)
        }
    }

    if options.countsChecks
    {
        result.checks = KeptChecks.of(module)
    }

    // So does what the optimizer used, before the code is written.
    Swag.defaultAllocator().trim()

    let size = module.data.count
    Semantic.placeSources(module, sources, native.fault != NoValue, options.workers)
    native.constantSize += module.data.count - size

    var pieces = X64.KeptPieces{state: options.keptState}
    let path   = X64.KeptPieces.pathNextTo(options.keptPath)
    pieces.path  = path.toString()
    result.bytes = try buildNativeAgain(module, native, options.workers, ref result.debugFile, options.keptPath.count != 0 ? ref pieces : null)
    return result
}

// Deletes the code that [[Compiler.ProgramOptions.keptPath]] keeps for the next build, with its pieces.
internal func deleteKeptCode(path: string)
{
    discard catch File.delete(path)
    discard catch File.delete(X64.KeptPieces.pathNextTo(path))
}

// A local function has no indirect callers. Every reachable call must
// have its own proof that the destination stays private.
private func dropPrivateWrites(module: *IrModule, names: *ModuleNames, moved: [..] const u32, writers: [..] const Semantic.PrivateWriter)
{
    var calls: Array!{u64}
    calls.resize(module.functions.count)
    for list in names.lists
    {
        for ref it in list.names where it.op == .Call
        {
            calls[it.index] += 1
        }
    }

    for writer in writers
    {
        let target = moved[writer.target]
        let caller = moved[writer.caller]
        let guard  = moved[writer.guard]
        if target == NoValue or
           caller == NoValue or
           guard == NoValue or
           not module.functions[target].isLocal or
           calls[target] == 0
        {
            continue
        }

        let code = ref module.functions[caller]
        if writer.at >= code.code.count or
           code.code[writer.at].op != .Call or
           code.code[writer.at].a != target
        {
            continue
        }

        calls[target] -= 1
        if calls[target] != 0
        {
            continue
        }

        for ref it in names.lists[target].names where it.op == .Call and it.index == guard
        {
            deref it.inst = {op: .Nop, dst: NoValue, a: NoValue, b: NoValue, position: it.inst.position}
        }

        names.readAgain(module, target)
    }
}

// Removes the borrows of `borrows` in the functions whose calls all have a loan. `moved` gives the new index of each
// function, and `names` is up to date.
private func dropRelays(module: *IrModule, names: *ModuleNames, moved: [..] const u32, borrows: *const Semantic.BorrowRelays)
{
    if borrows.relays.isEmpty() or moved[borrows.enter] == NoValue
    {
        return
    }

    var calls: Array!{u32}
    calls.resize(module.functions.count)
    for list in names.lists
    {
        for ref it in list.names where it.op == .Call
        {
            calls[it.index] += 1
        }
    }

    // What the calls of a function protect in each parameter that it gives to others.
    struct Cover { calls: u32, bytes: u64 }
    var covers: HashTable!{u64, Cover}
    for loan in borrows.loans where moved[loan.caller] != NoValue and moved[loan.target] != NoValue
    {
        let target = moved[loan.target]
        let code   = ref module.functions[moved[loan.caller]].code
        if loan.at < code.count and code[loan.at].op == .Call and code[loan.at].a == target
        {
            let entry = ref covers.findOrAdd((cast(u64, target) << 32) | loan.param).value
            entry.bytes = entry.calls == 0 ? loan.bytes : Swag.min(entry.bytes, loan.bytes)
            entry.calls += 1
        }
    }

    var changed: Array!{u32}
    for relay in borrows.relays where moved[relay.function] != NoValue
    {
        let index = moved[relay.function]
        let cover = covers.tryFind((cast(u64, index) << 32) | relay.param)
        if not cover or
           not module.functions[index].isLocal or
           cover.value.calls != calls[index] or
           cover.value.bytes < relay.bytes
        {
            continue
        }

        // The code is the one that was judged, or nothing changes.
        let code   = ref module.functions[index].code
        let ends   = borrows.ends.toSlice()[relay.firstEnd until relay.firstEnd + relay.endCount]
        var isSame = isCallOf(code.toSlice(), relay.at, moved[borrows.enter])
        for at in ends
        {
            isSame = isSame and isCallOf(code.toSlice(), at, moved[borrows.leave])
        }

        if not isSame
        {
            continue
        }

        code[relay.at] = {op: .Nop, dst: NoValue, a: NoValue, b: NoValue, position: code[relay.at].position}
        for at in ends
        {
            code[at] = {op: .Nop, dst: NoValue, a: NoValue, b: NoValue, position: code[at].position}
        }

        // The borrows of a function follow each other.
        if changed.isEmpty() or changed.back() != index
        {
            changed.add(index)
        }
    }

    for index in changed
    {
        names.readAgain(module, index)
    }
}

// Tells whether the instruction `at` calls `target`.
private func isCallOf(code: [..] const IrInst, at, target: u32)->bool => at < code.count and code[at].op == .Call and code[at].a == target

// An allocator can call the registry directly before releasing memory.
// Its optional cache is an observable output even when no borrow is open.
private func noBorrowCache(code: *const IrFunction, call: *const IrInst)->bool
{
    if call.imm != 4
    {
        return false
    }

    let cache = code.arguments[call.b + 3]
    if cache < code.paramCount
    {
        return false
    }

    var found = false
    for ref inst in code.code where inst.dst == cache and inst.op != .Branch
    {
        if inst.op != .Const or inst.imm != 0
        {
            return false
        }

        found = true
    }

    return found
}

// Only a standalone executable owns the whole process. Keep the checks in libraries and objects.
private func dropFreeWrites(module: *IrModule, names: *ModuleNames, guards: [3] const u32)
{
    if guards[0] == NoValue and guards[1] == NoValue and guards[2] == NoValue
    {
        return
    }

    for list, i in names.lists
    {
        var changed = false
        for ref it in list.names where it.op == .Call
        {
            if it.index != guards[0] and
               it.index != guards[1] and
               (it.index != guards[2] or not noBorrowCache(ref module.functions[i], it.inst))
            {
                continue
            }

            // All bytes are free for what asks before a loop.
            let isQuery = it.inst.detail == GuardQuery
            deref it.inst = {op: isQuery ? .Const : .Nop, type: it.inst.type, dst: isQuery ? it.inst.dst : NoValue, a: NoValue, b: NoValue,
                             position: it.inst.position, imm: isQuery ? 1_u64 : 0_u64}
            changed = true
        }

        if changed
        {
            names.readAgain(module, cast(u32, i))
        }
    }
}

// Replaces what tells an interpreter by zero, as no interpreter runs the file.
private func dropInterpreter(module: *IrModule, names: *const ModuleNames)
{
    if module.interpreted == 0
    {
        return
    }

    let owner = findVariable(module, module.interpreted - 1)
    for list, i in names.lists where namesValue(list.names, owner)
    {
        let function = ref module.functions[i]
        for ref block in function.blocks
        {
            // The address comes from the same block, unless an optimizer already moved it.
            var address = NoValue
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if inst.op == .Load and inst.a == address and address != NoValue and inst.imm == 0
                {
                    deref inst = {op: .Const, type: inst.type, dst: inst.dst, a: NoValue, b: NoValue, position: inst.position}
                }
                else if inst.op == .GlobalAddress and inst.imm == module.interpreted - 1
                {
                    address = inst.dst
                }
                else if writesValue(inst) and inst.dst == address
                {
                    address = NoValue
                }
            }
        }
    }

    module.interpreted = 0
}

private func namesValue(names: [..] const ModuleName, value: u32)->bool
{
    for ref it in names where it.op == .GlobalAddress and it.index == value
    {
        return true
    }

    return false
}

// Removes the functions that the program cannot reach, and translates the indices of the others. With `ordersData`, it
// removes the data too, and puts everything in order.
private func dropUnused(module: *IrModule, names: *ModuleNames, native: *NativeOptions, exports: *Array!{NativeExport}, ordersData = false, writers: [..] const Semantic.PrivateWriter = [], relays: maybe *const Semantic.BorrowRelays = null)
{
    let entries = [ref native.entry, ref native.initialize, ref native.finalize, ref native.trap, ref native.fault]
    var kept: Array!{u32}
    for entry in entries where deref entry != NoValue
    {
        kept.add(deref entry)
    }

    for ref it in exports
    {
        kept.add(it.function)
    }

    // The order of the program does not depend on the one that it was checked in.
    let moved = ordersData ? orderModule(module, names, kept.toSlice()) : removeUnusedFunctions(module, names, kept.toSlice())
    if writers.count != 0
    {
        dropPrivateWrites(module, names, moved.toSlice(), writers)
    }

    if relays
    {
        dropRelays(module, names, moved.toSlice(), relays)
    }

    for entry in entries where deref entry != NoValue
    {
        deref entry = moved[deref entry]
    }

    for ref it in exports
    {
        it.function = moved[it.function]
    }

    native.exports = exports.toSlice()
}

// Tells whether a library is that of the C language, which keeps what the program writes through its streams.
private func isCLibrary(name: string)->bool
{
    for start in ["libc.so", "ucrtbase", "msvcrt"] where Utf8.startsWith(cast([..] const u8, name), start, .Latin1NoCase)
    {
        return true
    }

    return false
}

// Returns what follows the last dot of a full name.
internal func lastPart(name: string)->string
{
    let dot = Utf8.lastIndexOf(cast([..] const u8, name), '.')
    return dot == Swag.U64.Max ? name : name[dot + 1 until name.count]
}

private func findFunction(module: *const IrModule, name: string)->u32 fail
{
    for ref function, i in module.functions where function.name == name
    {
        return cast(u32, i)
    }

    fail Errors.BadParameterError{Errors.mkString(Format.toString("no function has the name `%` of an export", name).toString())}
}

private func hasEntry(program: *const LoweredProgram, kind: EntryKind)->bool
{
    for entry in program.entries where entry.kind == kind
    {
        return true
    }

    return false
}

// Adds the function that runs the entries of some kinds in order.
//
// The tests run only when [[Compiler.LoweredProgram.testGuard]] tells so, and `#main` runs in their place otherwise.
// The faults of such a process are those of an ordinary program.
private func addEntry(program: *LoweredProgram, name: string, kinds: [..] const EntryKind, runtime: *const NativeRuntime, sources: [..] const LoweringSource, linked = NoValue, unlinked = NoValue, watch = NoValue)->u32
{
    let release = runtime.release
    var function: IrFunction
    function.name = name
    var block = function.addBlock()
    function.beginBlock(block)
    if linked != NoValue
    {
        // The objects of other languages are ready before any code of the program.
        function.emit(block, IrInst{op: .CallHost, type: .Void, dst: NoValue, a: linked, b: 0, position: NoValue})
    }

    if watch != NoValue
    {
        // After what those objects handle, which stays theirs.
        function.emit(block, IrInst{op: .Call, type: .Void, dst: NoValue, a: watch, b: 0, position: NoValue})
    }

    if program.testGuard != NoValue and release != NoValue
    {
        let answer  = function.addValue(IrType.I8)
        let outside = function.addBlock()
        let start   = function.addBlock()
        function.emit(block, IrInst{op: .Call, type: IrType.I8, dst: answer, a: program.testGuard, b: 0, position: NoValue})
        function.emit(block, IrInst{op: .Branch, type: IrType.I8, dst: answer, a: start, b: outside, position: NoValue})
        function.beginBlock(outside)
        function.emit(outside, IrInst{op: .Call, type: .Void, dst: NoValue, a: release, b: 0, position: NoValue})
        function.emit(outside, IrInst{op: .Jump, type: .Void, dst: NoValue, a: start, b: NoValue, position: NoValue})
        block = start
        function.beginBlock(block)
    }

    for kind in kinds
    {
        if kind == .Test and program.testGuard != NoValue
        {
            let answer  = function.addValue(IrType.I8)
            let tests   = function.addBlock()
            let work    = function.addBlock()
            let outside = function.addBlock()
            function.emit(block, IrInst{op: .Call, type: IrType.I8, dst: answer, a: program.testGuard, b: 0, position: NoValue})
            function.emit(block, IrInst{op: .Branch, type: IrType.I8, dst: answer, a: tests, b: work, position: NoValue})
            for entries, i in [EntryKind.Test, .Main]
            {
                block = i == 0 ? tests : work
                function.beginBlock(block)
                block = addCalls(program, ref function, block, entries, runtime, sources)
                function.emit(block, IrInst{op: .Jump, type: .Void, dst: NoValue, a: outside, b: NoValue, position: NoValue})
            }

            block = outside
            function.beginBlock(block)
            continue
        }

        block = addCalls(program, ref function, block, kind, runtime, sources)
    }

    if unlinked != NoValue
    {
        function.emit(block, IrInst{op: .CallHost, type: .Void, dst: NoValue, a: unlinked, b: 0, position: NoValue})
    }

    function.emit(block, IrInst{op: .Return, type: .Void, dst: NoValue, a: NoValue, b: NoValue, position: NoValue})
    program.module.functions.add(#move function)
    return cast(u32, program.module.functions.count - 1)
}
