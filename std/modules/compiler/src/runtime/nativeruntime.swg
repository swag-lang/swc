#global public

using Core

// Tells how [[Compiler.buildNative]] uses what [[Compiler.addNativeRuntime]] added to a module.
struct NativeRuntime
{
    public trap:    u32     // Value of [[Compiler.NativeOptions.trap]]
    public fault:   u32     // Value of [[Compiler.NativeOptions.fault]]
    public release: u32     // Function that gives the faults back to an ordinary program, or [[Compiler.NoValue]]
    public watch:   u32     // Function that an executable calls first, to say why a fault ends it
    public choose:  u32     // Function that reads which tests the arguments ask for, from the list of all of them, or [[Compiler.NoValue]]
    public chosen:  u32     // Function that tells whether to run a test
    public begin:   u32     // Function that starts a test, whose name it takes, or [[Compiler.NoValue]]
    public end:     u32     // Function that ends the test
    public finish:  u32     // Function that ends all of them
    public imports: Array!{NativeImport}     // Origin of each host function, for [[Compiler.NativeOptions.imports]]
}

// Gives a lowered program native functions in place of the host functions of [[Compiler.RuntimeCall]].
//
// The printing ones write on the standard output what `Swag.print` writes. They become functions of the
// module. They need no library on Linux, and `kernel32.dll` on Windows. The host functions of the caller keep an empty import, for the caller to fill.
//
// The trap function writes the place and the reason on the error output, as
// `source.swg:12:5: error: integer overflow`, then ends the process with code 102. The places come from
// `sources`, the ones given to [[Compiler.lowerSources]]; without them, only the reason is written. With
// `isTest`, the program has what reports its tests, and on Linux an address that the process does not have stops
// it in the same way.
//
// An executable calls [[Compiler.NativeRuntime.watch]] first: a wrong pointer or too much stack then writes the reason
// on the error output, before the system ends the process as it does for any other program.
//
// Call it before [[Compiler.optimizeModule]]. The functions of the module and their data keep their
// index and their place, and the new ones follow. A host that supplies its own functions sets
// [[Compiler.IrHostFunction.address]] instead, or gives its own imports, and does not call it.
func addNativeRuntime(module: *IrModule, sources: [..] const LoweringSource = [], system = Swag.TargetOs.Linux, isTest = false)->NativeRuntime
    where ends module.functions
    where ends module.variables
{
    var names: ModuleNames
    names.read(module)
    return addNativeRuntime(module, ref names, sources, system, isTest)
}

// Does it for a module whose names are known, and leaves them up to date.
internal func addNativeRuntime(module: *IrModule, names: *ModuleNames, sources: [..] const LoweringSource, system: Swag.TargetOs, isTest: bool)->NativeRuntime
    where ends module.functions
    where ends module.variables
{
    var runtime = lowerRuntime(system)
    var result: #returntype
    var linker  = Linker{module: module, runtime: ref runtime.module}
    linker.functions.resize(runtime.module.functions.count)
    linker.functions.fill(NoValue)

    // A program that calls none of them gets the trap function only.
    let hostCount = module.hosts.count
    result.imports.resize(hostCount)
    var places: Array!{u32}
    places.resize(hostCount)
    places.fill(NoValue)
    for i in hostCount
    {
        const Prefix = "Swag."
        let name = module.hosts[i].name.toString()
        if not Utf8.startsWith(cast([..] const u8, name), Prefix)
        {
            continue
        }

        let call     = name[Prefix.count until name.count]
        let function = linker.findFunction(Format.toString("Host.%", call).toString())
        if function != NoValue
        {
            places[i] = linker.require(function)
        }
    }

    let report        = linker.require(linker.findFunction("Stop.report"))
    let stopsOnFaults = isTest and system == .Linux
    result.choose  = isTest ? linker.require(linker.findFunction("Tests.choose")) : NoValue
    result.chosen  = isTest ? linker.require(linker.findFunction("Tests.isChosen")) : NoValue
    result.begin   = isTest ? linker.require(linker.findFunction("Tests.begin")) : NoValue
    result.end     = isTest ? linker.require(linker.findFunction("Tests.end")) : NoValue
    result.finish  = isTest ? linker.require(linker.findFunction("Tests.finish")) : NoValue
    result.fault   = stopsOnFaults ? linker.require(linker.findFunction("Fault.handle")) : NoValue
    result.release = stopsOnFaults ? linker.require(linker.findFunction("Fault.release")) : NoValue
    result.watch   = linker.require(linker.findFunction(stopsOnFaults ? "Fault.prepareTests" : "Fault.watch"))
    if not isTest
    {
        // Nothing to say of tests when the program stops.
        let ending = ref runtime.module.functions[linker.findFunction("Tests.abandon")]
        let block  = restart(ending)
        ending.emit(block, IrInst{op: .Return, type: .Void, dst: NoValue, a: NoValue, b: NoValue, position: NoValue})
    }

    if system == .Linux
    {
        // The language has no address for a function of the system.
        let leaving = ref runtime.module.functions[linker.findFunction("Fault.leaving")]
        let block   = restart(leaving)
        let address = leaving.addValue(.I64)
        for ref host, i in runtime.module.hosts where host.name == "System.leave"
        {
            leaving.emit(block, IrInst{op: .HostAddress, type: .I64, dst: address, a: cast(u32, i), b: NoValue, position: NoValue})
        }

        leaving.emit(block, IrInst{op: .Return, type: .I64, dst: NoValue, a: address, b: NoValue, position: NoValue})
    }

    linker.copyFunctions()
    names.readMore(module)
    for list in names.lists
    {
        for ref it in list.names where it.op == .CallHost or it.op == .HostAddress
        {
            if it.index < hostCount and places[it.index] != NoValue
            {
                it.op      = it.op == .CallHost ? .Call : .FuncAddress
                it.index   = places[it.index]
                it.inst.op = it.op
                it.inst.a  = it.index
            }
        }
    }

    // The numbers of `write`, `exit_group`, `open`, `read`, `close`, `mmap`, `munmap`, `rt_sigaction`, `mprotect`, `sigaltstack`,
    // `rt_sigreturn`, `getpid`, `kill` and `pause`, in the order of the hosts.
    for number in [1_u32, 231, 2, 0, 3, 9, 11, 13, 10, 131, 15, 39, 62, 34] where system == .Linux
    {
        result.imports.add(NativeImport{systemCall: number})
    }

    for i in hostCount until module.hosts.count where system == .Windows
    {
        // The names of the hosts can still move, and these last as long as the program.
        const Prefix = "Kernel."
        for symbol in KernelNames where module.hosts[i].name.toString()[Prefix.count until module.hosts[i].name.length] == symbol
        {
            result.imports.add(NativeImport{symbol: symbol, library: "kernel32.dll"})
        }
    }

    Swag.assert(result.imports.count == module.hosts.count)
    result.trap = addTrapFunction(module, report, sources)
    names.readMore(module)
    return result
}

// The functions of [[Runtime.WindowsSystemText]].
private const KernelNames = ["GetStdHandle", "WriteFile", "ExitProcess", "GetCommandLineW", "VirtualAlloc", "VirtualFree", "SetThreadStackGuarantee", "SetUnhandledExceptionFilter"]

private func lowerRuntime(target: Swag.TargetOs)->LoweredProgram
{
    let isWindows = target == .Windows
    let system    = SourceFile.fromText("system", isWindows ? Runtime.WindowsSystemText : Runtime.LinuxSystemText)
    let native    = SourceFile.fromText("native", String.join(Runtime.NativeText, isWindows ? Runtime.WindowsText : Runtime.LinuxText))
    var systemSyntax, nativeSyntax: SyntaxUnit
    systemSyntax.parse(ref system)
    nativeSyntax.parse(ref native, {allowReserved: true})

    Swag.assert(not systemSyntax.diagnostics.hasErrors() and not nativeSyntax.diagnostics.hasErrors())

    // Nothing in them can stop: a check would only report a place that is not in the program.
    let options = LoweringOptions{system: target, safety: {overflow: false, bounds: false, math: false, nullness: false, asserts: false, cases: false}}
    let sources = [LoweringSource{ref system, ref systemSyntax, true}, LoweringSource{ref native, ref nativeSyntax}]
    var program = lowerSources(sources, options)
    Swag.assert(program.errorCount == 0)
    return program
}

// Removes the body of a function, and returns the block where another one starts.
private func restart(function: *IrFunction)->u32
{
    function.code.clear()
    function.blocks.clear()
    function.arguments.clear()
    let block = function.addBlock()
    function.beginBlock(block)
    return block
}

// Copies functions of one module in another.
private struct Linker
{
    module:    *IrModule
    runtime:   *const IrModule
    functions: Array!{u32}     // Place in `module` of each function of `runtime`, once it is needed
    needed:    Array!{u32}     // Functions of `runtime` to copy, in the order of their places
}

private impl Linker
{
    mtd const findFunction(name: string)->u32
    {
        for ref function, i in .runtime.functions where function.name == name
        {
            return cast(u32, i)
        }

        return NoValue
    }

    // Returns the place in the module of a function of the runtime.
    mtd require(function: u32)->u32
    {
        if .functions[function] == NoValue
        {
            .functions[function] = cast(u32, .module.functions.count + .needed.count)
            .needed.add(function)
        }

        return .functions[function]
    }

    // Copies the needed functions, the ones that they call, the host functions and the constants.
    mtd copyFunctions()
    {
        let module     = .module
        let firstHost  = cast(u32, module.hosts.count)
        let firstPlace = cast(u32, module.functions.count)
        module.hosts.add(.runtime.hosts.toSlice())
        module.data.resize((module.data.count + 15) & ~15_u64)
        let data = module.data.count
        module.data.add(.runtime.data.toSlice())
        for ref it in .runtime.variables where not module.variables.isEmpty()
        {
            module.variables.add(IrVariable{data + it.offset, it.size, it.align, it.isConstant})
        }

        for offset in .runtime.distances
        {
            module.distances.add(data + offset)
        }

        var copies: Array!{IrFunction}
        for var i = 0_u32; i < .needed.count; i += 1
        {
            var copy = .runtime.functions[.needed[i]]
            for ref inst in copy.code
            {
                // What it does has no place in the program.
                inst.position = NoValue
                switch inst.op
                {
                case .Call, .FuncAddress:     inst.a = .require(inst.a)
                case .CallHost, .HostAddress: inst.a += firstHost
                case .GlobalAddress:          inst.imm += data
                default: break
                }
            }

            copies.add(#move copy)
        }

        for ref relocation in .runtime.relocations
        {
            Swag.assert(not relocation.isFunction)
            module.relocations.add(IrRelocation{data + relocation.offset, false, data + relocation.target})
        }

        for ref copy in copies
        {
            module.functions.add(#move deref copy)
        }

        Swag.assert(module.functions.count == firstPlace + .needed.count)
    }
}

// Writes what `Stop.report` reads about the sources, and the function that calls it.
private func addTrapFunction(module: *IrModule, report: u32, sources: [..] const LoweringSource)->u32
{
    if module.sources == 0
    {
        module.data.resize((module.data.count + 15) & ~15_u64)
        module.sources = module.data.count + 1
        module.data.add(Semantic.packSources(sources).toSlice())
        if not module.variables.isEmpty()
        {
            module.variables.add(IrVariable{module.sources - 1, module.data.count - module.sources + 2, 16})
            module.data.add(0)
        }
    }

    var function: IrFunction
    function.name       = "Stop.trap"
    function.paramCount = 3
    let trap     = function.addValue(.I32)
    let position = function.addValue(.I32)
    discard function.addValue(.I32)
    let address = function.addValue(.I64)
    let block   = function.addBlock()
    function.arguments.add([address, trap, position])
    function.beginBlock(block)
    function.emit(block, IrInst{op: .GlobalAddress, type: .I64, dst: address, a: NoValue, b: NoValue, position: NoValue, imm: module.sources - 1})
    function.emit(block, IrInst{op: .Call, type: .Void, dst: NoValue, a: report, b: 0, position: NoValue, imm: 3})
    function.emit(block, IrInst{op: .Return, type: .Void, dst: NoValue, a: NoValue, b: NoValue, position: NoValue})
    module.functions.add(#move function)
    return cast(u32, module.functions.count - 1)
}
