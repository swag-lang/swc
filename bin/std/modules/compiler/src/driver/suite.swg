#global internal
#global namespace Driver

using Core

// Tells what became of a source compiled and run alone.
enum SuiteOutcome: u8
{
    Passed       // It did what it states: its program ended, or its expected messages came and nothing else
    Refused      // It uses a part of the language that the compiler does not support yet
    Rejected     // The compiler reports an error that the source does not expect
    Wrong        // Its program stopped, or an expected message did not come
}

private struct SuiteResult
{
    outcome: SuiteOutcome
    detail:  String     // Where and why, after the path
    cause:   String     // The reason without its place, to count the equal ones
    tests:   u32        // Number of `#test` functions that ran
}

// Compiles and runs each source alone, and writes one line for each, then the most frequent causes.
//
// It measures how much of the language the compiler covers. A source is refused at the first construct
// that is not supported, whatever its other errors.
func runSuite(options: *const Options, paths: [..] const String, writer: *RecordWriter)->s32
{
    var watch: Time.Stopwatch
    watch.start()

    var results: Array!{SuiteResult}
    results.resize(paths.count)
    var starting: Swag.Mutex
    forEachIndex(paths.count, options.workers, func|options, paths, ref results, ref starting|(index: u64)
    {
        results[index] = measureSource(options, paths[index], index, ref starting)
    })

    var counts: [4] u32
    var tests = 0_u32
    for ref result, i in results
    {
        const Names = ["passed", "refused", "rejected", "wrong"]
        let outcome = cast(u64, result.outcome)
        counts[outcome] += 1
        tests += result.tests
        var text = Format.toString("source %: ", Names[outcome])
        appendAscii(ref text, displayPath(options.directory, paths[i]))
        appendAscii(ref text, result.detail)
        text.append("\n")
        writer.write(text)
    }

    writeCauses(writer, results.toSlice())
    let failures = counts[cast(u64, SuiteOutcome.Rejected)] + counts[cast(u64, SuiteOutcome.Wrong)]
    let parts    = [
        Format.toString("% passed", counts[0]),
        Format.toString("% refused", counts[1]),
        Format.toString("% rejected", counts[2]),
        Format.toString("% wrong", counts[3]),
        countText(tests, "test")]
    writer.errorCount += failures
    writer.stage("suite", failures ? .Error : .Ok, [parts[0].toString(), parts[1].toString(), parts[2].toString(), parts[3].toString(), parts[4].toString()], watch.elapsedMicroseconds())
    return failures ? ExitCode.CompileError : ExitCode.Success
}

// Writes the causes of the sources that did not pass, the most frequent ones first.
private func writeCauses(writer: *RecordWriter, results: [..] const SuiteResult)
{
    struct Cause
    {
        text:  string
        count: u32
    }

    var causes: Array!{Cause}
    for ref result in results where result.outcome != .Passed
    {
        var isKnown: bool
        for ref cause in causes where cause.text == result.cause.toString()
        {
            cause.count += 1
            isKnown     = true
            break
        }

        if not isKnown
        {
            causes.add(Cause{result.cause, 1})
        }
    }

    if causes.isEmpty()
    {
        return
    }

    causes.sort(func(a, b) => a.count != b.count ? (a.count > b.count ? -1 : 1) : Utf8.compare(a.text, b.text))
    var text = String.from("Causes:\n")
    for cause in causes
    {
        text.append("  ")
        appendAscii(ref text, cause.text)
        text.appendFormat(": %\n", cause.count)
    }

    writer.write(text)
}

private func measureSource(options: *const Options, path: string, index: u64, starting: *Swag.Mutex)->SuiteResult
{
    var file = catch SourceFile.fromFile(path)
    {
        return {.Wrong, ": the file cannot be read", "the file cannot be read", 0}
    }

    let command = Swag.CompilerCommand.Test
    var unit:     SyntaxUnit
    var expected: ExpectationList
    parseUnit(ref unit, ref file, {command: command}, options.stage == .Lex)
    expected.read(ref file, ref unit.tokens)
    let isLowered = not unit.diagnostics.hasErrors() and options.stage >= Stage.Sema
    var printed: Printed
    var lowered: LoweredProgram
    let sources   = [LoweringSource{ref file, ref unit}]
    if isLowered
    {
        lowered = lowerSources(sources, {safety: safetyOf(options.configuration, true), context: cast(u64, ref printed)})
    }

    // What is not supported hides or causes the other errors, so it is looked for first.
    for ref item in unit.diagnostics.items where item.id == .SemaErrNotSupported
    {
        return describe(.Refused, ref file, item)
    }

    let list  = ref unit.diagnostics
    var first = 0_u64
    while first < list.items.count
    {
        let next  = nextDiagnostic(list, first)
        let isMet = expected.meet(ref file, list.items[first until next])
        if not isMet and list.items[first].severity == .Error
        {
            return describe(.Rejected, ref file, list.items[first])
        }

        first = next
    }

    // The semantic layer leaves out a source whose `#global if` needs the program to be known.
    for ref item in expected.items where not item.isMet and not unit.tokens.skipped
    {
        let cause = Format.toString("expected '%' did not come", item.text)
        if isMissingId(item.text)
        {
            return {.Refused, placed(ref file, item.start, item.length, cause), "a message that this compiler does not have", 0}
        }

        return {.Wrong, placed(ref file, item.start, item.length, cause), cause, 0}
    }

    if unit.diagnostics.hasErrors() or options.stage != .All
    {
        return {}
    }

    return runSource(options, sources, ref lowered, index, starting)
}

// Returns whether a text is written as the name of a message, and no message has it.
private func isMissingId(text: string)->bool
{
    if text.count == 0 or
       not Utf8.contains(cast([..] const u8, text), "_err_") or
       Utf8.contains(cast([..] const u8, text), " ")
    {
        return false
    }

    for ref template in DiagnosticTemplates
    {
        if Utf8.contains(cast([..] const u8, template.name), text)
        {
            return false
        }
    }

    return true
}

private func runSource(options: *const Options, sources: [..] const LoweringSource, lowered: *LoweredProgram, index: u64, starting: *Swag.Mutex)->SuiteResult
{
    var result:    SuiteResult
    var functions: Array!{u32}
    var hasMain:   bool
    for kind in [EntryKind.Run, EntryKind.Init, EntryKind.Test, EntryKind.Main, EntryKind.Drop]
    {
        for entry in lowered.entries where entry.kind == kind
        {
            functions.add(entry.function)
            result.tests += kind == .Test ? 1 : 0
            hasMain      = hasMain or kind == .Main
        }
    }

    let both:        [2] Engine = [.Interpreter, .Jit]
    let engines = options.engines.isEmpty() ? cast([..] const Engine, both) : options.engines.toSlice()
    var isOptimized: bool
    for engine in engines
    {
        if engine == .Native
        {
            let reason = runFile(options, sources, not hasMain or result.tests != 0, index, starting)
            if reason.length
            {
                return {.Wrong, Format.toString(": native: %", reason), reason, 0}
            }

            continue
        }

        if engine == .Jit and not isOptimized
        {
            optimizeModule(ref lowered.module, levelOf(options.configuration))
            isOptimized = true
        }

        let name    = engine == .Jit ? "jit" : "interpreter"
        var runner: ProgramRunner
        let refusal = runner.load(ref lowered.module, engine)
        if refusal.length
        {
            return {.Wrong, Format.toString(": %: %", name, refusal), refusal, 0}
        }

        for function in functions
        {
            let stop = runner.call(function)
            if stop.message.length
            {
                let place = placeOf(sources, stop.position)
                let cause = Format.toString("%: %", name, stop.message)
                let file  = cast #unconst (*SourceFile, sources[0].file)
                return {.Wrong, place.source ? placed(file, place.start, place.length, cause) : String.join(": ", cause), cause, 0}
            }
        }
    }

    return result
}

// Writes the program of a source, runs it as another process, and returns why it is wrong.
//
// `starting` keeps a new process from holding a file that another thread still writes, which the system
// would then refuse to start.
private func runFile(options: *const Options, sources: [..] const LoweringSource, isTest: bool, index: u64, starting: *Swag.Mutex)->String
{
    let choices = ProgramOptions{
        lowering: {safety: safetyOf(options.configuration, isTest)},
        level: levelOf(options.configuration),
        isTest: isTest,
        native: {output: .Executable}}
    let program = catch compileProgram(sources, choices)
    {
        return "the program cannot be built"
    }

    let path = Path.combine(outputDirectoryOf(options), Format.toString("suite%", index))
    starting.lock()
    let isWritten = writeProgram(path, program.bytes.toSlice(), true)
    starting.unlock()
    if not isWritten
    {
        return "the program cannot be written"
    }

    defer discard catch File.delete(path)
    let info = Env.StartInfo{fileName: path, standardOutput: .Pipe, standardError: .Pipe}
    starting.lock()
    var process = catch Env.startProcess(info)
    {
        starting.unlock()
        return "the program cannot be started"
    }

    starting.unlock()
    discard catch process.waitForExit()
    {
        return "the program cannot be watched"
    }

    return process.exitCode() ? Format.toString("the program exited with code %", process.exitCode()) : {}
}

// Makes the result of a source from the first message that decides it.
private func describe(outcome: SuiteOutcome, file: *SourceFile, item: *const Diagnostic)->SuiteResult
{
    let message = item.part(0).text
    let cause   = outcome == .Refused ? String.from(message) : Format.toString("%: %", item.id.name(), message)
    return {outcome, placed(file, item.start, item.length, cause), outcome == .Refused ? cause : String.from(item.id.name()), 0}
}

private func placed(file: *SourceFile, start, length: u32, message: string)->String
{
    var result: #returntype
    result.append(":")
    appendRange(ref result, file, start, length)
    result.append(": ")
    result.append(message)
    return result
}
