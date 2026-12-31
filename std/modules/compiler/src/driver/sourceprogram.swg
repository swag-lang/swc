#global internal
#global namespace Driver

using Core

#static if #os == Swag.TargetOs.Linux
{
    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    {
        private func chmod(path: [*] const u8, mode: u32)->s32
    }
}

// Compiles the sources of one command as one program, then runs it or writes it.
#[Swag.NoCopy]
struct SourceProgram
{
    options:  *const Options
    writer:   *RecordWriter
    name:     String     // Name of the files to write, without extension
    artifact: Artifact = .Executable     // Kind of file that `build` writes

    space:   String                             // Namespace that holds the declarations, or nothing
    config:  maybe *const Swag.Build.Config     // What the setup of the module chose, or null for sources without one
    home:    String                             // Directory of the module, or nothing for sources without one
    loaded:  [..] const String = []             // Sources that the setup of the module adds with `#load`
    imports: Array!{ImportedModule}             // Modules that the sources need, each one after those that it needs itself
    isAlone: bool                               // No other program uses the sources of these modules

    cache:    maybe *ScriptCache = null          // Keeps the code of the script that the command runs
    held:     HeldImports                        // Keeps what is known of the imports
    record:   maybe *BuildRecord = null          // Remembers the files that `build` writes
    passed:   u32                                // Tests that passed, or test bodies checked
    facts:    maybe *Semantic.SourceFacts        // Receives what the sources do not say by themselves
    proposal: maybe *Semantic.ClauseProposal     // Receives the clauses that the signatures lack

    private
    {
        set:         SourceSet
        isRuntime:   bool                        // The sources are those of the runtime
        sources:     Array!{LoweringSource}      // Sources without a syntax error, those of the imports first
        modules:     Array!{LoweringModule}      // The imports, then the module of the sources
        needs:       Array!{u32}                 // Index of every import
        expected:    Array!{ExpectationList}     // What each source expects, for the test command
        reported:    Array!{u64}                 // Number of diagnostics of each source already written
        lowered:     LoweredProgram
        paths:       Array!{String}     // Sources of a script that an earlier command compiled
        printed:     Printed
        warnings:    WarningNames          // What the options say about them
        hasPrinted:  bool                  // What ran at compile time printed something
        hasRun:      bool                  // The text of the `#run` functions was written
        early:       maybe *EarlyStart     // Set when the program runs before all of it is compiled
        watch:       Time.Stopwatch        // Time of the two parts of the command
        isReady:     bool                  // The second part has something to do
        made:        Array!{u8}            // Bytes of the file to write
        checks:      String                // What `--show-checks` writes
        madeLibrary: Array!{u8}            // Bytes of the archive that goes with it, or nothing
        madeDebug:   Array!{u8}            // Bytes of the debug information that goes with it, or nothing
        madeCount:   u64                   // Number of functions of the program it holds
        making:      Time.Stopwatch        // Time that this file takes
        linked:      Array!{String}        // Files that the linker looked for
        written:     Array!{String}        // Files that `build` wrote
        copied:      Array!{String}        // Libraries that it put beside them
    }
}

impl SourceProgram
{
    mtd opDrop() { Memory.delete(.early) }

    // Frees the sources and the code. Only the counts are left.
    mtd release()
    {
        .sources = {}
        .lowered = {}
        .imports = {}
        .set     = {}
    }

    // Does everything that the command asks for, and reports it. The writer counts the errors.
    mtd compile(paths: [..] const String)
    {
        .prepare(paths)
        .finish()
    }

    // Compiles the sources to fill `facts`, and reports nothing. Returns the index that the first of the sources has there.
    mtd readFacts(paths: [..] const String)->u32
    {
        .warnings = WarningNames.of(.options)
        .load(paths, false, false)
        .lower()
        return cast(u32, .importedCount())
    }

    // Does the first part of the command: all that only reads the sources and writes messages.
    //
    // Several programs can do it at once, as long as each one has a writer of its own.
    mtd prepare(paths: [..] const String)
    {
        .watch.start()
        defer .watch.stop()
        let options = .options
        .warnings = WarningNames.of(options)
        let isTest = options.command == .Test
        var last   = isTest ? options.stage : .All
        if options.command == .Syntax or options.command == .Audit or options.command == .Sema
        {
            last = options.command == .Sema ? .Sema : .Syntax
        }

        .load(paths, isTest, last == .Lex)
        .report()

        let files = countText(paths.count + .importedCount(), "file")
        if last == .Lex or last == .Syntax
        {
            .stage("syntax", [files.toString()], .watch.elapsedMicroseconds())
            .reportMissing()
            if options.command == .Audit and not .writer.errorCount
            {
                var audit: SafetyAudit
                audit.read(ref .set, .writer, .home)
                audit.write(.writer, .watch.elapsedMicroseconds(), not .home.isEmpty())
            }

            return
        }

        if not .writer.errorCount
        {
            .lower()
            .report()
            if not .lowered.addedError.isEmpty()
            {
                .writer.error("sema_err_not_supported", .lowered.addedError.toString(), note: "this source belongs to the runtime or to the compiler, which adds it to the program")
            }
        }

        var tokenCount = .set.tokenCount()
        for ref item in .imports
        {
            tokenCount += item.sources().tokenCount()
        }

        let tokens = countText(tokenCount, "token")
        .stage("sema", [files.toString(), tokens.toString()], .watch.elapsedMicroseconds())
        .reportWithheld()
        if last == .Check
        {
            .reportMissing()
            if not .writer.errorCount
            {
                for entry in .lowered.entries where entry.kind == .Test
                {
                    .passed += 1
                }

                if options.needsTests() and not .passed and options.workspace.isEmpty()
                {
                    reportNoTest(.writer)
                }
            }

            .stage("check", [countText(.passed, "test").toString()], .watch.elapsedMicroseconds())
            return
        }

        // The errors that are expected leave the tests that they do not reach.
        let isPart = isTest and last != .Sema and .lowered.errorCount != 0 and not .writer.errorCount
        if last != .Sema
        {
            .expectStops()
        }

        if isPart
        {
            keepWholeTests(ref .lowered)
        }

        if not .writer.errorCount and not .lowered.errorCount
        {
            .writeShaders()
        }

        if last == .Sema and
           options.exportDirectory.length and
           not .writer.errorCount and
           not .lowered.errorCount
        {
            .exportInterface()
        }

        if .writer.errorCount or last == .Sema or .lowered.errorCount and not isPart
        {
            .reportMissing()
            if isTest
            {
                .stage("test", ["0 tests"], .watch.elapsedMicroseconds())
            }

            return
        }

        .reportMissing()
        if options.exportDirectory.length and not .writer.errorCount
        {
            .exportInterface()
        }

        if .writer.errorCount and not isTest
        {
            return
        }

        .isReady = not Swag.isCancelled() and (options.command != .Build or .artifact == .Export or .make(.artifact))
    }

    // Does the rest: it writes the file, or runs the program.
    mtd finish()
    {
        if not .isReady
        {
            return
        }

        .watch.start()
        let options = .options
        let isTest  = options.command == .Test
        if options.command == .Build
        {
            let isWritten = .artifact == .Export or .writeMade(.artifact).length != 0
            if .record != null and isWritten
            {
                .record.save(ref .lowered, .linked.toSlice(), .written.toSlice(), .copied.toSlice(), .writer)
            }

            return
        }

        var passed, refused = 0_u32
        defer .passed = passed
        if options.isDelivery
        {
            if .hasEntry(.Test)
            {
                .execute(.Native, ref passed, ref refused)
            }
        }
        else
        {
            if options.engines.isEmpty()
            {
                .executeEach(ref passed, ref refused)
            }

            for engine in options.engines
            {
                .execute(engine, ref passed, ref refused)
            }
        }

        if isTest
        {
            // One module of a workspace can have no test with the tag.
            if options.needsTests() and
               passed + refused == 0 and
               options.workspace.isEmpty() and
               (not options.isDelivery or not .writer.errorCount)
            {
                reportNoTest(.writer)
            }

            .stage("test", [testText(passed, refused).toString()], .watch.elapsedMicroseconds())
        }
    }

    // Returns the path of the file that `build` writes, which has no extension when it only checks the sources.
    mtd const outputPath()->String => Path.combine(.directoryOf(.artifact), .artifact == .Export ? .name : .fileNameOf(.artifact))

    // Ends the command when the file is there already, and as the last build wrote it.
    mtd reportKept(elapsed: u64)
    {
        let isChecked = .artifact == .Export
        .stage(isChecked ? "sema" : "build", ["up to date", isChecked ? "" : .fileNameOf(.artifact).toString()], elapsed)
    }

    // Ends a stage, which is wrong when the writer has more errors than the `errors` it started with.
    private mtd stage(name: string, parts: [..] const string, elapsed: u64, errors = 0_u32)
    {
        let passed: Outcome = name == "sema" and .writer.warningCount ? .Warning : .Ok
        .writer.stage(name, .writer.errorCount != errors ? .Error : passed, parts, elapsed)
    }

    private mtd load(paths: [..] const String, isTest, isLexed: bool)
    {
        .isRuntime = isRuntimeSource(paths)
        let command = .options.readsTests() ? Swag.CompilerCommand.Test : .Build
        .set.load(paths, .options.workers, {os: .options.os, command: command, allowReserved: .isRuntime}, isLexed)
        .reported.resize(paths.count)
        .expected.resize(paths.count)
        for i in paths.count
        {
            let failure = .set.failure(i)
            if failure.count
            {
                .writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': %", displayPath(.options.directory, paths[i]), failure))
            }

            if isTest
            {
                .expected[i].read(ref .set.files[i], ref .set.units[i].tokens)
            }
        }
    }

    // Returns whether the options ask for messages that a source expects.
    private mtd const shows(items: [..] const Diagnostic)->bool
    {
        let filter = .options.expectedFilter.toString()
        for ref item in items where .options.showsExpected
        {
            if not filter.count or
               Utf8.contains(cast([..] const u8, item.message), filter) or
               Utf8.contains(cast([..] const u8, item.id.name()), filter)
            {
                return true
            }
        }

        return false
    }

    // Returns the number of sources of the modules that this one needs.
    mtd const importedCount()->u64
    {
        var count = 0_u64
        for ref item in .imports
        {
            count += item.sources().files.count
        }

        return count
    }

    // Returns the runtime checks that the program uses, after the module setup.
    private mtd const safetyGuards()->Swag.SafetyWhat => .config ? .config.safetyGuards : guardsOf(.options.configuration)

    private mtd const safety(isTest: bool)->SafetyOptions
    {
        let guards = .safetyGuards()
        return {
            overflow: guards.has(.Overflow),
            bounds: guards.has(.BoundCheck),
            math: guards.has(.Math),
            nullness: guards.has(.Expect),
            asserts: (isTest and not .options.isDelivery) or guards.has(.Assert),
            cases: guards.has(.Switch),
            borrows: guards.has(.ValueBorrow)}
    }

    private mtd lower()
    {
        for ref item, i in .imports
        {
            .modules.add({space: item.space, needs: item.needs.toSlice(), isImported: true, isLibrary: not item.library.isEmpty()})
            for j in item.sources().files.count
            {
                // The messages of the program before this one are not its own.
                item.messages[j].clear()
                .sources.add(LoweringSource{ref item.sources().files[j], cast #unconst (*SyntaxUnit, ref item.sources().units[j]), module: cast(u32, i), messages: ref item.messages[j]})
            }
        }

        for i in .imports.count
        {
            .needs.add(cast(u32, i))
        }

        if .space.length or .imports.count
        {
            .modules.add({space: .space, needs: .needs.toSlice()})
        }

        for i in .set.files.count where not .set.units[i].diagnostics.hasErrors()
        {
            let isLoaded = Slice.findLinear(.loaded, String.from(.set.files[i].path.toString())) != Swag.U64.Max
            .sources.add(LoweringSource{ref .set.files[i], ref .set.units[i], module: cast(u32, .imports.count), isLoaded: isLoaded})
        }

        .prepareContext(.set.files.isEmpty() ? "" : .set.files[0].path.toString())
        let options = .loweringOptions(cast(u64, ref .printed))
        if .options.shaders.count
        {
            .lowerShaders(options)
            return
        }

        if .held.lower(ref .sources, ref .imports, options, .isAlone, ref .lowered)
        {
            return
        }

        if .cache == null or .options.workers == 1 or .imports.isEmpty()
        {
            .lowered = lowerSources(.sources.toSlice(), options)
            return
        }

        let early = Memory.new!{EarlyStart}()
        early.owner = me
        var isSplit: bool
        .lowered = early.lower(.sources.toSlice(), options, ref isSplit)
        if isSplit
        {
            .early = early
        }
        else
        {
            Memory.delete(early)
        }
    }

    // Compiles the shaders that the options name, and nothing else of the program.
    private mtd lowerShaders(given: LoweringOptions)
    {
        var options = given
        options.arch        = .SpirV
        options.shaders     = .options.shaders.toSlice()
        options.context     = 0
        options.skipsValues = true
        .lowered            = lowerSources(.sources.toSlice(), options)
        if .lowered.errorCount
        {
            return
        }

        if .lowered.module.device.shaders.count != options.shaders.count
        {
            for ref shader in options.shaders where not .hasShader(shader.name)
            {
                .writer.error("cmd_err_invalid_arg", Format.toString("the program has no function '%' with a shader stage attribute", shader.name))
            }

            return
        }

        .lowered.shaders = Semantic.compileLowered(ref .lowered.module, options.workers)
        for ref shader in .lowered.shaders where shader.failure.count != 0
        {
            reportStop(.writer, .options.directory, .sources.toSlice(), {id: .SemaErrShaderRefused, message: Format.toString("a shader cannot have %", shader.failure), position: shader.position})
        }
    }

    private mtd const hasShader(name: string)->bool
    {
        for ref shader in .lowered.module.device.shaders
        {
            let made = .lowered.module.functions[shader.function].name.toString()
            if made == name or
               Utf8.endsWith(made, String.join(".", name)) or
               Utf8.contains(made, String.join(name, "!{").toString())
            {
                return true
            }
        }

        return false
    }

    private mtd prepareContext(path: string)
    {
        .printed.write = .writer.output
        .printed.arguments.clear()
        .printed.arguments.append(path)
        .printed.arguments.append(0_u8)
        for ref argument in .runArguments(.sandboxArgument().toString())
        {
            .printed.arguments.append(argument.toString())
            .printed.arguments.append(0_u8)
        }
    }

    // Returns what the program receives after its name: the arguments of the options, then what tests receive.
    //
    // They ask the library to keep the tests away from the machine: what these write goes to a directory of their
    // own, or to the workspace that holds their sources.
    private mtd const runArguments(sandbox: string)->Array!{String}
    {
        var result = .options.arguments
        if .options.command != .Test
        {
            return result
        }

        result.add("swag.test")
        for ref tag in .options.testTags
        {
            result.add(String.join("swag.test-tag=", tag.toString()))
        }

        result.add(sandbox)
        let corpus = .options.workspace.length ? .options.workspace.toString() : .options.module.toString()
        if corpus.count
        {
            result.add(String.join("swag.sandbox.corpus=", absolutePath(.options.directory, corpus).toString()))
        }

        return result
    }

    // Asks for a directory that the program picks from the number of the process.
    //
    // It has the number of this one. When this one is isolated too, the directory would be its own, which the
    // program would empty: it gets one inside.
    private mtd const sandboxArgument()->String
    {
        return Env.isSandboxed() ? String.join("swag.sandbox=", sandboxOfTests().toString()) : "swag.sandbox"
    }

    // Returns whether the program has the library that isolates it.
    private mtd const hasSandbox()->bool
    {
        if .space == "Core" and .config
        {
            return true
        }

        for ref item in .imports where item.space == "Core"
        {
            return true
        }

        return false
    }

    // Returns the work of the optimizer: what the options ask for, or the choice of the setup.
    mtd const level()->OptimizationLevel
    {
        if .config == null or .options.hasLevel
        {
            return .options.optimizationLevel()
        }

        switch .config.backend.optimLevel
        {
        case .O0: return .None
        case .O1: return .Fast
        case .O2: return .Full
        }
    }

    // Returns how to check the sources, for a program whose host functions receive `context`.
    //
    // A file that is written must not hold an address of this process.
    private mtd const loweringOptions(context: u64)->LoweringOptions
    {
        let isBuild = .options.command == .Build
        let isTest  = .options.command == .Test or isBuild and .artifact == .Test
        return {
            safety: .proposal != null ? {} : .safety(isTest),     // The clauses are the same for all the configurations
            otherSafety: safetyOf(.options.configuration, false),
            sourceRoot: .options.directory,
            hasTests: isTest,
            testTags: .options.testTags.toSlice(),
            needsStart: .options.command == .Test,
            testFiles: .options.testFiles.toSlice(),
            tags: .options.tags.toSlice(),
            config: .config,
            warnings: .warnings.views(),
            cpu: .options.cpuName(),
            modules: .modules.toSlice(),
            workers: .options.workers,
            hasNoSandbox: .options.command == .Run and not .options.asksSandbox(),
            isDevmode: .options.configuration != .Release,
            contractsFloats: .config ? .config.backend.math.fma : contractsFloats(.options.configuration),
            showsVariables: .options.hasDebugInfo,
            configuration: configurationName(.options.configuration),
            describesLinks: .options.exportDirectory.length != 0 or .hasLibraries(),
            isLoaded: isBuild and .artifact == .SharedLibrary and .options.exportDirectory.length == 0,
            isRuntime: .isRuntime,
            facts: .facts,
            proposal: .proposal,
            checksClauses: .options.checksClauses,
            system: .options.os,
            tellsAdded: true,
            isFile: isBuild,
            skipsValues: .facts != null or .options.command == .Test and .options.stage == .Sema,
            canStop: true,
            guardsTests: isTest,
            context: isBuild ? 0 : context}
    }

    // Writes the diagnostics that are new and that no source expects.
    private mtd report()
    {
        // What ran at compile time printed before the compiler found the rest.
        .hasPrinted = .hasPrinted or not .lowered.printed.isEmpty()
        .writer.write(.lowered.printed)
        .lowered.printed.clear()
        for ref item in .imports
        {
            // A warning is for the one who compiles the module itself.
            for ref messages, i in item.messages where messages.hasErrors()
            {
                .writer.diagnostics(cast #unconst (*SourceFile, ref item.sources().files[i]), messages)
            }
        }

        for i in .set.files.count
        {
            let file  = ref .set.files[i]
            let list  = ref .set.units[i].diagnostics
            var text: String
            var first = .reported[i]
            while first < list.items.count
            {
                let next  = nextDiagnostic(list, first)
                let items = list.items[first until next]
                for ref item in items where not item.origin.path.isEmpty()
                {
                    for j in .set.files.count where item.origin.path == .set.files[j].path
                    {
                        .expected[j].meetNotes(ref .set.files[j], items)
                        break
                    }
                }

                if not .expected[i].meet(file, items)
                {
                    appendDiagnostic(ref text, .options.directory, file, items)
                    .writer.errorCount   += items[0].severity == .Error ? 1 : 0
                    .writer.warningCount += items[0].severity == .Warning ? 1 : 0
                }
                else if .shows(items)
                {
                    appendDiagnostic(ref text, .options.directory, file, items)
                }

                first = next
            }

            .reported[i] = first
            .writer.write(text)
        }
    }

    // Tells how many errors were left out, so that the count of the others is not taken for all of them.
    private mtd reportWithheld()
    {
        let names  = .lowered.withheldNames
        let others = .lowered.withheldOthers
        if names + others != 0
        {
            .writer.write(Format.toString("note: % and % not reported because of parts that are not supported yet\n",
                                          countText(names, "unknown name").toString(),
                                          countText(others, "other error").toString()))
        }
    }

    // Reports the expected messages that did not come. Another error can be the reason, so that only a program
    // without one looks for them. With `isLate`, they are those that only the program that runs gives.
    private mtd reportMissing(isLate = false)
    {
        if .writer.errorCount and not isLate
        {
            return
        }

        for i in .set.files.count
        {
            for ref item in .expected[i].items where not item.isMet and item.isLate == isLate and not .set.units[i].tokens.skipped
            {
                var text: String
                appendError(ref text,
                            .options.directory,
                            ref .set.files[i],
                            item.start,
                            item.length,
                            "unittest_err_not_raised",
                            "source declares an expected diagnostic, but this run did not raise it")
                .writer.errorCount += 1
                .writer.write(text)
            }
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Execution

    // Runs a script that an earlier command compiled, whose path is `script`.
    mtd runImage(image: *ScriptImage, script: string)
    {
        if .printed.arguments.isEmpty()
        {
            .prepareContext(script)
        }

        var runner: ProgramRunner
        let reason = runner.loadImage(image, ref .printed)
        if reason.length
        {
            .writer.error("cmd_err_program_not_loaded", reason)
            return
        }

        .paths = #move image.sources
        for function in image.entries
        {
            if not .finishes(runner.call(function))
            {
                break
            }
        }
    }

    // Runs what starts, makes and ends a program, until something stops it.
    mtd runEntries(runner: *ProgramRunner, entries: *const Array!{LoweredEntry})
        where ends .sources
    {
        for kind in entryOrder(false)
        {
            for entry in deref entries where entry.kind == kind
            {
                if not .finishes(runner.call(entry.function))
                {
                    return
                }
            }
        }
    }

    // Compiles the code of the script for this command and the next ones, and runs it.
    private mtd runAndKeep()
    {
        var image: ScriptImage
        if not .makeImage(ref image, ref .lowered, .options.workers)
        {
            .writer.error("cmd_err_program_not_loaded", "the program is too large")
            return
        }

        .saveImage(ref image, ref .lowered)
        .runImage(ref image, .set.files[0].path)
    }

    // Compiles the code of the script for the next commands. Another thread can run it meanwhile.
    mtd keepImage(program: *const LoweredProgram, workers: u32)
    {
        var image: ScriptImage
        if .makeImage(ref image, program, workers)
        {
            .saveImage(ref image, program)
        }
    }

    private mtd const makeImage(image: *ScriptImage, program: *const LoweredProgram, workers: u32)->bool
    {
        let module = ref program.module
        image.code = catch JitImage.make(module, engineOptions(workers))
        {
            return false
        }

        for ref host in module.hosts
        {
            image.hosts.add({host.name, host.library, host.isIndirect or host.isWindows})
        }

        for kind in entryOrder(false)
        {
            for entry in program.entries where entry.kind == kind
            {
                image.entries.add(entry.function)
            }
        }

        for ref source in .sources
        {
            image.sources.add(source.file.path)
        }

        return true
    }

    // Keeps the code, unless the next command would not repeat what the compiler says about the script.
    private mtd saveImage(image: *const ScriptImage, program: *const LoweredProgram)
    {
        let cache = unwrap .cache
        if .set.units[0].diagnostics.items.isEmpty() and not .hasPrinted and program.printed.isEmpty()
        {
            cache.watchIncluded(program.included.toSlice())
            cache.save(image)
        }
    }

    // Reads the sources of a program that was compiled earlier, to find a place in them.
    private mtd readPlaces()
    {
        if not .sources.isEmpty()
        {
            return
        }

        .set.load(.paths.toSlice(), .options.workers, isLexed: true)
        for i in .set.files.count
        {
            .sources.add(LoweringSource{ref .set.files[i], ref .set.units[i]})
        }
    }

    // Runs the program with its two engines: the JIT, then a file for the tests of an executable.
    private mtd executeEach(passed, refused: *u32)
    {
        let options = .options
        let isTest  = options.command == .Test
        if (.hasArchives() or .hasLibraries()) and options.hasOutput
        {
            // Only a file holds the objects of an archive, and starts the libraries of other programs.
            .execute(.Native, passed, refused)
            return
        }

        if not isTest or options.testsInMemory or not options.hasOutput
        {
            .execute(.Jit, passed, refused)
        }

        let isAlone = not options.testsInMemory
        if not isTest or
           not options.testsAsFile or
           not options.hasOutput or
           .artifact != .Executable or
           not .hasEntry(.Test) or
           .expectsStops()
        {
            return
        }

        // The tests are counted once.
        var again, wrong = 0_u32
        .execute(.Native, isAlone ? passed : ref again, isAlone ? refused : ref wrong)
        if not isAlone
        {
            deref refused += wrong
        }
    }

    // Returns whether the program takes functions from an archive of another language.
    private mtd const hasArchives()->bool
    {
        for ref host in .lowered.module.hosts where not host.archive.isEmpty()
        {
            return true
        }

        return false
    }

    // Returns whether the program uses a module through its library.
    private mtd const hasLibraries()->bool
    {
        for ref item in .imports where not item.library.isEmpty()
        {
            return true
        }

        return false
    }

    // Writes the module of each shader and what it costs, as far as the options ask for them.
    private mtd writeShaders()
    {
        let options = .options
        for ref shader, i in .lowered.shaders
        {
            if options.shaders.count
            {
                let made = ref .lowered.module.device.shaders[i]
                let varyingFields = shader.hasVaryingInfo
                                    ? Format.toString("inputs=% outputs=% ", varyingText(shader.inputs.toSlice()), varyingText(shader.outputs.toSlice()))
                                    : String{}
                .writer.write(Format.toString("[swag.shader] stage=% workgroup=%,%,% constants=% specialization=% structures=% constantlayout=% specializationlayout=% %name=%\n",
                                              cast(u32, made.stage),
                                              made.workgroup[0],
                                              made.workgroup[1],
                                              made.workgroup[2],
                                              shader.constantSize,
                                              shader.specializationSize,
                                              numbersText(shader.structures.toSlice()),
                                              shader.constantLayout,
                                              shader.specializationLayout,
                                              varyingFields,
                                              shader.name))
            }

            if options.shaderDirectory.length
            {
                let path  = Path.combine(absolutePath(options.directory, options.shaderDirectory), Format.toString("%.spv", shader.name).toString())
                let bytes = Swag.makeSlice(cast(*const u8, shader.words.storage()), shader.words.count * 4)
                if not writeProgram(path, bytes, false)
                {
                    .writer.error("cmd_err_link_artifact_write_failed", Format.toString("cannot write the shader '%': the system refuses it", displayPath(options.directory, path)))
                    return
                }

                .written.add(path)
            }

            if options.showsShaders
            {
                let cost = shader.statistics
                .writer.write(Format.toString("shader ok: %, %, %, %, %\n",
                                              shader.name,
                                              countText(cost.instructions, "instruction"),
                                              countText(cost.wordAccesses, "word view"),
                                              countText(cost.splitVectors, "split vector"),
                                              countText(cost.exitFlags, "exit flag")))
            }
        }
    }

    // Writes the interface of the module, with a setup that makes a module of it.
    private mtd exportInterface()
    {
        let options = .options
        var setup   = String.join(InterfaceMark, "\n")
        for i in .imports.count
        {
            let item = ref .imports[i]
            setup.append(item.library.isEmpty() ? Format.toString("#import(\"%\", location: \"%\")\n", Path.fileName(item.home), item.location) : Format.toString("#import(\"%\")\n", item.module))
        }

        let kind = .artifact == .StaticLibrary ? "StaticLibrary" : .artifact == .Export ? "Export" : "SharedLibrary"
        setup.append(Format.toString("\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.name            = \"%\"\n    cfg.moduleNamespace = \"%\"\n    cfg.backendKind     = .%\n}\n", .name, .space, kind))

        let directory = absolutePath(options.directory, options.exportDirectory)
        let first     = Path.combine(.home, "src")
        let included  = .interfaceFiles(.home.length ? first.toString() : "")
        var files: Array!{String}
        files.add(Path.combine(directory, "module.swg"))
        for ref file in included
        {
            files.add(Path.combine(directory, file.place))
        }

        var isWritten = writeProgram(files[0], cast([..] const u8, setup.toString()), false) and copyFiles(included.toSlice(), directory)
        for ref source, i in .sources where source.module == .imports.count
        {
            let path  = source.file.path.toString()
            let isIn  = .home.length and Utf8.startsWith(cast([..] const u8, path), first.toString())
            let place = Path.combine("src", isIn ? displayPath(first, path) : Path.fileName(path) orelse "")
            let text  = writeInterface(source, cast(u32, i), ref .lowered, .artifact == .Export ? "" : .name.toString(), place, included.toSlice())
            files.add(Path.combine(directory, place))
            isWritten = isWritten and writeProgram(files.back(), cast([..] const u8, text.toString()), false)
        }

        .written.add(files.toSlice())
        if not isWritten
        {
            .writer.error("cmd_err_link_artifact_write_failed", Format.toString("cannot write the interface in '%': the system refuses it", displayPath(options.directory, directory)))
        }
    }

    // Lists the files that the sources of the module read with `#include`, with their places in its interface.
    //
    // Those of `first`, the directory of these sources, keep their place there.
    private mtd const interfaceFiles(first: string)->Array!{InterfaceFile}
    {
        var result: #returntype
        var known:  HashSet!{String}
        var others: HashSet!{String}
        for ref path in .lowered.included
        {
            let whole = absolutePath(.options.directory, path.toString())
            let place = displayPath(first, whole)
            if place.count == whole.length
            {
                others.add(path)
            }
            else if not known.contains(path)
            {
                known.add(path)
                result.add(InterfaceFile{path, Path.combine("src", place)})
            }
        }

        for ref source in .sources where source.module == .imports.count
        {
            for ref path in includedPaths(source) where others.contains(path) and not known.contains(path)
            {
                known.add(path)
                result.add(InterfaceFile{path, Format.toString("%/%/%", IncludedDirectory, result.count, Path.fileName(path.toString()) orelse "")})
            }
        }

        return result
    }

    // Puts the shared libraries that the program uses beside its file.
    private mtd copyLibraries(directory: string)->bool
    {
        for ref item in .imports where not item.library.isEmpty() and not item.isStatic
        {
            let path = Path.combine(directory, Path.fileName(item.library))
            if Path.equals(path, item.library)
            {
                continue
            }

            let bytes = catch File.readAllBytes(item.library)
            {
                .writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': %", displayPath(.options.directory, item.library), File.exists(item.library) ? "the system refuses it" : "path does not exist"))
                return false
            }

            .copied.add(path)
            if not writeProgram(path, bytes.toSlice(), true)
            {
                .writer.error("cmd_err_link_artifact_write_failed", Format.toString("cannot write '%': the system refuses it", displayPath(.options.directory, path)))
                return false
            }
        }

        return true
    }

    // Returns whether a source expects a message, which only this process can compare with the one that comes.
    private mtd const expectsStops()->bool
    {
        for ref expected in .expected
        {
            for ref item in expected.items where item.isLate
            {
                return true
            }
        }

        return false
    }

    // Runs `#main`, or the tests, and counts the tests.
    private mtd execute(engine: Engine, passed, refused: *u32)
    {
        let errors = .writer.errorCount
        for ref expected in .expected
        {
            expected.restartStops()
        }

        var watch: Time.Stopwatch
        watch.start()
        if engine == .Native
        {
            .executeFile(passed, refused)
            return
        }

        // The program starts with its `#run` functions.
        .hasRun = true
        let isTest = .options.command == .Test
        if isTest and choosesTests(ref .options.arguments) and not .chooseEntries()
        {
            return
        }

        if not isTest and not .hasEntry(.Main)
        {
            .reportNoMain()
            return
        }

        if let early = .early
        {
            early.run(ref .lowered, ref .printed)
            return
        }

        // What nothing runs is not worth compiling.
        let other = isTest ? EntryKind.Main : .Test
        var kept: Array!{u32}
        for ref entry in .lowered.entries where entry.kind != other
        {
            kept.add(entry.function)
        }

        // The native program of the same tests comes after this one.
        .lowered.forgetProofs()
        let moved = removeUnusedFunctions(ref .lowered.module, kept.toSlice(), dropsData: true)
        for ref entry in .lowered.entries where entry.kind != other
        {
            entry.function = moved[entry.function]
        }

        optimizeModule(ref .lowered.module, .level(), .options.workers)
        if .cache != null and engine == .Jit and not isTest
        {
            .runAndKeep()
            return
        }

        // A test that stops can leave code that still runs, which nothing can take away then.
        let runner      = Memory.new!{ProgramRunner}()
        var isAbandoned = false
        defer if not isAbandoned
        {
            Memory.delete(runner)
        }

        let reason = runner.load(ref .lowered.module, engine, ref .printed, .options.workers)
        if reason.length
        {
            .writer.error("cmd_err_program_not_loaded", reason)
            return
        }

        // The directory that the program makes shows that it is isolated.
        let isIsolated = isTest and .hasSandbox()
        let sandbox    = isIsolated ? sandboxOfTests() : String{}
        if isIsolated and not removeSandbox(sandbox)
        {
            .writer.error("cmd_err_program_not_loaded", Format.toString("cannot empty the sandbox of the tests, '%'", sandbox))
            return
        }

        defer if isIsolated
        {
            discard removeSandbox(sandbox)
        }

        let name         = engine == .Jit ? "jit" : "interpreter"
        let first        = deref passed
        let firstRefused = deref refused
        var isReady      = true
        var test         = 0_u64
        for kind in entryOrder(isTest) where isReady
        {
            if kind == .Test and isIsolated and .hasEntry(.Test) and not Directory.exists(sandbox)
            {
                .writer.error("cmd_err_program_not_loaded", "the tests do not run: the program is not isolated from the machine")
                break
            }

            for entry in .lowered.entries where entry.kind == kind and isReady
            {
                if kind == .Test
                {
                    test += 1
                    if .runTest(runner, name, entry, passed, refused) or not .canGoOn(engine)
                    {
                        continue
                    }

                    // It keeps its locks and its threads. The other tests run without them.
                    isAbandoned = true
                    isReady     = false
                    runner.abandon()
                    .runOthers(test, name, isIsolated, passed, refused)
                }
                else
                {
                    let stop  = runner.call(entry.function)
                    let isMet = kind == .Run and .meetsStop(stop) or .finishes(stop)

                    // A test does not need the other code that runs before it.
                    isReady = isMet or isTest and kind == .Run
                }
            }
        }

        if isTest
        {
            if not .options.isFiltered()
            {
                .reportMissing(isLate: true)
            }

            .stage(name, [testText(deref passed - first, deref refused - firstRefused).toString()], watch.elapsedMicroseconds(), errors)
        }
        else
        {
            .stage("run", [name], watch.elapsedMicroseconds(), errors)
        }
    }

    // Keeps the tests that the arguments of the program ask for. Returns false when one of these matches none.
    private mtd chooseEntries()->bool
    {
        var list: String
        let missed = chooseTests(ref .lowered, .sources.toSlice(), ref .options.arguments, ref list)
        .writer.write(list)
        if missed.length
        {
            .writer.error("cmd_err_test_filter_no_match", Format.toString("no '#test' function ran: none matches %", missed))
        }

        return missed.length == 0
    }

    // Returns whether other processes can run the tests that follow one that was stopped.
    private mtd const canGoOn(engine: Engine)->bool => engine == .Jit and .options.testCompiler.length != 0

    // Runs one test between the lines that a tool reads to follow the run. Returns false when it was stopped, and no
    // source expected it.
    private mtd runTest(runner: *ProgramRunner, engine: string, entry: LoweredEntry, passed, refused: *u32)->bool
    {
        .startTest(entry, deref passed + deref refused, deref refused)
        for ready in .lowered.entries where ready.kind == .Ready
        {
            discard runner.call(ready.function)
        }

        let stop   = runner.callTest(entry.function)
        let checks = #move .printed.checks
        return .endTest(engine, entry, stop, checks.toSlice(), passed, refused)
    }

    private mtd startTest(entry: LoweredEntry, done, refused: u32)
    {
        .writer.write(Format.toString("[swag.test] event=start executed=% failed=% name=%\n", done, refused, nameOfTest(.sources.toSlice(), entry.position)))
    }

    // Counts a test and writes what it did. Returns false when it was stopped, and no source expected it.
    private mtd endTest(engine: string, entry: LoweredEntry, stop: ProgramStop, checks: [..] const ProgramStop, passed, refused: *u32)->bool
    {
        let place = nameOfTest(.sources.toSlice(), entry.position)
        let done  = deref passed + deref refused
        for ref check in checks
        {
            discard .finishes(check)
        }

        let isEnded  = .meetsStop(stop) or .finishes(stop)
        let isPassed = isEnded and checks.count == 0
        if isPassed
        {
            deref passed += 1
        }
        else
        {
            deref refused += 1
            .writer.write(Format.toString("note: '#test' at % did not pass with the engine '%'\n", place, engine))
        }

        .writer.write(Format.toString("[swag.test] event=% executed=% failed=% name=%\n", isPassed ? "pass" : "fail", done + 1, deref refused, place))
        return isEnded
    }

    // Runs the tests from the one of index `first` in other processes, each one until a test stops it.
    private mtd runOthers(first: u64, engine: string, isIsolated: bool, passed, refused: *u32)
    {
        var tests: Array!{LoweredEntry}
        for entry in .lowered.entries where entry.kind == .Test
        {
            tests.add(entry)
        }

        if first == tests.count
        {
            return
        }

        let directory = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("swag-tests-%", Env.Process.currentProcessId()))
        let path      = Path.combine(directory, "tests")
        let sandbox   = isIsolated ? String.join("", sandboxOfTests(), "-next") : String{}
        defer
        {
            discard catch Directory.delete(directory, recurse: true)
            if isIsolated
            {
                discard removeSandbox(sandbox)
            }
        }

        var image: TestImage
        if not .makeTests(ref image, tests.toSlice(), sandbox) or not saveTests(path, ref image)
        {
            .writer.error("cmd_err_program_not_loaded", "cannot write the program for the tests that follow the one that was stopped")
            return
        }

        image = {}
        var next = first
        while next < tests.count
        {
            if isIsolated and not removeSandbox(sandbox)
            {
                .writer.error("cmd_err_program_not_loaded", Format.toString("cannot empty the sandbox of the tests, '%'", sandbox))
                return
            }

            if not .runProcess(path, tests.toSlice(), ref next, engine, passed, refused)
            {
                return
            }
        }
    }

    // Runs the tests from `next` in one process, and moves `next` after the last one that ran. Returns false when the
    // process cannot run them.
    private mtd runProcess(path: string, tests: [..] const LoweredEntry, next: *u64, engine: string, passed, refused: *u32)->bool
    {
        var process = catch TestProcess.start(.options.testCompiler, path, deref next)
        {
            .writer.error("cmd_err_program_not_loaded", "cannot start a process for the tests that follow the one that was stopped")
            return false
        }

        // What the program prints before its first test was already written.
        let writer        = .writer
        let write: Output = func|writer|(text) { writer.write(text) }
        let hide:  Output = func||(_) {}
        var event: TestEvent
        if not process.next(ref event, hide) or event.mark != .Ready
        {
            if event.mark != .Refused or .finishes(event.result.stop)
            {
                .writer.error("cmd_err_program_not_loaded", Format.toString("the process of the tests ended with code % before the first one", process.exitCode()))
            }

            return false
        }

        while deref next < tests.count
        {
            let entry = tests[deref next]
            .startTest(entry, deref passed + deref refused, deref refused)
            deref next += 1
            if not process.next(ref event, write)
            {
                let stop = ProgramStop{message: Format.toString("the process of the test ended with code %", process.exitCode()), position: entry.position}
                discard .endTest(engine, entry, stop, [], passed, refused)
                return true
            }

            discard .endTest(engine, entry, event.result.stop, event.result.checks.toSlice(), passed, refused)
            if event.result.stop.message.length
            {
                process.stop()
                return true
            }
        }

        if process.next(ref event, write)
        {
            discard .finishes(event.result.stop)
        }

        return true
    }

    // Makes the code of the program for other processes.
    private mtd makeTests(image: *TestImage, tests: [..] const LoweredEntry, sandbox: string)->bool
    {
        // The addresses are those of this process.
        for ref host in .lowered.module.hosts where not host.isIndirect and not host.isWindows
        {
            host.address = null
        }

        if not .makeImage(ref image.code, ref .lowered, .options.workers)
        {
            return false
        }

        image.code.entries.clear()
        for entry in tests
        {
            image.code.entries.add(entry.function)
        }

        for kind in entryOrder(true) where kind != .Test
        {
            for entry in .lowered.entries where entry.kind == kind
            {
                if kind == .Drop or kind == .Stop
                {
                    image.ends.add(entry.function)
                    continue
                }

                image.starts.add(entry.function)
                if kind == .Run
                {
                    image.runs.add(entry.function)
                }
            }
        }

        for entry in .lowered.entries where entry.kind == .Ready
        {
            image.readies.add(entry.function)
        }

        // Each process gets the same directory, which is empty when it starts.
        image.sandbox = sandbox
        for argument in Tokenize.split(.printed.arguments, 0_u8) where argument.count != 0
        {
            if sandbox.count != 0 and (argument == "swag.sandbox" or Utf8.startsWith(argument, "swag.sandbox="))
            {
                image.arguments.append("swag.sandbox=")
                image.arguments.append(sandbox)
            }
            else
            {
                image.arguments.append(argument)
            }

            image.arguments.append(0_u8)
        }

        return true
    }

    // Tells that the messages that did not come yet and stop a program are expected from the tests.
    private mtd expectStops()
    {
        for ref expected in .expected
        {
            discard expected.expectStops()
        }
    }

    // Returns whether the sources expect what stopped a test.
    private mtd meetsStop(stop: ProgramStop)->bool
    {
        if not stop.message.length
        {
            return false
        }

        let place = placeOfStop(.sources.toSlice(), ref stop)
        for i in .set.files.count where place.source and place.source.file == ref .set.files[i]
        {
            let line = .set.files[i].locationOf(place.start).line
            if .expected[i].meetStop(line, stop.id, stop.message)
            {
                .printed.flush()
                return true
            }
        }

        return false
    }

    // Writes what is left of the output of a function, and why it stopped if it did not return.
    private mtd finishes(stop: ProgramStop)->bool
    {
        .printed.flush()
        if not stop.message.length
        {
            return true
        }

        .readPlaces()
        reportStop(.writer, .options.directory, .sources.toSlice(), stop)
        return false
    }

    private mtd const hasEntry(kind: EntryKind)->bool
    {
        for entry in .lowered.entries where entry.kind == kind
        {
            return true
        }

        return false
    }

    // Returns whether an executable has code to run: `#main`, or the hooks of a module that has nothing else.
    private mtd const hasProgramCode()->bool
    {
        return .hasEntry(.Main) or .hasEntry(.Init) or .hasEntry(.Drop)
    }

    private mtd reportNoMain()
    {
        .writer.error("cmd_err_native_main_missing", "native executable needs a '#main' function", "", "add '#main { ... }' to the executable's sources")
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Files

    // Writes the program, runs it as another process and reports what it did.
    private mtd executeFile(passed, refused: *u32)
    {
        let isTest = .options.command == .Test
        let errors = .writer.errorCount
        let path   = .build(isTest ? .Test : .Executable)
        if .writer.errorCount != errors
        {
            return
        }

        var watch: Time.Stopwatch
        watch.start()
        let shown = displayPath(.options.directory, path)
        if .options.isDelivery
        {
            let guards = .safetyGuards()
            .stage("delivery",
                   [shown,
                    configurationName(.options.configuration),
                    Format.toString("optimization=O%", cast(u8, .level())),
                    Format.toString("safety=0x%{X04}", cast(u16, guards)),
                    guards.has(.Assert) ? "assertions=on" : "assertions=off"],
                   .making.elapsedMicroseconds(),
                   errors)
        }

        let given = .runArguments("swag.sandbox")
        var arguments: Array!{string}
        for ref argument in given
        {
            arguments.add(argument.toString())
        }

        let info    = Env.StartInfo{fileName: path, arguments: arguments.toSlice(), standardOutput: .Pipe, standardError: .Pipe, consoleWindow: false}
        var process = catch Env.startProcess(info)
        {
            .writer.error("cmd_err_native_artifact_start_failed", Format.toString("cannot start '%': the system refuses it", shown))
            return
        }

        let isTimed = isTest or .options.isSmoke
        if not isTimed
        {
            discard catch process.waitForExit()
        }
        else if not (catch process.tryWaitForExit(Time.Duration.fromSeconds(cast(f64, .options.runTimeout))) orelse false)
        {
            discard catch process.kill()
            discard catch process.waitForExit()
            let output = process.standardOutput()
            .writer.write(output)
            .writer.write(process.standardError())
            .writer.error("cmd_err_native_artifact_failed", Format.toString("generated executable '%' did not finish within % seconds", shown, .options.runTimeout))
            if isTest
            {
                let tally = tallyOf(output, includeProgress: true)
                deref passed  += tally.executed - tally.failed
                deref refused += tally.failed + 1
            }

            return
        }

        .writer.write(process.standardOutput())
        .writer.write(process.standardError())
        let tally = isTest ? tallyOf(process.standardOutput()) : {}
        if tally.failed and process.exitCode() == 102
        {
            .writer.error("cmd_err_native_tests_failed", Format.toString("generated executable '%' result: % did not pass", shown, tally.failed))
            deref passed  += tally.executed - tally.failed
            deref refused += tally.failed
        }
        else if process.exitCode() != 0
        {
            .writer.error("cmd_err_native_artifact_failed", Format.toString("generated executable '%' exited with code % (0x%{X08})", shown, process.exitCode(), process.exitCode()))
            deref refused += isTest ? 1 : 0
        }
        else if isTest and not tally.isWritten
        {
            .writer.error("cmd_err_native_artifact_failed", Format.toString("generated executable '%' ended before the last of its tests", shown))
            deref refused += 1
        }
        else if isTest
        {
            deref passed += tally.executed
        }

        .stage("run", ["native"], watch.elapsedMicroseconds(), errors)
    }

    // Writes a file, and returns its path.
    private mtd build(artifact: Artifact)->String => .make(artifact) ? .writeMade(artifact) : {}

    private mtd const fileNameOf(artifact: Artifact)->String
    {
        const Suffixes        = ["", ".so", ".o", ".a", "", ".test", ""]
        const WindowsSuffixes = [".exe", ".dll", ".obj", ".lib", "", ".test.exe", ".exe"]
        return String.join(.name, (.options.os == .Windows ? WindowsSuffixes : Suffixes)[cast(u64, artifact)])
    }

    // Makes the bytes of a file, and returns whether it can be written.
    private mtd make(artifact: Artifact)->bool
    {
        let isWindows = .options.os == .Windows
        .making.restart()
        defer .making.stop()
        if artifact == .Executable and not .hasProgramCode()
        {
            .reportNoMain()
            return false
        }

        var names: Array!{String}
        if artifact == .SharedLibrary or artifact == .Object or artifact == .StaticLibrary
        {
            names = .collectExports()
        }

        var exports: Array!{FunctionExport}
        var symbols: HashSet!{string}
        for ref host in .lowered.module.hosts
        {
            symbols.add(host.name.toString())
        }

        // The interface names the functions of the library already, each one by a symbol of its own.
        let hasInterface = .options.exportDirectory.length != 0 and (artifact == .SharedLibrary or artifact == .StaticLibrary)
        for ref it in .lowered.functions where hasInterface and it.module == .imports.count
        {
            symbols.add(it.symbol.toString())
        }

        for ref name in names
        {
            // Another function has the short name already, here or in a library: the whole name tells them apart. Two
            // functions with the same whole name only differ by their parameters, which a symbol does not tell: the first
            // one keeps it.
            let short  = lastPart(name.toString())
            let symbol = symbols.contains(short) ? name.toString() : short
            if not symbols.contains(symbol)
            {
                symbols.add(symbol)
                exports.add(FunctionExport{name.toString(), symbol})
            }
        }

        let file   = .fileNameOf(artifact)
        var native = NativeOptions{format: isWindows ? .Pe : .Elf, hasSymbols: .options.hasDebugInfo}
        native.libraryName = isWindows and artifact == .SharedLibrary ? file.toString() : ""
        switch artifact
        {
        case .Executable, .Test, .Default: native.output = .Executable
        case .SharedLibrary:               native.output = .SharedLibrary
        case .Object, .StaticLibrary:      native.output = .Object
        case .Export:                      return false
        }

        let debugName = isWindows and .options.hasDebugInfo and native.output != .Object ? String.join(.name, artifact == .Test ? ".test.pdb" : ".pdb") : String{}
        native.debugName = debugName.toString()

        var icon: Array!{u8}
        if isWindows and native.output == .Executable and .config != null
        {
            let config = .config
            native.hasWindow = config.backendSubKind != .Console
            if artifact != .Test
            {
                if not .readIcon(ref icon, config.resAppIcoFileName orelse "")
                {
                    return false
                }

                native.resources = NativeResources{
                    icon: icon.toSlice(),
                    name: config.resAppName orelse "",
                    description: config.resAppDescription orelse "",
                    company: config.resAppCompany orelse "",
                    copyright: config.resAppCopyright orelse "",
                    fileName: file.toString(),
                    version: config.moduleVersion,
                    revision: config.moduleRevision,
                    build: config.moduleBuildNum}
            }
        }

        var libraries, archives: Array!{string}
        var libraryModules:      Array!{u32}
        for ref item, i in .imports where not item.library.isEmpty()
        {
            libraries.add(item.name.toString())
            archives.add(item.isStatic ? item.library.toString() : "")
            libraryModules.add(cast(u32, i))
        }

        var choices = ProgramOptions{
            interfaceName: hasInterface ? .name.toString() : "",
            libraries: libraries.toSlice(),
            libraryArchives: archives.toSlice(),
            libraryModules: libraryModules.toSlice(),
            ownModule: cast(u32, .imports.count),
            lowering: .loweringOptions(0),
            level: .level(),
            exports: exports.toSlice(),
            hasDebugInfo: .options.hasDebugInfo,
            isTest: artifact == .Test,
            workers: .options.workers,
            countsChecks: .options.showsChecks,
            directory: .options.directory.toString(),
            native: native}

        var codePath: String
        if .held.isOpen()
        {
            codePath          = .held.codePath(artifact)
            choices.keptPath  = codePath.toString()
            choices.keptState = .held.choices()
            if .options.isRebuild
            {
                deleteKeptCode(codePath.toString())
            }
        }

        if .options.command == .Build
        {
            // The code is written, and making the file takes as much memory as the syntax.
            .set.releaseSyntax()
            for ref item in .imports where .isAlone
            {
                (unwrap item.shared).releaseSyntax()
            }
        }

        // The tests can have run already with another engine, which changes the program.
        var again: LoweredProgram
        if .options.command != .Build
        {
            var lowering = choices.lowering
            lowering.isFile = true
            again = lowerSources(.sources.toSlice(), lowering)
            if not .hasRun
            {
                // The rest of what it printed was written when the sources were checked.
                .writer.write(again.printedRuns)
                .hasRun = true
            }

            if again.errorCount != 0 and not .keepExpected(ref again)
            {
                return false
            }
        }

        let whole = .options.command == .Build ? ref .lowered : ref again
        .madeCount = whole.module.functions.count

        // A linker finds the functions of an archive in its list.
        var shared: Array!{String}
        if choices.interfaceName.count and artifact == .StaticLibrary
        {
            shared.add(String.join(.name, StartSuffix))
            shared.add(String.join(.name, StopSuffix))
            for ref it in whole.functions where it.module == choices.ownModule
            {
                shared.add(it.symbol)
            }
        }

        var program = catch finishProgram(whole, .sources.toSlice(), choices) as error
        {
            let because = (catch cast(Swag.BaseError, error) orelse {}).message orelse "the file cannot be made"
            .writer.error("cmd_err_native_artifact_refused", Format.toString("cannot build the program: %", because))
            return false
        }

        .made      = #move program.bytes
        .madeDebug = #move program.debugFile
        .linked    = #move program.linked
        .checks    = .options.showsChecks ? program.checks.describe() : String{}
        if artifact == .StaticLibrary
        {
            var defined: Array!{string}
            for ref it in exports
            {
                defined.add(it.symbol orelse "")
            }

            for ref it in shared
            {
                defined.add(it.toString())
            }

            let member = String.join(.name, isWindows ? ".obj" : ".o")
            .made = buildArchive(member, .made.toSlice(), defined.toSlice(), native.format)
        }

        if isWindows and artifact == .SharedLibrary
        {
            var shown: Array!{string}
            for ref it in exports
            {
                shown.add(it.symbol orelse "")
            }

            .madeLibrary = buildImportLibrary(file, shown.toSlice())
        }

        return true
    }

    // Leaves out of a program of tests what its errors reach, and returns false after one that no source expects.
    private mtd keepExpected(program: *LoweredProgram)->bool
    {
        for i in .set.files.count
        {
            for ref item in .set.units[i].diagnostics.items where item.severity == .Error
            {
                if .options.command != .Test or not .expected[i].awaits(ref .set.files[i], item)
                {
                    // The sources had no such error the first time.
                    .writer.error("cmd_err_native_artifact_refused", Format.toString("cannot build the program: %", item.message))
                    return false
                }
            }
        }

        for ref item in .imports
        {
            for ref messages in item.messages where messages.hasErrors()
            {
                .writer.error("cmd_err_native_artifact_refused", Format.toString("cannot build the program: %", messages.items[0].message))
                return false
            }
        }

        if not program.addedError.isEmpty()
        {
            .writer.error("cmd_err_native_artifact_refused", Format.toString("cannot build the program: %", program.addedError))
            return false
        }

        keepWholeTests(program)
        return true
    }

    // Reads the icon of the program, and returns false after an error. Its path starts at the directory of the module.
    private mtd readIcon(icon: *Array!{u8}, name: string)->bool
    {
        if not name.count
        {
            return true
        }

        let path  = absolutePath(absolutePath(.options.directory, .home), name)
        let shown = displayPath(.options.directory, path)
        deref icon = catch File.readAllBytes(path)
        {
            .writer.error("cmd_err_link_resource_read_failed", Format.toString("cannot read resource '%': %", shown, File.exists(path) ? "the system refuses it" : "path does not exist"))
            return false
        }

        let fault = Pe.faultOfIcon(icon.toSlice())
        if fault.count
        {
            .writer.error("cmd_err_link_resource_invalid", Format.toString("cannot use resource '%': %", shown, fault))
            return false
        }

        return true
    }

    // Returns the directory of a file. In a workspace, each kind of file of a module has its own.
    private mtd const directoryOf(artifact: Artifact)->String
    {
        const Kinds = ["executable", "shared-library", "object", "static-library", "export", "test", "executable"]
        if .options.workspace.isEmpty() or .options.outputDirectory.length or .home.isEmpty()
        {
            return outputDirectoryOf(.options)
        }

        return Path.combine(absolutePath(.options.directory, .options.workspace),
                            ".output",
                            Path.fileName(.home.toString()),
                            Kinds[cast(u64, artifact)],
                            String.join(configurationName(.options.configuration), .options.hasDebugInfo ? "-debug" : ""),
                            "x86_64")
    }

    // Writes the file that [[Compiler.Driver.SourceProgram.make]] left, and returns its path.
    private mtd writeMade(artifact: Artifact)->String
    {
        .making.start()
        let file  = .fileNameOf(artifact)
        let path  = Path.combine(.directoryOf(artifact), file)
        let bytes = #move .made
        let extra = #move .madeLibrary
        let debug = #move .madeDebug
        .written.add(path)
        for extension, i in [".lib", ".pdb"] where (i ? debug.count : extra.count) != 0
        {
            .written.add(Path.combine(.directoryOf(artifact), String.join(.name, extension)))
        }

        if not writeProgram(path, bytes.toSlice(), artifact != .Object and artifact != .StaticLibrary) or
           not writeBeside(path, ".lib", extra.toSlice()) or
           not writeBeside(path, ".pdb", debug.toSlice())
        {
            .writer.error("cmd_err_link_artifact_write_failed", Format.toString("cannot write '%': the system refuses it", displayPath(.options.directory, path)))
            return {}
        }

        if artifact != .Object and
           artifact != .StaticLibrary and
           not .copyLibraries(.directoryOf(artifact))
        {
            return {}
        }

        .stage("build", [countText(.madeCount, "function").toString(), file.toString()], .making.elapsedMicroseconds(), .writer.errorCount)
        .writer.write(.checks)
        return path
    }

    // Lists the functions of the program that its sources declare public.
    private mtd collectExports()->Array!{String}
    {
        var result: #returntype
        let prefix = .space.length ? String.join(.space, ".") : String{}
        for ref source in .sources where source.module == .imports.count
        {
            let tree = ref source.syntax.tree
            var isPublic: bool
            for directive in tree.listOf(tree.root, cast(u32, Slot.File.Globals)) where tree.kindOf(directive) == .CompilerGlobal
            {
                isPublic = isPublic or tree.slot(directive, cast(u32, Slot.CompilerGlobal.Mode)) == cast(u32, GlobalMode.Public)
            }

            .collectExports(ref result, source, tree.listOf(tree.root, cast(u32, Slot.File.Children)), prefix, isPublic)
        }

        return result
    }

    private mtd collectExports(result: *Array!{String}, source: *const LoweringSource, nodes: [..] const NodeId, prefix: string, isPublic: bool)
    {
        let tree   = ref source.syntax.tree
        let tokens = ref source.syntax.tokens
        for node in nodes where node != 0
        {
            switch tree.kindOf(node)
            {
            case .TopLevelBlock:
                .collectExports(result, source, tree.listOf(node, cast(u32, Slot.TopLevelBlock.Children)), prefix, isPublic)

            case .NamespaceDecl:
                var inner = String.from(prefix)
                for token in tree.listOf(node, cast(u32, Slot.NamespaceDecl.Name))
                {
                    inner.appendFormat("%.", source.file.slice(tokens.items[token].start, tokens.lengthOf(token)))
                }

                .collectExports(result, source, tree.listOf(node, cast(u32, Slot.NamespaceDecl.Children)), inner, isPublic)

            case .AccessModifier:
                let isMarked = tokens.items[tree.node(node).token].kind == .KwdPublic
                .collectExports(result, source, [tree.slot(node, cast(u32, Slot.AccessModifier.What))], prefix, isMarked)

            case .AttributeList:
                .collectExports(result, source, [tree.slot(node, cast(u32, Slot.AttributeList.Body))], prefix, isPublic)

            // The program only has the functions of the branch that it takes.
            case .CompilerIf:
                let branches = [tree.slot(node, cast(u32, Slot.CompilerIf.Then)), tree.slot(node, cast(u32, Slot.CompilerIf.Else))]
                .collectExports(result, source, branches, prefix, isPublic)

            case .CompilerSwitch:
                .collectExports(result, source, tree.listOf(node, cast(u32, Slot.CompilerSwitch.Cases)), prefix, isPublic)

            case .CompilerSwitchCase:
                .collectExports(result, source, [tree.slot(node, cast(u32, Slot.CompilerSwitchCase.Body))], prefix, isPublic)

            case .FunctionDecl:
                if isPublic
                {
                    let token = tree.slot(node, cast(u32, Slot.FunctionDecl.Name))
                    let name  = String.join(prefix, source.file.slice(tokens.items[token].start, tokens.lengthOf(token)))
                    .addExport(result, name)
                }

            default:
                break
            }
        }
    }

    // Adds a function if the program has it: a generic one, or one for another system, has no code.
    private mtd addExport(result: *Array!{String}, name: string)
    {
        for ref function in .lowered.module.functions where function.name == name
        {
            result.add(function.name)
            return
        }
    }
}

// Returns the directory where the tests that this process runs write their files.
//
// Outside a sandbox, it is the one that the library picks itself.
private func sandboxOfTests()->String
{
    return Path.combine(Env.getSpecialDirectory(.Temp).toString(), "swag-sandbox", Format.toString("run-%", Env.Process.currentProcessId()).toString())
}

// Returns some numbers with a comma between them.
private func numbersText(numbers: [..] const u64)->String
{
    var result: #returntype
    for number, i in numbers
    {
        result.append(i ? "," : "")
        result.append(Format.toString("%", number))
    }

    return result
}

// Encodes one location and one component description for each varying in the compiler record.
private func varyingText(varyings: [..] const SpirvVarying)->String
{
    var numbers: Array!{u64}
    for varying in varyings
    {
        numbers.add(cast(u64, varying.location) | (cast(u64, varying.arrayLength) << 32))
        numbers.add(cast(u64, varying.width) | (cast(u64, varying.lanes) << 8) |
                    (cast(u64, varying.kind) << 16) | (cast(u64, varying.role) << 24))
    }

    return numbersText(numbers.toSlice())
}

// Removes the directory of the tests. Returns whether nothing is left.
private func removeSandbox(path: string)->bool
{
    if Directory.exists(path)
    {
        discard catch Directory.delete(path, recurse: true)
    }

    return not Directory.exists(path)
}

// Returns the directory where the options ask for the files.
func outputDirectoryOf(options: *const Options)->String
{
    return absolutePath(options.directory, options.outputDirectory.length ? options.outputDirectory : ".output")
}

// Writes the bytes of a program, which the system can start when `isProgram` is set.
//
// The file that was there is deleted first: a process that still runs it keeps its own copy.
func writeProgram(path: string, bytes: [..] const u8, isProgram: bool)->bool
{
    let directory = Path.directoryName(path) orelse "."
    if not Directory.exists(directory)
    {
        catch Directory.create(directory, recurse: true)
        {
            return false
        }
    }

    if File.exists(path)
    {
        catch File.delete(path)
        {
            return false
        }
    }

    catch File.writeAllBytes(path, bytes)
    {
        return false
    }

    #static if #os == Swag.TargetOs.Linux
    {
        const ReadAndRun = 0x1ED_u32
        if isProgram
        {
            var name = String.from(path)
            name.append(0_u8)
            return chmod(name.storage(), ReadAndRun) == 0
        }
    }
    else
    {
        discard isProgram     // Its name tells it
    }

    return true
}

// Returns the order in which the functions of a program run.
private func entryOrder(isTest: bool)->[6] EntryKind => [.Need, .Run, .Init, isTest ? .Test : .Main, .Drop, .Stop]

// Writes what goes with a program, under the same name with another extension, unless there is nothing.
private func writeBeside(path, extension: string, bytes: [..] const u8)->bool
{
    if bytes.count == 0
    {
        return true
    }

    let name = String.join(Path.fileNameWithoutExtension(path) orelse "", extension)
    return writeProgram(Path.combine(Path.directoryName(path) orelse "", name), bytes, false)
}

// Locates a position of a program in one of its sources.
struct ProgramPlace
{
    source: maybe *const LoweringSource = null
    start:  u32     // Byte offset in the source
    length: u32     // Length of the token there
}

// Returns the source that holds a position, as `lowerSources` numbers them.
func placeOf(sources: [..] const LoweringSource, position: u32)->ProgramPlace
{
    var first = 0_u32
    for ref source in sources where position != NoValue
    {
        let next = first + cast(u32, source.file.count()) + 1
        if position < next
        {
            let start  = position - first
            let tokens = ref source.syntax.tokens
            for token, i in tokens.items where token.start == start
            {
                return {source, start, tokens.lengthOf(cast(u32, i))}
            }

            return {source, start, 0}
        }

        first = next
    }

    return {}
}

// Returns the place of what stopped a program: the one that a panic names, or the instruction that ran.
func placeOfStop(sources: [..] const LoweringSource, stop: *const ProgramStop)->ProgramPlace
    where result from sources
{
    var first = 0_u32
    for ref source in sources where not stop.file.isEmpty()
    {
        if source.file.path == stop.file
        {
            return placeOf(sources, first + (cast #unconst (*SourceFile, source.file)).offsetOf(stop.line, stop.column))
        }

        first += cast(u32, source.file.count()) + 1
    }

    return placeOf(sources, stop.position)
}

// Counts reported by a native test executable.
private struct TestTally
{
    executed, failed: u32
    isWritten:        bool     // Whether the output contains a tally.
}

// Reads the final tally, or the latest completed test if the program timed out.
private func tallyOf(output: string, includeProgress = false)->TestTally
{
    const Markers: [3] string = ["[swag.test] executed=", "[swag.test] event=pass executed=", "[swag.test] event=fail executed="]
    const Middle = " failed="

    var bytes = cast([..] const u8, output)
    if includeProgress
    {
        // A killed process may leave a partially printed event at the end of its output.
        let lineEnd = Utf8.lastIndexOf(bytes, "\n")
        if lineEnd == Swag.U64.Max
        {
            return {}
        }

        bytes = bytes[until lineEnd]
    }

    var at = Swag.U64.Max
    var markerBytes: u64
    for marker in Markers[until includeProgress ? Markers.count : 1]
    {
        let found = Utf8.lastIndexOf(bytes, marker)
        if found != Swag.U64.Max and (at == Swag.U64.Max or found > at)
        {
            at          = found
            markerBytes = marker.count
        }
    }

    if at == Swag.U64.Max
    {
        return {}
    }

    var values: [2] u32
    var place = at + markerBytes
    for i in values.count
    {
        let first = place
        while place < bytes.count and bytes[place] >= '0'_u8 and bytes[place] <= '9'_u8
        {
            values[i] = values[i] * #wrap 10 + #wrap cast(u32, bytes[place] - '0'_u8)
            place     += 1
        }

        if place == first or (i == 0 and not Utf8.startsWith(bytes[place to], Middle))
        {
            return {}
        }

        place += i == 0 ? Middle.count : 0
    }

    return values[1] <= values[0] ? {values[0], values[1], true} : {}
}

// Returns the counts of a line about tests.
func testText(passed, refused: u32)->String
{
    if not passed and not refused
    {
        return "0 tests"
    }

    return refused ? Format.toString("% passed, % did not pass", passed, refused) : Format.toString("% passed", passed)
}

// Returns the checks of a configuration.
func safetyOf(configuration: BuildConfiguration, isTest: bool)->SafetyOptions
{
    let isChecked = configuration != .Release
    return {isChecked, isChecked, isChecked, isChecked, isChecked or isTest, isChecked, isChecked}
}

// Tells whether a program without a setup rounds a product and a sum once. A setup decides for its module.
func contractsFloats(configuration: BuildConfiguration)->bool => configuration != .DevMode

// Tells why a program stopped, where it did.
func reportStop(writer: *RecordWriter, directory: string, sources: [..] const LoweringSource, stop: ProgramStop)
{
    let id    = stop.id.name()
    let place = placeOfStop(sources, ref stop)
    if not place.source
    {
        writer.error(id, stop.message)
        return
    }

    // An assertion without a text of its own shows its condition.
    var text, message: String
    message = stop.message
    if stop.id == .SemaErrAssertFailed and stop.position != NoValue
    {
        for ref token, i in place.source.syntax.tokens.items where token.start == place.start
        {
            message.append(Semantic.textAfterColon(Semantic.conditionOf(place.source.file, ref place.source.syntax.tokens, cast(u32, i))))
            break
        }
    }

    let file = cast #unconst (*SourceFile, place.source.file)
    appendError(ref text, directory, file, place.start, place.length, id, message)
    writer.errorCount += 1
    writer.write(text)
}
