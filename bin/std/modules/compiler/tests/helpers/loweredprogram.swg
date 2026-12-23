#global internal

using Core

// Names the ways a lowered program runs in the tests, which must all agree.
enum RunMode: u8
{
    Interpreted              // As it was lowered, by the interpreter
    InterpretedOptimized     // Optimized, by the interpreter
    Compiled                 // As it was lowered, as machine code
    CompiledOptimized        // Optimized, as machine code
}

// Holds what a program did.
struct RunReport
{
    output:   String             // What it printed
    isEnded:  bool               // It finished
    trap:     IrTrap             // Why it stopped otherwise
    location: SourceLocation     // Where it stopped
}

// Checks that the `#main` of a program prints `expected` and finishes, in every mode.
func expectOutput(source, expected: string, options: LoweringOptions = {}, caller = #callerlocation)
{
    for mode in RunMode
    {
        let report = runProgram(source, mode, options, caller)
        if report.output != expected or not report.isEnded
        {
            let place = report.location
            Swag.panic(Format.toString("%: printed `%` instead of `%`, last trap % at %:%", mode, report.output, expected, report.trap, place.line, place.column), caller)
        }
    }
}

// Checks that the `#main` of a program stops at a position for a reason, in every mode.
//
// The optimizer moves what it inlines to the position of the call, so its position is not checked.
func expectTrap(source: string, trap: IrTrap, line, column: u32, options: LoweringOptions = {}, caller = #callerlocation)
{
    for mode in RunMode
    {
        let report  = runProgram(source, mode, options, caller)
        let isMoved = mode == .InterpretedOptimized or mode == .CompiledOptimized
        let isThere = report.location.line == line and report.location.column == column
        if report.isEnded or report.trap != trap or not isMoved and not isThere
        {
            Swag.panic(Format.toString("%: trap % at %:%, printed `%`", mode, report.trap, report.location.line, report.location.column, report.output), caller)
        }
    }
}

// Checks the messages of a program with errors, one `line:column id: text` per line.
func expectMessages(source, expected: string, caller = #callerlocation)
{
    let file = SourceFile.fromText("test.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    Swag.require(not unit.diagnostics.hasErrors(), "the syntax is wrong", caller)
    let sources = [LoweringSource{ref file, ref unit}]
    let program = lowerSources(sources)
    var found: String
    var errors  = 0_u32
    for ref item in unit.diagnostics.items
    {
        errors += item.severity == .Error ? 1 : 0
        let location = file.locationOf(item.start)
        found.appendFormat("%:% %: %\n", location.line, location.column, item.id.name(), item.message)
    }

    var wanted = String.from(expected)
    wanted.trim()
    found.trim()
    if found != wanted or errors == 0 or program.errorCount != errors
    {
        Swag.panic(Format.toString("reported\n%\ninstead of\n%", found, expected), caller)
    }
}

private func runProgram(source: string, mode: RunMode, options: LoweringOptions, caller: Swag.SourceCodeLocation)->RunReport
{
    var file   = SourceFile.fromText("test.swg", source)
    var unit:   SyntaxUnit
    var output: StrConv.StringBuilder
    var chosen = options
    chosen.context = cast(u64, ref output)
    unit.parse(ref file)
    Swag.require(not unit.diagnostics.hasErrors(), "the syntax is wrong", caller)
    let sources = [LoweringSource{ref file, ref unit}]
    var program = lowerSources(sources, chosen)
    if program.errorCount != 0 or unit.diagnostics.items.count != 0
    {
        Swag.panic(unit.diagnostics.items[0].message.toString(), caller)
    }

    for ref host in program.module.hosts where not host.isIndirect
    {
        host.address = host.library.isEmpty()
                       ? hostFunction(host.name.toString())
                       : foreignFunction(host.library.toString(), host.name.toString())
    }

    requireValid(ref program.module, caller)
    if mode == .InterpretedOptimized or mode == .CompiledOptimized
    {
        optimizeModule(ref program.module, .Full)
        requireValid(ref program.module, caller)
    }

    var report = RunReport{isEnded: true}
    for entry in program.entries where entry.kind == .Main
    {
        runFunction(ref program.module, entry.function, mode, ref report, ref file, caller)
    }

    report.output = output.toString()
    return report
}

private func requireValid(module: *const IrModule, caller: Swag.SourceCodeLocation)
{
    let check = verifyModule(module)
    if not check.isValid()
    {
        Swag.panic(Format.toString("%\n%", check.message, printModule(module)), caller)
    }
}

private func runFunction(module: *const IrModule, function: u32, mode: RunMode, report: *RunReport, file: *SourceFile, caller: Swag.SourceCodeLocation)
{
    if mode == .Interpreted or mode == .InterpretedOptimized
    {
        var interpreter: Interpreter
        var isForeign:   bool
        for ref host in module.hosts
        {
            isForeign = isForeign or not host.library.isEmpty()
        }

        Swag.require(interpreter.load(module, {trustsAddresses: isForeign}).isValid(), "the interpreter refuses the module", caller)
        interpreter.budget = 50_000_000
        let result = interpreter.call(function, [])
        if result.status != .Finished
        {
            Swag.require(result.status == .Trapped, "the interpreter stopped the program", caller)
            report.isEnded  = false
            report.trap     = result.trap
            report.location = file.locationOf(result.position)
        }

        return
    }

    let program = expect JitProgram.compile(module)
    let run     = cast(func(), program.address(function))
    run()
    let trap = program.trap()
    if trap.reason != .None
    {
        Swag.require(trap.reason == .Trap, "the machine code stopped", caller)
        report.isEnded  = false
        report.trap     = trap.code
        report.location = file.locationOf(trap.position)
    }
}

// Finds a function of a shared library, or of `CFunctions` when it is named `test`.
private func foreignFunction(library, name: string)->*const void
{
    #static if #os == Swag.TargetOs.Linux
    {
        if library == "test"
        {
            return unwrap CFunctions.find(name)
        }
    }

    // The process holds the library for as long as it runs.
    let loaded = expect NativeLibrary.load(library)
    return unwrap loaded.symbol(name)
}

private func hostFunction(name: string)->*const void
{
    switch name
    {
    case "Swag.PrintText":   return cast(*const void, ref printText)
    case "Swag.PrintSigned": return cast(*const void, ref printSigned)
    case "Swag.PrintUnsigned", "Swag.PrintAddress": return cast(*const void, ref printUnsigned)
    case "Swag.PrintFloat":  return cast(*const void, ref printFloat)
    case "Swag.PrintBool":   return cast(*const void, ref printBool)
    case "Swag.Floor":       return cast(*const void, ref floor)
    case "Swag.Ceil":        return cast(*const void, ref ceil)
    case "Swag.Round":       return cast(*const void, ref round)
    case "Swag.Trunc":       return cast(*const void, ref trunc)
    default: Swag.panic("no host function has this name", #curlocation)
    }
}

#[Swag.CallingConvention(.C)]
{
    private func printText(output: *StrConv.StringBuilder, text: [*] const u8, count: u64, _: u8)
    {
        output.appendString(Swag.makeString(text, count))
    }

    private func printSigned(output: *StrConv.StringBuilder, value: s64)
    {
        output.appendFormat("%", value)
    }

    private func printUnsigned(output: *StrConv.StringBuilder, value: u64)
    {
        output.appendFormat("%", value)
    }

    private func printBool(output: *StrConv.StringBuilder, value: bool)
    {
        output.appendString(value ? "true" : "false")
    }

    // Writes a float as `Swag.print` does: a single zero after a whole number, or eight decimals.
    private func printFloat(output: *StrConv.StringBuilder, value: f64)
    {
        let size    = Math.abs(value)
        var integer = cast(u64, size)
        var decimal = cast(u64, (size - cast(f64, integer)) * 1e8 + 0.5)
        if decimal >= 100_000_000
        {
            integer += 1
            decimal = 0
        }

        output.appendString(value < 0 ? "-" : "")
        output.appendFormat("%.", integer)
        var place = 10_000_000_u64
        while decimal != 0 and decimal < place
        {
            output.appendString("0")
            place /= 10
        }

        output.appendFormat("%", decimal)
    }

    private func floor(x: f64)->f64 => Swag.floor(x)
    private func ceil(x: f64)->f64  => Swag.ceil(x)
    private func round(x: f64)->f64 => Swag.round(x)
    private func trunc(x: f64)->f64 => Swag.trunc(x)
}
