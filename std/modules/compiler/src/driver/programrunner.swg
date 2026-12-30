#global internal
#global namespace Driver

using Core

// Receives what a program running in the driver prints.
//
// Its address is the context of the program, so it must not move while the program can run.
struct Printed
{
    text:      String                  // Not written yet
    write:     maybe Output = null     // Where the text goes, a line at a time, or null to keep it in `text`
    arguments: String                  // Those of the program, each one followed by a zero
    running:   u64                     // Address of the [[Compiler.JitProgram]] whose code runs, or zero
    memory:    Array!{#type [..] u8}         // Given to the allocator of the program
    panic:     ProgramStop             // Panic that stopped the program
    isTesting: bool                    // A test runs, which a check that does not hold leaves running
    checks:    Array!{ProgramStop}     // Those that did not hold in this test
    reporting: Swag.Mutex              // Held to change `checks`, which any thread can do
}

impl Printed
{
    mtd opDrop() { .releaseMemory() }

    // Gives back what the allocator of the program holds, which nothing can use afterwards.
    mtd releaseMemory()
    {
        for block in .memory
        {
            Memory.free(cast #unconst ([*] u8, block.buffer), block.count)
        }

        .memory.clear()
    }

    mtd append(value: string)
    {
        .text.append(value)
        if .write and Slice.contains(cast([..] const u8, value), '\n'_u8)
        {
            .flush()
        }
    }

    // Writes what is left.
    mtd flush()
    {
        if .write and not .text.isEmpty()
        {
            .write(.text)
            .text.clear()
        }
    }
}

// Tells why a function of a program did not return.
struct ProgramStop
{
    message:  String            // Nothing when it returned
    id:       DiagnosticId = .SafetyErrRuntime     // Kind of the message
    position: u32 = NoValue     // Position of the program, as in `IrInst.position`, or `NoValue`
    file:     String            // Path of the source that a panic names
    line:     u32               // Line and column in it
    column:   u32
    isLimit:  bool     // The program is right, and asks for what this engine does not have
}

// Commands run on the main thread, whose stack has 8 MB on Linux.
func engineOptions(workers: u32)->JitOptions
{
    return {stackSize: 7 * 1024 * 1024, workers: workers}
}

// Runs the functions of a program in the process of the driver.
//
// The global variables keep their values from one call to the next.
#[Swag.NoCopy]
struct ProgramRunner
{
    private
    {
        isCompiled:  bool
        interpreter: Interpreter
        compiled:    JitProgram
        libraries:   Array!{Semantic.LoadedLibrary}     // Those of the foreign functions
        printed:     maybe *Printed     // Context of the program
    }
}

impl ProgramRunner
{
    // Loads the code of a script, and returns why it cannot. It is then an engine for these functions only.
    mtd loadImage(image: *const ScriptImage, printed: *Printed)->String
        where .printed keeps printed
        where ends .libraries
    {
        .printed    = printed
        .isCompiled = true
        printed.releaseMemory()
        var addresses: Array!{maybe *const void}
        for ref item in image.hosts
        {
            var host = IrHostFunction{name: item.name, library: item.library}
            let why  = item.isFree ? String{} : .findHost(ref host)
            if why.length
            {
                return why
            }

            addresses.add(host.address)
        }

        var compiled = catch JitProgram.load(ref image.code, addresses.toSlice())
        {
            return "the system does not give the memory of the program"
        }

        .compiled = #move compiled
        return {}
    }

    // Loads the code of a module, whose host functions it chooses, and returns why it cannot.
    mtd loadCode(image: *const JitImage, module: *IrModule, printed: *Printed)->String
        where .printed keeps printed
        where ends .libraries
    {
        .printed    = printed
        .isCompiled = true
        printed.releaseMemory()
        var addresses: Array!{maybe *const void}
        let why = .findHosts(module, ref addresses)
        if why.length
        {
            return why
        }

        var compiled = catch JitProgram.load(image, addresses.toSlice())
        {
            return "the system does not give the memory of the program"
        }

        .compiled = #move compiled
        return {}
    }

    // Adds the second part of the program, which must stay alive as long as it, and returns why it cannot.
    mtd extend(image: *JitImage, module: *IrModule, changes: *const JitChanges)->String
        where .compiled keeps image
        where ends .compiled
        where ends .libraries
    {
        var addresses: Array!{maybe *const void}
        let why = .findHosts(module, ref addresses)
        if why.length
        {
            return why
        }

        catch .compiled.extend(image, addresses.toSlice(), module.data.toSlice(), changes)
        {
            return "the rest of the program is too large"
        }

        return {}
    }

    // Leaves the program as it is, without its end: nothing can use it any more, and its memory stays.
    //
    // Its threads sleep from their next instruction on, except on Windows.
    mtd abandon()
    {
        (unwrap .printed).memory = {}
        if .isCompiled
        {
            .compiled.abandon()
        }
    }

    // Returns the compiled code.
    mtd program()->*JitProgram => ref .compiled

    // Stops the program from a host function that it calls.
    mtd stop(reason: string)
    {
        let printed = unwrap .printed
        printed.panic = {message: reason}
        .compiled.stop(.Unreachable)
    }

    private mtd findHosts(module: *IrModule, addresses: *Array!{maybe *const void})->String
    {
        for ref host in module.hosts
        {
            let why = host.isIndirect or host.isWindows ? String{} : .findHost(host)
            if why.length
            {
                return why
            }

            addresses.add(host.address)
        }

        return {}
    }

    // Loads a module, whose host functions it chooses, and returns why it cannot.
    //
    // `printed` is the context of the program. It must not move, and is of no use to two programs at once.
    mtd load(module: *IrModule, engine: Engine, printed: *Printed, workers = 1_u32)->String
        where .printed keeps printed
        where module.hosts keeps printed
        where ends .libraries
    {
        .printed = printed
        printed.releaseMemory()
        for ref host in module.hosts
        {
            if host.isIndirect or host.isWindows
            {
                continue
            }

            let why = .findHost(host)
            if why.length
            {
                return why
            }
        }

        let check = verifyModule(module)
        if not check.isValid()
        {
            return Format.toString("internal compiler error: the code is not valid: %", check.message)
        }

        .isCompiled = engine == .Jit
        if .isCompiled
        {
            var compiled = catch JitProgram.compile(module, engineOptions(workers))
            {
                return "the system does not give the memory of the program"
            }

            .compiled = #move compiled
        }
        else if not .interpreter.load(module, {trustsAddresses: not .libraries.isEmpty()}).isValid()
        {
            return "internal compiler error: the interpreter refuses the code"
        }
        else
        {
            .bindInterpreter(module)
        }

        return {}
    }

    // Gives the interpreter the functions that change what it can reach, or that stop it.
    private mtd bindInterpreter(module: *const IrModule)
    {
        for ref host, i in module.hosts
        {
            let index = cast(u32, i)
            switch host.name.toString()
            {
            case "Swag.__ReserveMemory": .interpreter.bindHost(index, func(call)
            {
                call.result = reserveMemory(cast(*Printed, call.arguments[0]), call.arguments[1])
                if call.result != 0
                {
                    call.interpreter.allowMemory(cast([*] const void, call.result), call.arguments[1])
                }
            })

            case "Swag.__ReleaseMemory": .interpreter.bindHost(index, func(call)
            {
                call.interpreter.forbidMemory(cast([*] const void, call.arguments[1]))
                releaseMemory(cast(*Printed, call.arguments[0]), call.arguments[1], call.arguments[2])
            })

            case "Swag.__StopWithPanic": .interpreter.bindHost(index, func(call)
            {
                let values  = call.arguments
                let message = call.interpreter.readable(values[1], values[2]) != null
                let file    = call.interpreter.readable(values[3], values[4]) != null
                stopWithPanic(cast(*Printed, values[0]), values[1], message ? values[2] : 0, values[3], file ? values[4] : 0, cast(u32, values[5]), cast(u32, values[6]), cast(u32, values[7]))
                call.stops = true
            })

            case "Swag.__ReportCheck": .interpreter.bindHost(index, func(call)
            {
                let values  = call.arguments
                let message = call.interpreter.readable(values[1], values[2]) != null
                let file    = call.interpreter.readable(values[3], values[4]) != null
                call.result = reportCheck(cast(*Printed, values[0]), values[1], message ? values[2] : 0, values[3], file ? values[4] : 0, cast(u32, values[5]), cast(u32, values[6]))
            })

            case "Swag.__EndChecks": .interpreter.bindHost(index, func(call) { endChecks(cast(*Printed, call.arguments[0]), call.arguments[1]) })

            // What an interpreter runs has one thread, and no place in it to come back to.
            case "pthread_create", "siglongjmp" where host.library.length != 0: .interpreter.bindHost(index, func(call) { call.stops = true })
            default: break
            }
        }
    }

    // Finds the address of a function that a program needs, and returns why it cannot.
    private mtd findHost(host: *IrHostFunction)->String
    {
        if host.library.length
        {
            return .findForeign(host)
        }

        host.address = host.name == "Swag.Context" ? cast(*const void, unwrap .printed) : hostFunction(host.name)
        if host.address == null
        {
            return Format.toString("the function '%' has no body and the driver does not provide it", host.name)
        }

        return {}
    }

    // Finds a foreign function in its library, and returns why it cannot.
    private mtd findForeign(host: *IrHostFunction)->String
    {
        var place = 0_u64
        while place < .libraries.count and .libraries[place].name != host.library
        {
            place += 1
        }

        if place == .libraries.count
        {
            var handle = catch NativeLibrary.load(host.library)
            {
                return Format.toString("the library '%' of the function '%' cannot be loaded", host.library, host.name)
            }

            .libraries.add(Semantic.LoadedLibrary{host.library, #move handle})
        }

        host.address = .libraries[place].handle.symbol(host.name)
        if host.address == null
        {
            return Format.toString("the library '%' has no function '%'", host.library, host.name)
        }

        return {}
    }

    // Returns the address of a global variable of a program that the JIT compiled, from its offset in the data.
    mtd const dataAddress(offset: u64)->*const void => .compiled.dataAddress(offset)

    // Calls a test, which goes on after the checks that do not hold: [[Compiler.Printed.checks]] receives them.
    mtd callTest(function: u32)->ProgramStop
        where ends any Printed.checks
    {
        let printed = unwrap .printed
        printed.checks.clear()
        printed.isTesting = true
        defer printed.isTesting = false
        return .call(function)
    }

    // Calls a function without parameter and without result.
    mtd call(function: u32)->ProgramStop
    {
        if .isCompiled
        {
            let entry   = cast(func(), .compiled.address(function))
            let printed = unwrap .printed
            printed.running = cast(u64, ref .compiled)
            defer printed.running = 0
            entry()
            let trap = .compiled.trap()
            switch trap.reason
            {
            case .None: return {}
            case .StackOverflow: return {"the program uses too much stack"}
            case .Trap: return {Semantic.trapText(trap.code), Semantic.trapMessage(trap.code), trap.position}
            case .Host: return printed.panic
            }
        }

        let result = .interpreter.call(function, [])
        switch result.status
        {
        case .Finished:      return {}
        case .Trapped:       return {Semantic.trapText(result.trap), Semantic.trapMessage(result.trap), result.position}
        case .StackOverflow: return {"the program uses too much stack", position: result.position}
        case .BadAddress:    return {"the program uses memory that it does not own", position: result.position}
        case .HostStopped where .printed!.panic.message.length != 0: return .printed.panic
        case .HostStopped:   return {message: "an interpreter has no threads, and cannot leave several functions at once", isLimit: true}
        case .BadCall where not .libraries.isEmpty(): return {message: "an interpreter cannot give a function to the system", isLimit: true}
        case .OutOfBudget:   return {"the program does not end", position: result.position}
        default:             return {Format.toString("the interpreter stopped: %", result.status), position: result.position}
        }
    }
}

// Returns what a program says of its failure.
private func stopFor(kind: Semantic.MessageKind, text, count, file, fileCount: u64, line, column: u32)->ProgramStop
{
    var result = ProgramStop{line: line, column: column}
    let given  = count == 0 ? "" : Swag.makeString(cast([*] const u8, text), count)
    switch kind
    {
    case .Assertion:
        result.id      = .SemaErrAssertFailed
        result.message = String.join("assertion does not hold", Semantic.textAfterColon(given))

    case .Check:
        result.id      = .SemaErrCheckFailed
        result.message = String.join("check does not hold", Semantic.textAfterColon(given))

    case .Safety:
        result.id      = .SafetyErrRuntime
        result.message = String.from(given)

    default:
        result.id      = .SemaErrCompilerPanic
        result.message = String.join("panic: ", given)
    }

    if fileCount
    {
        result.file = Swag.makeString(cast([*] const u8, file), fileCount)
    }

    return result
}

// Returns the function that stands for one of [[Compiler.RuntimeCall]] in the driver.
private func hostFunction(name: string)->maybe *const void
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
    default: return null
    }
}

#[Swag.CallingConvention(.C)]
{
    private func reserveMemory(printed: *Printed, size: u64)->u64
    {
        var request: Swag.AllocatorRequest
        request.size      = size
        request.alignment = 16
        Swag.getContext().allocator!.alloc(ref request)
        let address = cast(u64, request.address)
        if address != 0
        {
            printed.memory.add(Swag.makeSlice(cast([*] u8, address), size))
        }

        return address
    }

    private func releaseMemory(printed: *Printed, address, size: u64)
    {
        for i in printed.memory.count where cast(u64, printed.memory[i].buffer) == address
        {
            printed.memory.removeAt(i)
            Memory.free(cast([*] u8, address), size)
            return
        }
    }

    private func readArguments(printed: *Printed, buffer, capacity: u64)->u64
    {
        let count = Math.min(printed.arguments.length, capacity)
        if count != 0
        {
            Memory.copy(cast([*] void, buffer), printed.arguments.storage(), count)
        }

        return printed.arguments.length
    }

    private func stopWithPanic(printed: *Printed, text, count, file, fileCount: u64, line, column, kind: u32)
    {
        printed.panic = stopFor(Semantic.messageKindOf(kind), text, count, file, fileCount, line, column)
        if printed.running != 0
        {
            cast(*JitProgram, printed.running).stop(.Unreachable)
        }
    }

    private func reportCheck(printed: *Printed, text, count, file, fileCount: u64, line, column: u32)->u64
    {
        if not printed.isTesting
        {
            return 0
        }

        printed.reporting.lock()
        printed.checks.add(stopFor(.Check, text, count, file, fileCount, line, column))
        printed.reporting.unlock()
        return 1
    }

    private func endChecks(printed: *Printed, isFailed: u64)
    {
        if isFailed == 0
        {
            // The test expected them.
            printed.checks.clear()
        }
    }

    private func printText(printed: *Printed, text: [*] const u8, count: u64, _: u8)
    {
        printed.append(Swag.makeString(text, count))
    }

    private func printSigned(printed: *Printed, value: s64) { printed.text.appendFormat("%", value) }
    private func printUnsigned(printed: *Printed, value: u64) { printed.text.appendFormat("%", value) }
    private func printBool(printed: *Printed, value: bool) { printed.text.append(value ? "true" : "false") }

    private func printFloat(printed: *Printed, value: f64) { Semantic.appendPrinted(ref printed.text, value) }
}
