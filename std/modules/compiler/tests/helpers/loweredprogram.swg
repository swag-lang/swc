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
//
// `callsAddresses` lets the program call a function of the test by its address.
func expectOutput(source, expected: string, options: LoweringOptions = {}, callsAddresses = false, caller = #callerlocation)
{
    for mode in RunMode
    {
        let report = runProgram(source, mode, options, caller, callsAddresses)
        if report.output != expected or not report.isEnded
        {
            let place = report.location
            Swag.panic(Format.toString("%: printed `%` instead of `%`, last trap % at %:%", mode, report.output, expected, report.trap, place.line, place.column), caller)
        }
    }
}

// Checks what a program prints as machine code, when it does what the interpreter refuses, such as to give
// the address of a function to the system.
func expectCompiledOutput(source, expected: string, caller = #callerlocation)
{
    for mode in [RunMode.Compiled, .CompiledOptimized]
    {
        let report = runProgram(source, mode, {}, caller)
        if report.output != expected or not report.isEnded
        {
            Swag.panic(Format.toString("%: printed `%` instead of `%`, last trap %", mode, report.output, expected, report.trap), caller)
        }
    }
}

// Checks that the `#main` of a program stops at a position for a reason, in every mode.
//
// The analysis of the values is left out: it refuses most of these programs before they can stop.
func expectTrap(source: string, trap: IrTrap, line, column: u32, options: LoweringOptions = {}, caller = #callerlocation)
{
    var choices = options
    choices.skipsValues = true
    for mode in RunMode
    {
        let report  = runProgram(source, mode, choices, caller)
        let isThere = report.location.line == line and report.location.column == column
        if report.isEnded or report.trap != trap or not isThere
        {
            Swag.panic(Format.toString("%: trap % at %:%, printed `%`", mode, report.trap, report.location.line, report.location.column, report.output), caller)
        }
    }
}

// Checks that a program stops at an `expect` for an error, with what the runtime says of it.
func expectUncaught(source, error: string, line, column: u32, caller = #callerlocation)
{
    let expected = Format.toString("[panic at %:%: uncaught runtime error %]", line, column, error)
    for mode in RunMode
    {
        let report = runProgram(source, mode, {skipsValues: true}, caller)
        if not Utf8.endsWith(report.output.toString(), expected)
        {
            Swag.panic(Format.toString("%: printed `%` instead of `%`", mode, report.output, expected), caller)
        }
    }
}

// Checks that a program reads or writes at null at a position. Machine code does not test the addresses that it uses.
func expectNullAccess(source: string, line, column: u32, caller = #callerlocation)
{
    for mode in [RunMode.Interpreted, .InterpretedOptimized]
    {
        let report  = runProgram(source, mode, {skipsValues: true}, caller)
        let isThere = report.location.line == line and report.location.column == column
        if report.isEnded or report.trap != .NullAddress or not isThere
        {
            Swag.panic(Format.toString("%: trap % at %:%, printed `%`", mode, report.trap, report.location.line, report.location.column, report.output), caller)
        }
    }
}

// Checks that a program stops for a reason as machine code.
func expectCompiledTrap(source: string, trap: IrTrap, caller = #callerlocation)
{
    for mode in [RunMode.Compiled, .CompiledOptimized]
    {
        let report = runProgram(source, mode, {skipsValues: true}, caller)
        Swag.require(not report.isEnded and report.trap == trap, "the machine code did not stop as expected", caller)
    }
}

// Checks the messages of a program with errors, one `line:column id: text` per line. A note in a source of the runtime has
// the name of the source instead of the place.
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
        Swag.require(openPlaceholder(item.message) == "", item.message, caller)
        if item.origin.path.count != 0
        {
            // The place of a note about the runtime changes with its sources.
            found.appendFormat("% %: %\n", item.origin.path, item.id.name(), item.message)
            continue
        }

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

private func runProgram(source: string, mode: RunMode, options: LoweringOptions, caller: Swag.SourceCodeLocation, callsAddresses = false)->RunReport
{
    var file   = SourceFile.fromText("test.swg", source)
    var unit:   SyntaxUnit
    var output: RunOutput
    var chosen = options
    defer output.release()
    chosen.context = cast(u64, ref output)
    unit.parse(ref file)
    Swag.require(not unit.diagnostics.hasErrors(), "the syntax is wrong", caller)
    let sources = [LoweringSource{ref file, ref unit}]
    var program = lowerSources(sources, chosen)
    if program.errorCount != 0 or unit.diagnostics.items.count != 0
    {
        Swag.panic(unit.diagnostics.items[0].message.toString(), caller)
    }

    for ref host in program.module.hosts where host.name != "Swag.Context" and not (host.isIndirect or host.isWindows)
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
    var functions: Array!{u32}
    for kind in [EntryKind.Need, EntryKind.Main, EntryKind.Stop]
    {
        for entry in program.entries where entry.kind == kind
        {
            functions.add(entry.function)
        }
    }

    runFunctions(ref program.module, functions.toSlice(), mode, ref report, ref output, ref file, caller, callsAddresses)

    report.output = output.text.toString()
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

// Runs functions in order, until one of them does not return.
private func runFunctions(module: *const IrModule, functions: [..] const u32, mode: RunMode, report: *RunReport, output: *RunOutput, file: *SourceFile, caller: Swag.SourceCodeLocation, callsAddresses: bool)
{
    if mode == .Interpreted or mode == .InterpretedOptimized
    {
        var interpreter: Interpreter
        var isForeign = callsAddresses
        for ref host in module.hosts
        {
            // The memory that the host gives is not known to the interpreter.
            isForeign = isForeign or not host.library.isEmpty() or host.name == "Swag.__ReserveMemory"
        }

        Swag.require(interpreter.load(module, {trustsAddresses: isForeign}).isValid(), "the interpreter refuses the module", caller)
        interpreter.budget = 50_000_000
        for ref host, i in module.hosts where host.name == "Swag.__StopWithPanic"
        {
            interpreter.bindHost(cast(u32, i), func(call)
            {
                let values = call.arguments
                stopWithPanic(cast(*RunOutput, values[0]), values[1], values[2], values[3], values[4], cast(u32, values[5]), cast(u32, values[6]), cast(u32, values[7]))
                call.stops = true
            })
        }

        for function in functions
        {
            let result = interpreter.call(function, [])
            if result.status == .Finished
            {
                continue
            }

            if result.status != .HostStopped
            {
                Swag.require(result.status == .Trapped, Format.toString("the interpreter stopped the program: %", result.status), caller)
                report.isEnded  = false
                report.trap     = result.trap
                report.location = file.locationOf(result.position)
            }

            return
        }

        return
    }

    let program = expect JitProgram.compile(module)
    output.running = cast(u64, ref program)
    for function in functions
    {
        let run = cast(func(), program.address(function))
        run()
        let trap = program.trap()
        if trap.reason == .None
        {
            continue
        }

        if trap.reason != .Host
        {
            Swag.require(trap.reason == .Trap, "the machine code stopped", caller)
            report.isEnded  = false
            report.trap     = trap.code
            report.location = file.locationOf(trap.position)
        }

        return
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

// Holds what a program printed, which is its context, and the memory of its allocator.
struct RunOutput
{
    text:    StrConv.StringBuilder     // Stays first: the printing functions receive its address
    memory:  Array!{#type [..] u8}
    running: u64     // Address of the machine code that runs, or zero
}

impl RunOutput
{
    mtd release()
    {
        for block in .memory
        {
            Memory.free(cast #unconst ([*] u8, block.buffer), block.count)
        }

        .memory.clear()
    }
}

private func hostFunction(name: string)->*const void
{
    switch name
    {
    case "Swag.PrintText":       return cast(*const void, ref printText)
    case "Swag.PrintSigned":     return cast(*const void, ref printSigned)
    case "Swag.PrintUnsigned", "Swag.PrintAddress": return cast(*const void, ref printUnsigned)
    case "Swag.PrintFloat":      return cast(*const void, ref printFloat)
    case "Swag.PrintBool":       return cast(*const void, ref printBool)
    case "Swag.__ReserveMemory": return cast(*const void, ref reserveMemory)
    case "Swag.__ReleaseMemory": return cast(*const void, ref releaseMemory)
    case "Swag.__ReadArguments": return cast(*const void, ref readArguments)
    case "Swag.__StopWithPanic": return cast(*const void, ref stopWithPanic)
    case "Swag.__ReportCheck":   return cast(*const void, ref reportCheck)
    case "Swag.__EndChecks":     return cast(*const void, ref endChecks)
    default: Swag.panic("no host function has this name", #curlocation)
    }
}

#[Swag.CallingConvention(.C)]
{
    private func reserveMemory(output: *RunOutput, size: u64)->u64
    {
        let block = cast([*] u8, Memory.alloc(size, alignment: 16))
        output.memory.add(Swag.makeSlice(block, size))
        return cast(u64, block)
    }

    private func releaseMemory(output: *RunOutput, address, size: u64)
    {
        for i in output.memory.count where cast(u64, output.memory[i].buffer) == address
        {
            Swag.require(output.memory[i].count == size)
            output.memory.removeAt(i)
            Memory.free(cast([*] u8, address), size)
            return
        }

        Swag.require(false, "the program releases a memory that it does not own")
    }

    // The program is named `tool`, and has an empty argument.
    private func readArguments(_: *RunOutput, buffer, capacity: u64)->u64
    {
        const Arguments: [9] u8 = ['t', 'o', 'o', 'l', 0, 0, 'x', 'y', 0]
        Memory.copy(cast([*] void, buffer), ref Arguments[0], Math.min(capacity, Arguments.count))
        return Arguments.count
    }

    private func stopWithPanic(output: *RunOutput, text, count, _, fileCount: u64, line, column, kind: u32)
    {
        let message = count == 0 ? "" : Swag.makeString(cast([*] const u8, text), count)
        output.text.appendFormat("[% at %:%: %]", kind == 3 ? "assertion" : kind == 4 ? "check" : "panic", line, column, message)
        Swag.require(fileCount != 0)
        if output.running != 0
        {
            cast(*JitProgram, output.running).stop(.Unreachable)
        }
    }

    // No test runs in these programs.
    private func reportCheck(_: *RunOutput, _, _, _, _: u64, _, _: u32)->u64 => 0
    private func endChecks(_: *RunOutput, _: u64) {}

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
}

// Expects each error of `source` to be `ids`, in the order of the source, on a line that ends with `//!`.
func expectMarkedErrors(source: string, ids: [..] const DiagnosticId, options: LoweringOptions = {}, caller = #callerlocation)
{
    var file = SourceFile.fromText("t.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    let program = lowerSources([LoweringSource{ref file, ref unit}], options)
    let text    = file.text()
    var count: u64
    for ref item in unit.diagnostics.items where item.severity == .Error
    {
        var end = cast(u64, item.start)
        while end < text.count and text[end] != '\n'
        {
            end += 1
        }

        Swag.require(count < ids.count and item.id == ids[count] and text[end - 3 until end] == "//!", item.message.toString(), caller)
        count += 1
    }

    Swag.require(count == ids.count and program.errorCount == ids.count, "a message is missing", caller)
}
