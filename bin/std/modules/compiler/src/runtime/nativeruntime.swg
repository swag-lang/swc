#global public

using Core

// Tells how [[Compiler.buildNative]] uses what [[Compiler.addNativeRuntime]] added to a module.
struct NativeRuntime
{
    public trap:    u32                     // Value of [[Compiler.NativeOptions.trap]]
    public imports: Array!{NativeImport}     // Origin of each host function, for [[Compiler.NativeOptions.imports]]
}

// Gives a lowered program native functions in place of the host functions of [[Compiler.RuntimeCall]].
//
// The printing ones write on the standard output what `Swag.print` writes. They and the rounding ones
// become functions of the module, and need no library. The other mathematical ones are imported from
// `libm.so.6`. The host functions of the caller keep an empty import, for the caller to fill.
//
// The trap function writes the place and the reason on the error output, as
// `source.swg:12:5: error: integer overflow`, then ends the process with code 102. The places come from
// `sources`, the ones given to [[Compiler.lowerSources]]; without them, only the reason is written.
//
// Call it before [[Compiler.optimizeModule]]. The functions of the module and their data keep their
// index and their place, and the new ones follow. A host that supplies its own functions sets
// [[Compiler.IrHostFunction.address]] instead, or gives its own imports, and does not call it.
func addNativeRuntime(module: *IrModule, sources: [..] const LoweringSource = [])->NativeRuntime
{
    let runtime = lowerRuntime()
    var result: #returntype
    var linker = Linker{module: module, runtime: ref runtime.module}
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
        else
        {
            result.imports[i] = NativeImport{mathSymbol(call), "libm.so.6"}
        }
    }

    let report = linker.require(linker.findFunction("Stop.report"))
    linker.copyFunctions()
    for ref function in module.functions
    {
        for ref inst in function.code where inst.op == .CallHost or inst.op == .HostAddress
        {
            if inst.a < hostCount and places[inst.a] != NoValue
            {
                inst.op = inst.op == .CallHost ? .Call : .FuncAddress
                inst.a  = places[inst.a]
            }
        }
    }

    // The numbers of `write` and `exit_group`.
    result.imports.add(NativeImport{systemCall: 1})
    result.imports.add(NativeImport{systemCall: 231})
    Swag.assert(result.imports.count == module.hosts.count)
    result.trap = addTrapFunction(module, report, sources)
    return result
}

private func lowerRuntime()->LoweredProgram
{
    let system = SourceFile.fromText("system", Runtime.SystemText)
    let native = SourceFile.fromText("native", Runtime.NativeText)
    var systemSyntax, nativeSyntax: SyntaxUnit
    systemSyntax.parse(ref system)
    nativeSyntax.parse(ref native)

    Swag.assert(not systemSyntax.diagnostics.hasErrors() and not nativeSyntax.diagnostics.hasErrors())
    // Nothing in them can stop: a check would only report a place that is not in the program.
    let options = LoweringOptions{safety: {overflow: false, bounds: false, math: false, nullness: false, asserts: false}}
    let sources = [LoweringSource{ref system, ref systemSyntax, true}, LoweringSource{ref native, ref nativeSyntax}]
    var program = lowerSources(sources, options)
    Swag.assert(program.errorCount == 0)
    return program
}

// Returns the name of a function of the C library.
private func mathSymbol(call: string)->maybe string
{
    switch call
    {
    case "Pow":   return "pow"
    case "Sin":   return "sin"
    case "Cos":   return "cos"
    case "Tan":   return "tan"
    case "ASin":  return "asin"
    case "ACos":  return "acos"
    case "ATan":  return "atan"
    case "ATan2": return "atan2"
    case "Sinh":  return "sinh"
    case "Cosh":  return "cosh"
    case "Tanh":  return "tanh"
    case "Exp":   return "exp"
    case "Exp2":  return "exp2"
    case "Log":   return "log"
    case "Log2":  return "log2"
    case "Log10": return "log10"
    default:      return null
    }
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
                default:                      break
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
    const RecordSize = 20_u32

    module.data.resize((module.data.count + 15) & ~15_u64)
    let table = module.data.count
    var records, rest: Array!{u8}
    var first = 0_u32
    for ref source in sources
    {
        let lines = indexLines(source.file)
        let base  = cast(u32, sources.count) * RecordSize
        records.addLittleEndian(first)
        records.addLittleEndian(cast(u32, base + rest.count + lines.count * 4))
        records.addLittleEndian(cast(u32, source.file.path.count))
        records.addLittleEndian(cast(u32, base + rest.count))
        records.addLittleEndian(cast(u32, lines.count))
        for line in lines
        {
            rest.addLittleEndian(line)
        }

        rest.add(cast([..] const u8, source.file.path.toString()))
        rest.resize((rest.count + 3) & ~3_u64)
        first += cast(u32, source.file.count()) + 1
    }

    module.data.add(records.toSlice())
    module.data.add(rest.toSlice())

    var function: IrFunction
    function.name       = "Stop.trap"
    function.paramCount = 3
    let trap     = function.addValue(.I32)
    let position = function.addValue(.I32)
    discard function.addValue(.I32)
    let address = function.addValue(.I64)
    let count   = function.addValue(.I32)
    let block   = function.addBlock()
    function.arguments.add([address, count, trap, position])
    function.beginBlock(block)
    function.emit(block, IrInst{op: .GlobalAddress, type: .I64, dst: address, a: NoValue, b: NoValue, position: NoValue, imm: table})
    function.emit(block, IrInst{op: .Const, type: .I32, dst: count, a: NoValue, b: NoValue, position: NoValue, imm: sources.count})
    function.emit(block, IrInst{op: .Call, type: .Void, dst: NoValue, a: report, b: 0, position: NoValue, imm: 4})
    function.emit(block, IrInst{op: .Return, type: .Void, dst: NoValue, a: NoValue, b: NoValue, position: NoValue})
    module.functions.add(#move function)
    return cast(u32, module.functions.count - 1)
}
