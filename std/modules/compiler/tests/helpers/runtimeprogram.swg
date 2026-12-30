#global internal

using Core

// Holds what a program did with the native runtime.
struct RuntimeReport
{
    output:     String     // What it printed
    error:      String     // What it wrote on the error output
    exitCode:   s32
    writeCount: u32     // Number of writes that the interpreter received
    readCount:  u32     // Number of reads of its arguments
    memory:     Array!{#type [..] u8}     // What it asked the system for
}

// Parses sources and keeps them as long as a program needs them.
struct ParsedSources
{
    files:   Array!{SourceFile}
    units:   Array!{SyntaxUnit}
    sources: Array!{LoweringSource}
}

impl ParsedSources
{
    // Reads sources named `a.swg`, `b.swg` and so on. The first `hostCount` declare host functions.
    func from(texts: [..] const string, hostCount = 0_u64)->ParsedSources
    {
        const Names: [4] string = ["a.swg", "b.swg", "c.swg", "d.swg"]

        var it: ParsedSources
        it.units.resize(texts.count)
        for text, i in texts
        {
            it.files.add(SourceFile.fromText(Names[i], text))
        }

        for i in texts.count
        {
            it.units[i].parse(ref it.files[i])
            Swag.require(not it.units[i].diagnostics.hasErrors())
            it.sources.add(LoweringSource{ref it.files[i], ref it.units[i], i < hostCount})
        }

        return it
    }
}

// Makes the interpreter write in `report` what the native runtime writes.
private func bindSystem(interpreter: *Interpreter, module: *const IrModule, report: *RuntimeReport)
{
    for ref host, i in module.hosts
    {
        switch host.name.toString()
        {
        case "System.write":
            interpreter.bindHost(cast(u32, i), func|report|(call)
            {
                let text   = Swag.makeString(cast([*] const u8, call.arguments[1]), call.arguments[2])
                let output = call.arguments[0] == 1 ? ref report.output : ref report.error

                // A signal can stop a write before its first byte or after a part of the text.
                report.writeCount += 1
                if report.writeCount % 3 == 0
                {
                    call.result = cast #bit (u64, -4_s64)
                    return
                }

                let count = Math.min(text.count, 5_u64)
                output.append(text[0 until count])
                call.result = count
            })

        case "System.map":
            interpreter.bindHost(cast(u32, i), func|report|(call)
            {
                let size  = call.arguments[1]
                let block = cast([*] u8, Memory.alloc(size, alignment: 16))
                report.memory.add(Swag.makeSlice(block, size))
                call.interpreter.allowMemory(block, size)
                call.result = cast(u64, block)
            })

        case "System.unmap":
            interpreter.bindHost(cast(u32, i), func|report|(call)
            {
                for i in report.memory.count where cast(u64, report.memory[i].buffer) == call.arguments[0]
                {
                    let block = cast([*] u8, call.arguments[0])
                    report.memory.removeAt(i)
                    call.interpreter.forbidMemory(block)
                    Memory.free(block, call.arguments[1])
                    return
                }

                Swag.require(false, "the program releases a memory that it does not own")
            })

        // The file of the arguments is read one byte at a time, then a signal stops a read.
        case "System.open":
            interpreter.bindHost(cast(u32, i), func|report|(call) { report.readCount = 0
                call.result = 7 })

        case "System.close":
            interpreter.bindHost(cast(u32, i), func(call) { Swag.require(call.arguments[0] == 7) })

        case "System.read":
            interpreter.bindHost(cast(u32, i), func|report|(call)
            {
                const Arguments: [7] u8 = ['t', 'o', 'o', 'l', 0, 'x', 0]
                report.readCount += 1
                if report.readCount == 3
                {
                    call.result = cast #bit (u64, -4_s64)
                    return
                }

                let at = report.readCount - (report.readCount > 3 ? 2 : 1)
                if at < Arguments.count and call.arguments[2] != 0
                {
                    deref cast(*u8, call.arguments[1]) = Arguments[at]
                    call.result = 1
                }
            })

        case "System.exit":
            interpreter.bindHost(cast(u32, i), func|report|(call)
            {
                report.exitCode = cast(s32, call.arguments[0])
                call.stops      = true
            })

        default:
            break
        }
    }
}

// Runs a function in the interpreter, then the trap function when it stops as native code does.
func runModule(module: *const IrModule, trap, function: u32, arguments: [..] const u64 = [])->RuntimeReport
{
    let check = verifyModule(module)
    Swag.require(check.isValid(), check.message.toString())
    var report:      RuntimeReport
    var interpreter: Interpreter
    Swag.require(interpreter.load(module).isValid())
    bindSystem(ref interpreter, module, ref report)
    let result = interpreter.call(function, arguments)
    if result.status == .Trapped
    {
        let values = [cast(u64, cast(u8, result.trap)), result.position, result.function]
        discard interpreter.call(trap, values)
    }
    else
    {
        Swag.require(result.status == .Finished or result.status == .HostStopped, Format.toString("the interpreter stopped: % in %", result.status, module.functions[result.function].name).toString())
    }

    for block in report.memory
    {
        Memory.free(cast #unconst ([*] u8, block.buffer), block.count)
    }

    report.memory.clear()
    return report
}

// Runs the `#main` of a program in the interpreter, over the functions of the native runtime.
func interpretProgram(source: string, level: OptimizationLevel)->RuntimeReport
{
    let parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0)
    let runtime = addNativeRuntime(ref program.module, parsed.sources.toSlice())
    Swag.require(runtime.imports.count == program.module.hosts.count)
    optimizeModule(ref program.module, level)
    for entry in program.entries where entry.kind == .Main
    {
        return runModule(ref program.module, runtime.trap, entry.function)
    }

    Swag.require(false, "no `#main`")
    return {}
}
