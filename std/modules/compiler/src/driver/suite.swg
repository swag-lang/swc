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
    missing: String     // The unknown name that rejected it
}

// Compiles and runs each source, and writes one line for each, then the most frequent causes.
//
// It measures how much of the language the compiler covers. A source is refused at the first construct
// that is not supported, whatever its other errors.
//
// A source is alone in its program, with two exceptions. When it starts with `#global namespace`, the
// sources of its directory that name the same namespace are compiled with it. When it uses a name that it
// does not know and that another source declares, that source is added too.
func runSuite(options: *const Options, paths: [..] const String, writer: *RecordWriter)->s32
{
    var watch: Time.Stopwatch
    watch.start()

    var results: Array!{SuiteResult}
    results.resize(paths.count)
    var starting: Swag.Mutex
    forEachIndex(paths.count, options.workers, func|options, paths, ref results, ref starting|(index: u64)
    {
        results[index] = measureSource(options, paths, index, ref starting)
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

// Returns the first line of a source when it names the namespace of the whole source.
private func namespaceLine(file: *SourceFile)->string
{
    const Start = "#global namespace "
    let text  = file.text()
    let count = Math.min(Utf8.indexOf(cast([..] const u8, text), '\n'), text.count)
    let line  = text[0 until count]
    return line.count > Start.count and line[0 until Start.count] == Start ? line : ""
}

// Adds the paths of the other sources that share the namespace of `file`.
private func findCompanions(paths: [..] const String, index: u64, file: *SourceFile, result: *Array!{u64})
{
    let line = namespaceLine(file)
    if line.count == 0
    {
        return
    }

    let directory = Path.directoryName(paths[index].toString())
    for ref path, i in paths where i != index and Path.directoryName(path.toString()) == directory
    {
        var other = catch SourceFile.fromFile(path.toString())
        {
            continue
        }

        if namespaceLine(ref other) == line and not result.contains(i)
        {
            result.add(i)
        }
    }
}

// Returns whether a line starts the declaration of `name` outside of any other one.
private func declares(text: [..] const u8, name: string)->bool
{
    if not Utf8.contains(text, name)
    {
        return false
    }

    var start = 0_u64
    while start < text.count
    {
        let end  = start + Math.min(Utf8.indexOf(text[start until text.count], '\n'), text.count - start)
        let line = cast(string, text[start until end])
        for word in ["namespace ", "struct ", "enum ", "func ", "const ", "alias ", "interface ", "attr ", "union ", "var "]
        {
            let at = Utf8.indexOf(cast([..] const u8, line), word)
            if at >= line.count
            {
                continue
            }

            let from   = at + word.count
            let before = line[0 until at]
            let isTop  = before == "" or before == "public " or before == "internal " or before == "#global "
            if isTop and line.count >= from + name.count and line[from until from + name.count] == name
            {
                let last = from + name.count
                return last == line.count or not Latin1.isWord(line[last])
            }
        }

        start = end + 1
    }

    return false
}

// Finds the source of the same directory that lends to the whole module the namespace in which one of `known` declares
// a name.
private func findLending(paths: [..] const String, index: u64, name: string, known: [..] const u64)->u64
{
    let directory = Path.directoryName(paths[index].toString())
    var wanted: String
    for item in known
    {
        var file = catch SourceFile.fromFile(paths[item])
        {
            continue
        }

        let line = namespaceLine(ref file)
        if line.count != 0 and declares(cast([..] const u8, file.text()), name)
        {
            wanted = Format.toString("\nusing %", Latin1.trim(line["#global namespace ".count to]))
        }
    }

    for ref path, i in paths where wanted.length != 0 and
                                   i != index and
                                   not Slice.contains(known, i) and
                                   Path.directoryName(path.toString()) == directory
    {
        var file = catch SourceFile.fromFile(path.toString())
        {
            continue
        }

        if Utf8.contains(cast([..] const u8, file.text()), wanted.toString())
        {
            return i
        }
    }

    return paths.count
}

// Finds the source that declares a name, in the directory of the one that uses it if possible.
private func findDeclaring(paths: [..] const String, index: u64, name: string, known: [..] const u64)->u64
{
    let directory = Path.directoryName(paths[index].toString())
    var result    = paths.count
    for ref path, i in paths
    {
        let isNear = Path.directoryName(path.toString()) == directory
        if i == index or Slice.contains(known, i) or (result != paths.count and not isNear)
        {
            continue
        }

        var other = catch SourceFile.fromFile(path.toString())
        {
            continue
        }

        if declares(cast([..] const u8, other.text()), name)
        {
            result = i
            if isNear
            {
                break
            }
        }
    }

    return result
}

private func readFile(path: String, file: *SourceFile)->bool
{
    deref file = catch SourceFile.fromFile(path.toString())
    {
        return false
    }

    return true
}

private func measureSource(options: *const Options, paths: [..] const String, index: u64, starting: *Swag.Mutex)->SuiteResult
{
    const MaxCompanions = 8
    var others: Array!{u64}
    var result = measureWith(options, paths, index, others.toSlice(), starting)
    while result.outcome == .Rejected and not result.missing.isEmpty() and others.count < MaxCompanions
    {
        var other = findDeclaring(paths, index, result.missing.toString(), others.toSlice())
        other = other == paths.count ? findLending(paths, index, result.missing.toString(), others.toSlice()) : other
        if other == paths.count
        {
            break
        }

        others.add(other)
        result = measureWith(options, paths, index, others.toSlice(), starting)
    }

    return result
}

private func measureWith(options: *const Options, paths: [..] const String, index: u64, known: [..] const u64, starting: *Swag.Mutex)->SuiteResult
{
    var file = catch SourceFile.fromFile(paths[index])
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
    var others:  Array!{u64}
    var files:   Array!{SourceFile}
    var units:   Array!{SyntaxUnit}
    var sources: Array!{LoweringSource}
    sources.add(LoweringSource{ref file, ref unit})
    let space   = spaceOf(options, paths[index].toString())
    let single  = [LoweringModule{space: space.toString()}]
    let modules = space.length ? cast([..] const LoweringModule, single) : []
    if isLowered
    {
        others.add(known)
        findCompanions(paths, index, ref file, ref others)
        files.resize(others.count)
        units.resize(others.count)
        for i in others.count
        {
            if not readFile(paths[others[i]], ref files[i])
            {
                return {.Wrong, ": a file that it needs cannot be read", "a file cannot be read", 0}
            }

            parseUnit(ref units[i], ref files[i], {command: command}, false)

            // One that cannot be read, which other tests want, declares nothing.
            if units[i].diagnostics.hasErrors()
            {
                units[i] = {}
                continue
            }

            let folder = Path.fileName(Path.directoryName(paths[others[i]].toString()))
            sources.add(LoweringSource{ref files[i], ref units[i], isBelow: folder == "support"})
        }

        lowered = lowerSources(sources.toSlice(), {
            safety: safetyOf(options.configuration, true),
            isDevmode: options.configuration != .Release,
            contractsFloats: contractsFloats(options.configuration),
            showsVariables: options.hasDebugInfo,
            configuration: configurationName(options.configuration),
            tags: options.tags.toSlice(),
            needsStart: true,
            modules: modules,
            context: cast(u64, ref printed),
            workers: 1})
    }

    // What is not supported hides or causes the other errors, so it is looked for first.
    for ref item in unit.diagnostics.items where item.id == .SemaErrNotSupported
    {
        return describe(.Refused, ref file, item)
    }

    for ref other, i in units
    {
        for ref item in other.diagnostics.items where item.id == .SemaErrNotSupported
        {
            return describe(.Refused, ref files[i], item)
        }
    }

    for ref item in unit.diagnostics.items
    {
        let name = openPlaceholder(item.message)
        if name.count != 0 and not Utf8.contains(cast([..] const u8, file.text()), name)
        {
            let cause = Format.toString("the text of '%' keeps the placeholder '%'", item.id.name(), name)
            return {.Wrong, placed(ref file, item.start, item.length, cause), cause, 0}
        }
    }

    for ref other in units
    {
        expected.meetNotes(ref file, other.diagnostics.items.toSlice())
    }

    let list  = ref unit.diagnostics
    var first = 0_u64
    while first < list.items.count
    {
        let next  = nextDiagnostic(list, first)
        let isMet = expected.meet(ref file, list.items[first until next])
        if not isMet and list.items[first].severity == .Error
        {
            let start = list.items[first].start
            if expected.awaitsSanity(file.locationOf(start).line)
            {
                return {.Refused, placed(ref file, start, list.items[first].length, "a message of the sanity analysis did not come"), "a message that this compiler does not have", 0}
            }

            return describe(.Rejected, ref file, list.items[first])
        }

        first = next
    }

    let hasStops = expected.expectStops()

    // The passes that follow the values of a program are not written yet, nor the notes they add.
    var isPartial = false
    for ref item in expected.items where not item.isMet
    {
        isPartial = isPartial or isMissingSanity(item.text)
    }

    // The semantic layer leaves out a source whose `#global if` needs the program to be known.
    for ref item in expected.items where not item.isMet and not item.isLate and not unit.tokens.skipped
    {
        let text   = cast([..] const u8, item.text)
        let isLate = isMissingSanity(item.text) or (isPartial and Utf8.contains(text, "_note_"))
        let cause  = Format.toString("expected '%' did not come", item.text)
        if isMissingId(item.text) or isLate
        {
            return {.Refused, placed(ref file, item.start, item.length, cause), "a message that this compiler does not have", 0}
        }

        return {.Wrong, placed(ref file, item.start, item.length, cause), cause, 0}
    }

    // The errors that are expected leave the tests that they do not reach.
    let isPartRun = hasStops and unit.diagnostics.hasErrors()
    if isPartRun
    {
        keepWholeTests(ref lowered)
    }

    if unit.diagnostics.hasErrors() and not isPartRun or options.stage != .All or isOnlyChecked(options, paths[index].toString())
    {
        return {}
    }

    // The errors of the other sources are measured with them.
    for ref other, i in units where other.diagnostics.hasErrors()
    {
        for ref item in other.diagnostics.items where item.severity == .Error
        {
            return describe(.Rejected, ref files[i], item)
        }
    }

    return runSource(options, sources.toSlice(), modules, ref lowered, ref printed, ref expected, index, starting)
}

// Returns the name of the module made of the sources of a directory given by the command.
private func spaceOf(options: *const Options, path: string)->String
{
    if options.moduleNamespace.length
    {
        return options.moduleNamespace
    }

    let whole = absolutePath(options.directory, path)
    for ref directory in options.directories
    {
        let base = absolutePath(options.directory, directory.toString())
        if whole.length <= base.length or whole[0 until base.length] != base.toString()
        {
            continue
        }

        return spaceNamed(Path.fileName(base.toString()) orelse "")
    }

    return ""
}

// Returns whether a source is in a directory whose programs are checked, and never run.
//
// Only the directory that the command names, and those inside, tell it: a checkout can be anywhere.
private func isOnlyChecked(options: *const Options, path: string)->bool
{
    let whole = absolutePath(options.directory, path)
    var outer = 0_u64
    for ref directory in options.directories
    {
        let base     = absolutePath(options.directory, directory.toString())
        let isInside = whole.length > base.length and whole[0 until base.length] == base.toString()
        let parent   = Path.directoryName(base.toString())
        if isInside and parent != null
        {
            outer = Math.max(outer, parent.count)
        }
    }

    var rest = Path.directoryName(whole.toString())
    while rest != null and rest.count > outer
    {
        let name = Path.fileName(rest)
        if name != null and (name == "sema" or name == "errors")
        {
            return true
        }

        rest = Path.directoryName(rest)
    }

    return false
}

// Returns whether a text is written as the name of a message, and no message has it.
private func isMissingId(text: string)->bool
{
    return text.count != 0 and
           Utf8.contains(cast([..] const u8, text), "_err_") and
           not Utf8.contains(cast([..] const u8, text), " ") and
           not isKnownId(text)
}

// Returns whether a text names a message of the analysis of the values that is not written yet.
private func isMissingSanity(text: string)->bool => Utf8.contains(cast([..] const u8, text), "sanity_") and not isKnownId(text)

private func isKnownId(text: string)->bool
{
    for ref template in DiagnosticTemplates
    {
        if Utf8.contains(cast([..] const u8, template.name), text)
        {
            return true
        }
    }

    return false
}

// Runs a source with each engine, until one refuses it.
private func runSource(options: *const Options, sources: [..] const LoweringSource, modules: [..] const LoweringModule, lowered: *LoweredProgram, printed: *Printed, expected: *ExpectationList, index: u64, starting: *Swag.Mutex)->SuiteResult
{
    var result:    SuiteResult
    var functions: Array!{u32}
    var tests:     Array!{u32}
    var hasMain, hasContext: bool
    for kind in [EntryKind.Need, EntryKind.Run, EntryKind.Init, EntryKind.Test, EntryKind.Main, EntryKind.Drop, EntryKind.Stop]
    {
        for entry in lowered.entries where entry.kind == kind
        {
            functions.add(entry.function)
            if kind == .Test
            {
                tests.add(entry.function)
                result.tests += 1
            }

            hasMain    = hasMain or kind == .Main
            hasContext = hasContext or kind == .Stop
        }
    }

    let both:        [2] Engine = [.Interpreter, .Jit]
    let engines = options.engines.isEmpty() ? cast([..] const Engine, both) : options.engines.toSlice()
    var isOptimized: bool
    var firstStop:   String
    for engine, turn in engines
    {
        if engine == .Native
        {
            let reason = runFile(options, sources, modules, expected, not hasMain or result.tests != 0, firstStop, index, starting)
            if reason.length
            {
                return {.Wrong, Format.toString(": native: %", reason), reason, 0}
            }

            continue
        }

        if engine == .Jit and not isOptimized
        {
            optimizeModule(ref lowered.module, options.optimizationLevel(), 1)
            isOptimized = true
        }

        let name    = engine == .Jit ? "jit" : "interpreter"
        var runner: ProgramRunner
        let refusal = runner.load(ref lowered.module, engine, printed)
        if refusal.length
        {
            return {.Wrong, Format.toString(": %: %", name, refusal), refusal, 0}
        }

        expected.restartStops()
        var isPassedOn: bool
        for function in functions
        {
            var stop: ProgramStop
            if Slice.contains(tests.toSlice(), function)
            {
                stop = runner.callTest(function)
                if stop.message.isEmpty() and not printed.checks.isEmpty()
                {
                    stop = printed.checks[0]
                }
            }
            else
            {
                stop = runner.call(function)
            }

            let isLimit = stop.isLimit or hasContext and engine == .Interpreter and stop.message.length != 0
            if isLimit and turn + 1 != engines.count
            {
                // The context of an interpreter is not the one of the runtime: the next engine tells.
                isPassedOn = true
                break
            }

            if stop.message.length
            {
                let place = placeOfStop(sources, ref stop)
                if place.source == ref sources[0]
                {
                    let location = (cast #unconst (*SourceFile, sources[0].file)).locationOf(place.start)
                    if expected.meetStop(location.line, stop.id, stop.message)
                    {
                        firstStop = firstStop.length ? firstStop : Format.toString(":%:%: ", location.line, location.column)
                        continue
                    }
                }

                let cause = Format.toString("%: %", name, stop.message)
                let file  = cast #unconst (*SourceFile, sources[0].file)
                return {.Wrong, place.source ? placed(file, place.start, place.length, cause) : String.join(": ", cause), cause, 0}
            }
        }

        for ref item in expected.items where item.isLate and not item.isMet and not isPassedOn
        {
            let cause = Format.toString("%: expected '%' did not come", name, item.text)
            return {.Wrong, placed(cast #unconst (*SourceFile, sources[0].file), item.start, item.length, cause), cause, 0}
        }
    }

    return result
}

// Writes the program of a source, runs it as another process, and returns why it is wrong.
//
// It must end by itself, or stop where `stop` tells when the other engines did. Without them, the source tells where. The
// errors that the source expects leave out the tests that they reach, as they do in the other engines.
//
// `starting` keeps a new process from holding a file that another thread still writes, which the system
// would then refuse to start.
private func runFile(options: *const Options, sources: [..] const LoweringSource, modules: [..] const LoweringModule, expected: *const ExpectationList, isTest: bool, stop: string, index: u64, starting: *Swag.Mutex)->String
{
    // The sources already take every thread.
    let choices = ProgramOptions{
        lowering: {
            safety: safetyOf(options.configuration, isTest),
            isDevmode: options.configuration != .Release,
            configuration: configurationName(options.configuration),
            tags: options.tags.toSlice(),
            contractsFloats: contractsFloats(options.configuration),
            showsVariables: options.hasDebugInfo,
            modules: modules},
        level: options.optimizationLevel(),
        hasDebugInfo: options.hasDebugInfo,
        isTest: isTest,
        workers: 1,
        native: {output: .Executable}}
    var lowering = choices.lowering
    lowering.isFile = true
    lowering.system = choices.native.format == .Pe ? .Windows : .Linux
    var lowered = lowerSources(sources, lowering)
    let isPart  = lowered.errorCount != 0
    if isPart
    {
        for ref source, i in sources
        {
            for ref item in source.diagnostics().items where item.severity == .Error
            {
                if i != 0 or not expected.awaits(cast #unconst (*SourceFile, source.file), item)
                {
                    return Format.toString("the program cannot be built: %", item.message)
                }
            }
        }

        keepWholeTests(ref lowered)
    }

    let program = catch finishProgram(ref lowered, sources, choices)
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
    let info = Env.StartInfo{fileName: path, standardOutput: .Pipe, standardError: .Pipe, consoleWindow: false}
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

    // An error of the source left out the test that stopped in the other engines.
    let first = isPart ? "" : stop
    let code  = process.exitCode()
    if code == 102
    {
        let output = process.standardError()
        if first.count != 0 ? Utf8.contains(cast([..] const u8, output), first) : expected.awaitsStopIn(output)
        {
            return {}
        }
    }

    if first.count != 0
    {
        return Format.toString("the program exited with code % instead of stopping at%", code, first)
    }

    if code == 0 and not isPart and expected.awaitsStop()
    {
        return "the program ended instead of stopping where the source expects it"
    }

    return code ? Format.toString("the program exited with code %", code) : {}
}

// Makes the result of a source from the first message that decides it.
private func describe(outcome: SuiteOutcome, file: *SourceFile, item: *const Diagnostic)->SuiteResult
{
    let message = item.part(0).text
    let cause   = outcome == .Refused ? String.from(message) : Format.toString("%: %", item.id.name(), message)
    var missing: String

    // The source that declares it can be another one of the namespace that the message names.
    for start in ["unknown name '", "has no member '"] where message.count > start.count
    {
        let at = Utf8.indexOf(cast([..] const u8, message), start)
        if at >= message.count
        {
            continue
        }

        let rest = message[at + start.count until message.count]
        missing = rest[0 until Math.min(Utf8.indexOf(cast([..] const u8, rest), '\''), rest.count)]
        break
    }

    return {outcome, placed(file, item.start, item.length, cause), outcome == .Refused ? cause : String.from(item.id.name()), 0, missing}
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
