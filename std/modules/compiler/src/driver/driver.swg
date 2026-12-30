#global public
#global namespace Driver

using Core

// Holds the results that a driver gives to the process that called it.
namespace ExitCode
{
    const Success      = 0_s32     // Everything was accepted
    const CommandLine  = 1_s32     // The arguments or the files are wrong, and nothing was compiled
    const CommandError = 4_s32     // `new` or `fix` could not do what it was asked
    const CompileError = 5_s32     // A source has an error, or a program did not end as it should
}

// Runs a command on the sources that the options select, and returns an [[Compiler.Driver.ExitCode]].
//
// It writes the records of `swc` with `writer` and prints nothing itself. The records are the same whatever
// the number of threads, the durations aside.
//
// ```swag
// var writer = Driver.RecordWriter{output: func||(text: string) { Console.print(text) }}
// var options: Driver.Options
// options.directory = try Directory.currentPath()
// if Driver.parseArguments(arguments, ref options, ref writer)
// {
//     Env.exit(Driver.run(ref options, ref writer))
// }
// ```
func run(options: *const Options, writer: *RecordWriter)->s32
{
    var watch: Time.Stopwatch
    watch.start()
    writer.root         = options.directory
    writer.isSilent     = options.isSilent
    writer.hasDurations = options.hasDurations

    if not checkOptions(options, writer)
    {
        return ExitCode.CommandLine
    }

    var session = Session{options, writer}
    let exit    = session.run()
    if exit != ExitCode.CommandLine and options.command != .Info
    {
        let outcome  = exit != ExitCode.Success ? Outcome.Error : writer.warningCount ? Outcome.Warning : Outcome.Ok
        let name     = commandName(options.command)
        let title    = Format.toString("% %", name, scopeName(options))
        let errors   = writer.errorCount ? countText(writer.errorCount, "error") : String{}
        let warnings = writer.warningCount ? countText(writer.warningCount, "warning") : String{}
        let hasCode  = options.command != .Syntax and
                       options.command != .Audit and
                       options.command != .Sema and
                       options.command != .Format and
                       options.command != .Clean and
                       options.command != .Doc and
                       options.command != .New and
                       options.command != .Fix
        let shownOptions = hasCode ? configurationName(options.configuration) : ""
        writer.stage("command", outcome, [title.toString(), shownOptions, errors.toString(), warnings.toString()], watch.elapsedMicroseconds())
    }

    return exit
}

// Reports that the filters of the command leave no test to run.
func reportNoTest(writer: *RecordWriter)
{
    writer.error("cmd_err_test_filter_no_match",
                 "no '#test' function ran with the active test filters",
                 help: "check '--test-tag' and '--test-file', or run without it")
}

// Returns what a command works on, as its last line names it.
private func scopeName(options: *const Options)->String
{
    if options.command == .New and options.workspace.isEmpty()
    {
        return options.project == .Script ? scriptName(options) : options.projectName
    }

    if options.workspace.length
    {
        let name = String.from(Path.fileName(absolutePath(options.directory, options.workspace)))
        return options.workspaceModule.length ? Format.toString("% [%]", name, options.workspaceModule) : name
    }

    if options.module.length
    {
        return Path.fileName(absolutePath(options.directory, options.module))
    }

    if options.directories.count
    {
        return options.directories.count == 1 ? options.directories[0] : Format.toString("% locations", options.directories.count)
    }

    if options.script.length
    {
        return options.script
    }

    if options.files.count
    {
        return options.files.count == 1 ? displayPath(options.directory, absolutePath(options.directory, options.files[0])) : Format.toString("% files", options.files.count)
    }

    return "sources"
}

internal
{
    // Reports that the options leave nothing to read.
    func reportNoInput(writer: *RecordWriter)
    {
        writer.error("cmd_err_no_input", "no source input was selected", "", "check the input paths and any file filter")
    }

    // Returns the name of the file that sources given one by one or by directory make, `first` being one of them.
    func nameOfSources(options: *const Options, first: string)->String
    {
        let source = options.directories.isEmpty() ? first : options.directories[0].toString()
        return Path.fileNameWithoutExtension(absolutePath(options.directory, source)) orelse ""
    }
}

private struct Session
{
    options: *const Options
    writer:  *RecordWriter
}

private impl Session
{
    mtd run()->s32
    {
        if .options.showsLayout
        {
            return showLayout(.options, .writer)
        }

        if .options.showsOptions
        {
            return Description{.options, .writer}.showOptions()
        }

        // The other commands have a count of their own to show.
        if .options.isDryRun and
           .options.command != .Format and
           .options.command != .Clean and
           .options.command != .Fix
        {
            return Description{.options, .writer}.showPlan()
        }

        switch .options.command
        {
        case .Clean: return Cleaner{.options, .writer}.run()
        case .New:   return ProjectMaker{.options, .writer}.run()
        case .Fix:   return .options.writesClauses ? ClauseWriter{.options, .writer}.run() : Fixer{.options, .writer}.run()
        case .Info:  return Information{.options, .writer}.run()
        default:     break
        }

        if .options.module.length or .options.workspace.length
        {
            return .runModules()
        }

        if .options.command == .Doc
        {
            .writer.error("cmd_err_invalid_cmd_arg", "command 'doc' needs the option '--module' or '--workspace'")
            return ExitCode.CommandLine
        }

        if .options.script.length
        {
            return .runScript()
        }

        let paths = collectPaths(.options, .writer)
        if not .writer.errorCount and paths.isEmpty()
        {
            reportNoInput(.writer)
        }

        if .writer.errorCount
        {
            return ExitCode.CommandLine
        }

        var name = .options.artifactName
        if name.isEmpty()
        {
            name = nameOfSources(.options, paths[0])
        }

        let artifact = .options.artifact == .Default ? Artifact.Executable : .options.artifact
        var record: BuildRecord
        var program  = SourceProgram{options: .options, writer: .writer, name: name, artifact: artifact, space: .options.moduleNamespace.length ? .options.moduleNamespace : spaceNamed(name)}
        var set:    ModuleSet
        var imported = ImportedSources{.options, ref set}
        if not isReadOnly(.options.command) and (.options.importModules.count or .options.importFiles.count)
        {
            if not set.loadInterfaces(.options, .writer)
            {
                return ExitCode.CompileError
            }
        }

        if .reportKept(ref program, ref record, ref set)
        {
            return ExitCode.Success
        }

        if not set.modules.isEmpty()
        {
            program.imports = imported.importsOf(0, .writer)
        }

        .runSources(ref program, paths.toSlice(), artifact)
        return .writer.errorCount ? ExitCode.CompileError : ExitCode.Success
    }

    // Runs the command on a script, with the modules that it imports.
    mtd runScript()->s32
    {
        let path = absolutePath(.options.directory, .options.script)
        if not File.exists(path)
        {
            .writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': path does not exist", .options.script))
            return ExitCode.CommandLine
        }

        // Without the lines of the stages, a run shows only what the script writes.
        let isKept = .options.command == .Run and
                     .options.isSilent and
                     (.options.engines.isEmpty() or .options.engines.count == 1 and .options.engines[0] == .Jit)
        var cache: ScriptCache
        if isKept
        {
            cache.open(.options, path)
            var image: ScriptImage
            if not .options.isRebuild and cache.load(ref image)
            {
                var kept = SourceProgram{options: .options, writer: .writer}
                kept.runImage(ref image, path)
                return .writer.errorCount ? ExitCode.CompileError : ExitCode.Success
            }
        }

        var set: ModuleSet
        if not set.load(.options, .writer)
        {
            return ExitCode.CompileError
        }

        if cache.isOpen()
        {
            cache.watchModules(ref set)
        }

        var imported = ImportedSources{.options, ref set}
        if .options.cacheDirectory.length and .options.compiler.length
        {
            imported.cache  = Path.combine(.options.cacheDirectory, "modules")
            imported.script = ref cache
        }

        let name     = .options.artifactName.length ? .options.artifactName : set.modules[0].name
        let artifact = .options.artifact == .Default ? Artifact.Executable : .options.artifact
        var record: BuildRecord
        var program  = SourceProgram{options: .options, writer: .writer, name: name, artifact: artifact}
        if .reportKept(ref program, ref record, ref set)
        {
            return ExitCode.Success
        }

        program.imports = imported.importsOf(0, .writer)
        program.cache   = cache.isOpen() ? ref cache : null
        var paths = set.modules[0].loaded
        paths.insertAt(0, path)
        program.loaded = set.modules[0].loaded.toSlice()
        .runSources(ref program, paths.toSlice(), artifact)
        return .writer.errorCount ? ExitCode.CompileError : ExitCode.Success
    }

    // Returns whether the file of a program is there already, and nothing that it comes from changed. Otherwise `record`
    // remembers the build of the program. No source must have been read yet, except to find the modules.
    mtd reportKept(program: *SourceProgram, record: *BuildRecord, set: *const ModuleSet)->bool
    {
        if .options.command != .Build
        {
            return false
        }

        var watch: Time.Stopwatch
        watch.start()
        var inputs = BuildInputs{options: .options, set: set}
        record.open(.options, inputs.keyOf(0), program.outputPath(), .writer)
        program.record = record
        if .options.isRebuild or .options.showsCode() or not record.isCurrent()
        {
            return false
        }

        program.reportKept(watch.elapsedMicroseconds())
        return true
    }

    // Runs the command on sources that make one program.
    mtd runSources(program: *SourceProgram, paths: [..] const String, artifact: Artifact)
    {
        switch .options.command
        {
        case .Suite:
            discard runSuite(.options, paths, .writer)

        case .Format:
            formatSources(.options, paths, .writer)

        default:
            program.artifact = artifact
            program.compile(paths)
        }
    }

    // Runs the command on each module, after those that it imports.
    mtd runModules()->s32
    {
        var watch: Time.Stopwatch
        watch.start()
        var set: ModuleSet
        if not set.load(.options, .writer)
        {
            if .options.workspace.length
            {
                .writer.stage("workspace", .Error, [scopeName(.options).toString()], watch.elapsedMicroseconds())
            }

            return ExitCode.CompileError
        }

        var passed = 0_u32
        var done   = 0_u64
        if .options.command == .Doc
        {
            done = DocumentationWriter{.options, .writer, ref set, ImportedSources{.options, ref set, isShared: true}}.run()
        }
        else
        {
            let isSingle = isReadOnly(.options.command)
            let threads  = .options.workers ? cast(u64, .options.workers) : Hardware.processorCount()
            var queue    = ModuleQueue{.options, .writer, ref set, ImportedSources{.options, ref set}, {options: .options, set: ref set}, isSingle ? 1 : threads}
            queue.run()
            passed = queue.passed
            done   = queue.done
        }

        if .options.workspace.length
        {
            if .options.command == .Test and
               .options.needsTests() and
               passed == 0 and
               .writer.errorCount == 0
            {
                reportNoTest(.writer)
            }

            let title   = scopeName(.options)
            let modules = countText(set.order.count, "module")
            let shown   = done == set.order.count ? modules : Format.toString("%/%", done, modules)
            let tests   = passed ? Format.toString(.options.stage == .Check ? "% checked" : "% passed", passed) : String{}
            .writer.stage("workspace", .writer.errorCount ? .Error : .writer.warningCount ? .Warning : .Ok, [title.toString(), shown.toString(), tests.toString()], watch.elapsedMicroseconds())
        }

        return .writer.errorCount ? ExitCode.CompileError : ExitCode.Success
    }
}

// Runs the command on the modules of a set in order.
//
// Several threads prepare the next modules, each one with its own program, and keep what they report. The
// thread that asked takes them in order to report it, write the files and run the programs, so that nothing
// depends on the number of threads.
#[Swag.NoCopy]
private struct ModuleQueue
{
    options:  *const Options
    writer:   *RecordWriter
    set:      *const ModuleSet
    imported: ImportedSources
    inputs:   BuildInputs
    threads:  u64     // Number of modules prepared at once
    finished: u64     // Number of modules that are finished
    passed:   u32     // Tests that passed, or test bodies checked
    done:     u64     // Number of modules without an error
}

private impl ModuleQueue
{
    // Runs every module, or stops after the first one with an error.
    mtd run()
    {
        if .threads > 1 and .set.order.count > 1
        {
            .imported.isShared = true
            .runFrom(0, null)
            return
        }

        for index in .set.order where not .isStopped()
        {
            var run = ModuleRun{options: deref .options, setup: ref .set.modules[index], writer: deref .writer, program: SourceProgram{options: .options, writer: .writer}}
            run.open(ref .imported, ref .inputs, index, .writer)
            run.program.isAlone = .set.order.count == 1
            run.prepare()
            .finish(ref run)
        }
    }

    // Runs the modules from `first` on, after `last`, which is the one before. Each one is in its own frame of
    // the stack. As it keeps its memory until its turn, the next ones only start when the first ones are
    // finished.
    mtd runFrom(first: u64, last: maybe *ModuleRun)
    {
        while .finished < first and not .isStopped()
        {
            var run = unwrap last
            for _ in first - 1 - .finished
            {
                run = unwrap run.previous
            }

            // One that is ready can show an error, which leaves the next ones out.
            let mustWait = first == .set.order.count or first - .finished >= .threads
            if not mustWait and not run.task.isDone()
            {
                break
            }

            run.task.wait()
            .finish(run)
            .finished += 1
        }

        if first == .set.order.count or .isStopped()
        {
            return
        }

        let index = .set.order[first]
        var run   = ModuleRun{options: deref .options, setup: ref .set.modules[index], writer: deref .writer, program: SourceProgram{options: .options, writer: .writer}}
        run.previous = last
        run.open(ref .imported, ref .inputs, index, null)
        run.start()

        // One that nothing asks for any more stops as soon as it can.
        defer
        {
            run.task.cancel()
            run.task.wait()
        }

        .runFrom(first + 1, ref run)
    }

    mtd finish(run: *ModuleRun)
    {
        let errors = .writer.errorCount
        run.finish(.writer)
        .passed += run.program.passed
        .done   += .writer.errorCount == errors ? 1 : 0
    }

    // What needs a wrong module would repeat its errors.
    mtd isStopped()->bool => .writer.errorCount != 0 and not isReadOnly(.options.command)
}

// Runs the command on one module. Its address must not change once it is open.
//
// A module that is only there because another one needs it is checked. So is one that is no program for `run`.
#[Swag.NoCopy]
private struct ModuleRun
{
    options:   Options
    setup:     *const ModuleSetup
    writer:    RecordWriter
    program:   SourceProgram
    record:    BuildRecord
    isKept:    bool     // Its files are there already, and nothing that they come from changed
    output:    maybe *RecordWriter     // Receives what it reports, or nothing to keep it in `held`
    held:      String
    errors:    u32     // Number of errors and warnings reported before it
    warnings:  u32
    fileCount: u64
    watch:     Time.Stopwatch
    task:      Swag.Task!{void}
    previous:  maybe *ModuleRun     // The module before it in the order
}

private impl ModuleRun
{
    // Finds what the module needs, which reads sources that other modules can need too. What it reports goes to
    // `output`, or waits for [[Compiler.Driver.ModuleRun.finish]] without it.
    mtd open(imported: *ImportedSources, inputs: *BuildInputs, index: u32, output: maybe *RecordWriter)
    {
        .watch.start()
        defer .watch.stop()
        let run     = me
        let setup   = .setup
        let command = .options.command
        .errors          = .writer.errorCount
        .warnings        = .writer.warningCount
        .output          = output
        .writer.output   = func|run|(text: string) { run.write(text) }
        .program.options = ref .options
        .program.writer  = ref .writer
        .program.space   = setup.space
        .program.config  = ref setup.config
        .program.home    = setup.directory
        .program.loaded  = setup.loaded.toSlice()
        if .options.workspace.length
        {
            let isAsked = .options.workspaceModule.isEmpty() or .options.workspaceModule == setup.name
            let isRun   = command == .Run and (not isAsked or setup.artifact != .Executable)
            if isRun or command == .Test and not isAsked
            {
                .options.command = .Sema
            }
        }

        .program.name     = .options.artifactName.length ? .options.artifactName : (setup.config.name orelse "").count ? setup.config.name orelse "" : setup.name
        .program.artifact = .options.artifact != .Default ? .options.artifact : setup.artifact
        if command == .Build
        {
            .record.open(ref .options, inputs.keyOf(index), .program.outputPath(), ref .writer)
            .program.record = ref .record
            .isKept         = not .options.isRebuild and not .options.showsCode() and .record.isCurrent()
        }

        if not isReadOnly(command) and not .isKept
        {
            .program.held.open(ref .options, inputs, index)
            .program.imports = .program.held.isReady() ? .program.held.modules() : imported.importsOf(index, ref .writer)
        }
    }

    // Starts [[Compiler.Driver.ModuleRun.prepare]] on another thread.
    mtd start()
    {
        let run = me
        .task.submit(func|run|() { run.prepare() })
    }

    // Does all that other modules can do at the same time.
    mtd prepare()
    {
        .watch.start()
        defer .watch.stop()
        if .isKept
        {
            return
        }

        let setup = .setup
        let paths = setup.sources(ref .options, ref .writer)
        .fileCount = paths.count
        if .writer.errorCount != .errors or paths.isEmpty()
        {
            return
        }

        switch .options.command
        {
        case .Suite:  discard runSuite(ref .options, paths.toSlice(), ref .writer)
        case .Format: formatSources(ref .options, paths.toSlice(), ref .writer)
        default:      .program.prepare(paths.toSlice())
        }
    }

    // Reports what the module kept, then writes its file or runs it.
    mtd finish(writer: *RecordWriter)
    {
        .watch.start()
        .output = writer
        writer.write(.held)
        .program.finish()
        if .isKept
        {
            .program.reportKept(.watch.elapsedMicroseconds())
        }

        if .options.workspace.length
        {
            let files = .isKept ? String.from("up to date") : countText(.fileCount + .program.importedCount(), "file")
            let tests = .program.passed ? Format.toString(.options.stage == .Check ? "% checked" : "% passed", .program.passed) : String{}
            .writer.stage("module", .writer.errorCount != .errors ? .Error : .writer.warningCount != .warnings ? .Warning : .Ok, [.setup.name.toString(), files.toString(), tests.toString()], .watch.elapsedMicroseconds())
        }

        writer.errorCount   += .writer.errorCount - .errors
        writer.warningCount += .writer.warningCount - .warnings
        .program.release()
    }

    mtd write(text: string)
    {
        if let output = .output
        {
            output.write(text)
        }
        else
        {
            .held.append(text)
        }
    }
}
