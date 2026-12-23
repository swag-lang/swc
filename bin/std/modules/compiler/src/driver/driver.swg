#global public
#global namespace Driver

using Core

// Holds the results that a driver gives to the process that called it, with the values of `swc`.
namespace ExitCode
{
    const Success      = 0_s32     // Everything was accepted
    const CommandLine  = 1_s32     // The arguments or the files are wrong, and nothing was compiled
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

    var session = Session{options, writer}
    let exit    = session.run()
    if exit != ExitCode.CommandLine
    {
        let outcome  = exit != ExitCode.Success ? Outcome.Error : writer.warningCount ? Outcome.Warning : Outcome.Ok
        let name     = commandName(options.command)
        let title    = Format.toString("% %", name, scopeName(options))
        let errors   = writer.errorCount ? countText(writer.errorCount, "error") : String{}
        let warnings = writer.warningCount ? countText(writer.warningCount, "warning") : String{}
        let hasCode  = options.command != .Syntax and
                       options.command != .Sema and
                       options.command != .Format and
                       options.command != .Doc
        let shownOptions = hasCode ? configurationName(options.configuration) : ""
        writer.stage("command", outcome, [title.toString(), shownOptions, errors.toString(), warnings.toString()], watch.elapsedMicroseconds())
    }

    return exit
}

// Returns what a command works on, as its last line names it.
private func scopeName(options: *const Options)->String
{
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
        return options.files.count == 1 ? options.files[0] : Format.toString("% files", options.files.count)
    }

    return "sources"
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
            .writer.error("cmd_err_no_input", "no source input was selected", "", "check the input paths and any file filter")
        }

        if .writer.errorCount
        {
            return ExitCode.CommandLine
        }

        var name = .options.artifactName
        if name.isEmpty()
        {
            let source = .options.directories.isEmpty() ? paths[0] : .options.directories[0]
            name = Path.fileNameWithoutExtension(absolutePath(.options.directory, source))
        }

        var program = SourceProgram{options: .options, writer: .writer, name: name}
        .runSources(ref program, paths.toSlice(), .options.artifact == .Default ? .Executable : .options.artifact)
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
            if cache.load(ref image)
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

        var imported = ImportedSources{.options, .writer, ref set}
        if .options.cacheDirectory.length and .options.compiler.length
        {
            imported.cache  = Path.combine(.options.cacheDirectory, "modules")
            imported.script = ref cache
        }

        let name    = .options.artifactName.length ? .options.artifactName : set.modules[0].name
        var program = SourceProgram{options: .options, writer: .writer, name: name, imports: imported.importsOf(0)}
        program.cache = cache.isOpen() ? ref cache : null
        .runSources(ref program, [path], .options.artifact == .Default ? .Executable : .options.artifact)
        return .writer.errorCount ? ExitCode.CompileError : ExitCode.Success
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
            if not .options.workspace.length
            {
                return ExitCode.CommandLine
            }

            .writer.stage("workspace", .Error, [scopeName(.options).toString()], watch.elapsedMicroseconds())
            return ExitCode.CompileError
        }

        var passed = 0_u32
        var done   = 0_u64
        if .options.command == .Doc
        {
            done = DocumentationWriter{.options, .writer, ref set}.run()
        }

        var imported = ImportedSources{.options, .writer, ref set}
        for index in set.order where .options.command != .Doc
        {
            // What needs a wrong module would repeat its errors, and `swc` stops there too.
            if .writer.errorCount and not isReadOnly(.options.command)
            {
                break
            }

            let errors = .writer.errorCount
            passed += .runModule(ref set.modules[index], ref imported, index)
            done   += .writer.errorCount == errors ? 1 : 0
        }

        if .options.workspace.length
        {
            let title   = scopeName(.options)
            let modules = countText(set.order.count, "module")
            let shown   = done == set.order.count ? modules : Format.toString("%/%", done, modules)
            let tests   = passed ? Format.toString("% passed", passed) : String{}
            .writer.stage("workspace", .writer.errorCount ? .Error : .Ok, [title.toString(), shown.toString(), tests.toString()], watch.elapsedMicroseconds())
        }

        return .writer.errorCount ? ExitCode.CompileError : ExitCode.Success
    }

    // Compiles a module, then runs or tests it when the command asks for it.
    //
    // A module that is only there because another one needs it is checked. So is one that is no program for
    // `run`.
    mtd runModule(setup: *ModuleSetup, imported: *ImportedSources, index: u32)->u32
    {
        var watch: Time.Stopwatch
        watch.start()
        let errors  = .writer.errorCount
        var options = deref .options
        if options.workspace.length
        {
            let isAsked = options.workspaceModule.isEmpty() or options.workspaceModule == setup.name
            let isRun   = options.command == .Run and (not isAsked or setup.artifact != .Executable)
            if isRun or options.command == .Test and not isAsked
            {
                options.command = .Sema
            }
        }

        let paths   = setup.sources(ref options, .writer)
        var program = SourceProgram{options: ref options, writer: .writer, space: setup.space, guards: setup.guards, isUnguarded: setup.isUnguarded}
        if not isReadOnly(.options.command)
        {
            program.imports = imported.importsOf(index)
        }

        if .writer.errorCount == errors and paths.count
        {
            program.name = .options.artifactName.length ? .options.artifactName : setup.output.length ? setup.output : setup.name
            let kind = .options.artifact != .Default ? .options.artifact : setup.artifact == .Default ? Artifact.Object : setup.artifact
            .runSources(ref program, paths.toSlice(), kind)
        }

        if .options.workspace.length
        {
            let files = countText(paths.count + program.importedCount(), "file")
            let tests = program.passed ? Format.toString("% passed", program.passed) : String{}
            .writer.stage("module", .writer.errorCount != errors ? .Error : .Ok, [setup.name.toString(), files.toString(), tests.toString()], watch.elapsedMicroseconds())
        }

        return program.passed
    }
}
