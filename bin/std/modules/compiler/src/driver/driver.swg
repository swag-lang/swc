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
        let outcome      = exit != ExitCode.Success ? Outcome.Error : writer.warningCount ? Outcome.Warning : Outcome.Ok
        let name         = commandName(options.command)
        let title        = Format.toString("% %", name, scopeName(options))
        let errors       = writer.errorCount ? countText(writer.errorCount, "error") : String{}
        let hasCode      = options.command != .Syntax and options.command != .Sema and options.command != .Format
        let shownOptions = hasCode ? configurationName(options.configuration) : ""
        writer.stage("command", outcome, [title.toString(), shownOptions, errors.toString()], watch.elapsedMicroseconds())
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

        discard .runSources(paths.toSlice(), name, .options.artifact == .Default ? .Executable : .options.artifact)
        return .writer.errorCount ? ExitCode.CompileError : ExitCode.Success
    }

    // Runs the command on sources that make one program, and returns the number of tests that passed.
    mtd runSources(paths: [..] const String, name: string, artifact: Artifact)->u32
    {
        switch .options.command
        {
        case .Suite:
            discard runSuite(.options, paths, .writer)
            return 0

        case .Format:
            .format(paths)
            return 0

        default:
            break
        }

        var program = SourceProgram{options: .options, writer: .writer, name: name, artifact: artifact}
        program.compile(paths)
        return program.passed
    }

    // Runs the command on each module, after those that it imports.
    mtd runModules()->s32
    {
        var watch: Time.Stopwatch
        watch.start()
        var set: ModuleSet
        if not set.load(.options, .writer)
        {
            return ExitCode.CommandLine
        }

        var passed = 0_u32
        for index in set.order
        {
            passed += .runModule(ref set.modules[index])
        }

        if .options.workspace.length
        {
            let title   = scopeName(.options)
            let modules = countText(set.order.count, "module")
            let tests   = passed ? Format.toString("% passed", passed) : String{}
            .writer.stage("workspace", .writer.errorCount ? .Error : .Ok, [title.toString(), modules.toString(), tests.toString()], watch.elapsedMicroseconds())
        }

        return .writer.errorCount ? ExitCode.CompileError : ExitCode.Success
    }

    mtd runModule(setup: *ModuleSetup)->u32
    {
        var watch: Time.Stopwatch
        watch.start()
        let errors  = .writer.errorCount
        let paths   = setup.sources(.options, .writer)
        let isReady = isReadOnly(.options.command) or setup.checkImports(.options, .writer)
        var passed  = 0_u32
        if isReady and paths.count
        {
            let name = .options.artifactName.length ? .options.artifactName : setup.output.length ? setup.output : setup.name
            let kind = .options.artifact != .Default ? .options.artifact : setup.artifact == .Default ? Artifact.Object : setup.artifact
            passed = .runSources(paths.toSlice(), name, kind)
        }

        if .options.workspace.length
        {
            let files = countText(paths.count, "file")
            let tests = passed ? Format.toString("% passed", passed) : String{}
            .writer.stage("module", .writer.errorCount != errors ? .Error : .Ok, [setup.name.toString(), files.toString(), tests.toString()], watch.elapsedMicroseconds())
        }

        return passed
    }

    // Lists the sources whose layout changes.
    mtd format(paths: [..] const String)
    {
        var watch: Time.Stopwatch
        watch.start()

        var changes: Array!{String}
        changes.resize(paths.count)
        let root = .options.directory.toString()
        forEachIndex(paths.count, .options.workers, func|paths, ref changes, root|(index: u64)
        {
            let path = paths[index].toString()
            var file = catch SourceFile.fromFile(path)
            {
                changes[index].appendFormat("%: note: the file cannot be read\n", displayPath(root, path))
                return
            }

            var formatter: Formatting.Formatter
            let layout = Formatting.Options{}
            let text   = formatter.format(ref file, ref layout)
            if not text
            {
                changes[index].appendFormat("%: note: the source has a syntax error\n", displayPath(root, path))
            }
            else if text != file.text()
            {
                changes[index].appendFormat("%: note: the layout is not the canonical one\n", displayPath(root, path))
            }
        })

        var count = 0_u64
        for change in changes where change.length
        {
            count += 1
            .writer.write(deref change)
        }

        .writer.stage("format", .Ok, [countText(paths.count, "file").toString(), Format.toString("% to rewrite", count).toString()], watch.elapsedMicroseconds())
    }
}
