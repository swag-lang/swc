#global public
#global namespace Driver

using Core

// Names what the driver does with the sources.
enum Command: u8
{
    Syntax     // Lex and parse
    Sema       // Check, and stop before any code runs
    Run        // Run `#main`
    Test       // Run the `#test` functions, or compare the messages with the expected ones
    Build      // Write a file
    Format     // Compare the layout of the sources with the canonical one
    Suite      // Compile and run each source alone, and tell what became of it
    Doc        // Write the documentation pages
    Clean      // Remove what the other commands wrote
}

// Selects what executes a program.
enum Engine: u8
{
    Jit             // Machine code in the memory of the driver
    Interpreter     // The interpreter
    Native          // An executable file, started as another process
}

// Selects the layer after which `test` and `suite` stop.
enum Stage: u8
{
    Lex        // After the tokens
    Syntax     // After the tree
    Sema       // After the checks
    All        // After the program ran
}

// Selects the file that `build` writes.
enum Artifact: u8
{
    Executable        // A program that runs `#main`
    SharedLibrary     // A library that programs load
    Object            // A relocatable object, for a linker
    Test              // A program that runs the `#test` functions
    Default           // What the module asks for, or a program that runs `#main`
}

// Names a set of choices about the generated code.
enum BuildConfiguration: u8
{
    DevMode         // Checks, a quick optimization and debug information
    ReleaseSafe     // Checks and every optimization
    Release         // Every optimization, without checks
}

// Configures [[Compiler.Driver.run]].
//
// Paths are relative to `directory`, never to the current directory of the process.
struct Options
{
    public
    {
        command:         Command            // What to do
        files:           Array!{String}     // Sources
        directories:     Array!{String}     // Directories whose sources are all taken, with those of the directories inside
        fileFilters:     Array!{String}     // Keep the sources of `directories` and of a module whose path holds all these texts
        module:          String             // Directory of a module, or nothing
        workspace:       String             // Directory of a workspace, or nothing
        script:          String             // Source with its own imports, as `name.swgs`, or nothing
        arguments:       Array!{String}     // Arguments of the program
        workspaceModule: String             // Module of the workspace, with those that it imports from it; all of them when empty
        directory:       String             // Absolute directory that the other paths start from, also left out of the shown ones

        artifact:        Artifact         = .Default     // File that `build` writes
        artifactName:    String                          // Name of the file without its extension, or nothing for the name of the source or of the module
        moduleNamespace: String                          // Namespace that holds the declarations of the sources given one by one or by directory, or nothing for their name
        outputDirectory: String                          // Directory of the file, or nothing for `.output`
        configuration:   BuildConfiguration              // Choices about the generated code
        hasDebugInfo:    bool                            // Let a debugger show the lines and the variables, whatever the configuration
        engines:         Array!{Engine}                  // What executes the program, one after the other; when empty, the JIT, then a file for the tests of an executable
        testsInMemory:   bool             = true         // Run the tests with the JIT, without `engines`
        testsAsFile:     bool             = true         // Run the tests of an executable as a file, without `engines`
        hasOutput:       bool             = true         // Let `test` write files
        runTimeout:      u32              = 300          // Seconds that a file which runs tests or `smoke` can take
        frames:          u32              = 50           // Number of frames of `smoke`
        isSmoke:         bool                            // Run the program for a few frames only, away from the machine
        testFiles:       Array!{String}                  // Run the tests of the sources whose path holds one of these texts, or all
        testTags:        Array!{String}                  // Tags of the tests to run, or of those to leave out after `!`
        tags:            Array!{CompilerTag}             // Values that the sources read with `#hastag` and `#gettag`
        stage:           Stage            = .All         // Last layer of `test` and `suite`
        workers:         u32                             // Largest number of threads, or zero for one per processor
        formatStyle:     Formatting.Style = .Swag        // Layout of `format` before the `.swc-format` files change it
        root:            String                          // Absolute directory that holds `runtime` and `std`, or nothing
        cacheDirectory:  String                          // Absolute directory that keeps the code of scripts for their next run, or nothing
        compiler:        String                          // Path of the running program, whose change makes this code useless, or nothing
        os:              Swag.TargetOs    = #os          // System that the sources are read for, which must be the running one to run a program
        pageDirectory:   String                          // Directory of the documentation, or nothing for `.output/doc`
        styleSheet:      String                          // Path of the style sheet there, or nothing for the choice of each module
        hasPages:        bool             = true         // Write the documentation, and not only check that it can be made
        isDryRun:        bool                            // Do everything but write the sources, for `format`, or remove the files, for `clean`
        cleansCache:     bool                            // Remove the content of `cacheDirectory` too, for `clean`
        cacheDays:       u32                             // Only remove from there what has not been used for this number of days, or everything when zero
        isRebuild:       bool                            // Compile everything again, whatever `cacheDirectory` holds
        earlyStartSize:  u64              = 4000         // Functions from which a script runs before all of them are compiled
        isSilent:        bool                            // Leave out the lines of the stages
        hasDurations:    bool             = true         // End these lines with a duration
    }
}

impl Options
{
    // Returns whether an argument of the program can be a request for the sandbox of the library.
    internal mtd const asksSandbox()->bool
    {
        for ref argument in .arguments where Utf8.startsWith(argument.toString(), "swag.sandbox")
        {
            return true
        }

        return false
    }
}

private struct OptionSpec
{
    long:     string
    short:    string
    kind:     OptionKind
    choices:  string     // Accepted values of a choice, in the order of the enum
    commands: string     // Commands that accept it, nothing for all of them, or the one that does not after `!`
    help:     string
}

private enum OptionKind: u8
{
    File
    Directory
    FileFilter
    Module
    Workspace
    WorkspaceModule
    ArtifactKind
    ArtifactName
    ModuleNamespace
    BuildCfg
    Debug
    Arch
    OutDir
    WorkDir
    NumCores
    Engine
    TestFile
    TestTag
    Tag
    FormatStyle
    TargetOs
    PageDir
    StyleSheet
    PageOutput
    NoPageOutput
    DryRun
    Cache
    CacheDays
    Rebuild
    RebuildModule
    RunArg
    RunTimeout
    Frames
    TestJit
    NoTestJit
    TestNative
    NoTestNative
    Output
    NoOutput
    Silent
    LexOnly
    SyntaxOnly
    SemaOnly
}

private const CommandNames = ["syntax", "sema", "run", "test", "build", "format", "suite", "doc", "clean", "smoke"]

private const Commands: [10] Command = [.Syntax, .Sema, .Run, .Test, .Build, .Format, .Suite, .Doc, .Clean, .Run]

private const CommandHelps = [
    "Check source syntax without checking its meaning",
    "Check the meaning of the sources without running them",
    "Run the '#main' function of the sources",
    "Run the '#test' functions of the sources, or check their expected diagnostics",
    "Write an executable, a shared library, an object or a test executable",
    "Write the canonical layout of the sources back to their files",
    "Compile and run each source alone, and report it as passed, refused, rejected or wrong",
    "Write the documentation pages that the modules ask for, and the page of the runtime",
    "Remove the written files of a workspace or a module, and the kept code of the scripts",
    "Run the program as a file for a few frames, away from the machine, to check that it starts"]

private const Specs: [43] OptionSpec = [
    {"--directory",        "-d",  .Directory,       "",                                         "!clean",                             "Take every source of a directory and of the directories inside; repeat the option to add more"},
    {"--file",             "-f",  .File,            "",                                         "!clean",                             "Take one source; repeat the option to add more"},
    {"--file-filter",      "-ff", .FileFilter,      "",                                         "!clean",                             "Keep the sources of the directories whose path contains this text"},
    {"--module",           "-mf", .Module,          "",                                         "",                                   "Take the sources of this module directory: module.swg, src, and tests for the test command"},
    {"--workspace",        "-w",  .Workspace,       "",                                         "",                                   "Take the modules of this workspace directory, each one after those it imports"},
    {"--workspace-module", "-m",  .WorkspaceModule, "",                                         "",                                   "With --workspace, take this module and those that it imports from the workspace"},
    {"--artifact-kind",    "-ak", .ArtifactKind,    "executable, shared-library, object, test", "build, run, test",                   "Set the kind of file to write; the tests of an executable also run as a file"},
    {"--artifact-name",    "-n",  .ArtifactName,    "",                                         "build",                              "Set the name of the file, without its extension"},
    {"--module-namespace", "",    .ModuleNamespace, "",                                         "sema, test, build, run, suite",      "Set the name of the module of the sources, which holds their declarations"},
    {"--build-cfg",        "-bc", .BuildCfg,        "devmode, release-safe, release",           "!clean",                             "Set the checks and the optimizations of the generated code"},
    {"--debug",            "",    .Debug,           "",                                         "test, build, run, smoke, suite",     "Let a debugger show the lines and the variables of the written files, kept under '<config>-debug' directories"},
    {"--arch",             "-a",  .Arch,            "x86_64",                                   "!clean",                             "Set the processor that the program is made for"},
    {"--out-dir",          "-od", .OutDir,          "",                                         "build, run, test, suite, clean",     "Set the directory of the written files"},
    {"--work-dir",         "-wd", .WorkDir,         "",                                         "!clean",                             "Accepted for the tools: this compiler writes no intermediate file"},
    {"--num-cores",        "-j",  .NumCores,        "",                                         "!clean",                             "Set the largest number of threads; use 0 for one per processor"},
    {"--engine",           "-e",  .Engine,          "jit, interpreter, native",                 "run, test, suite",                   "Execute the program with this engine; repeat the option to use several"},
    {"--test-file",        "",    .TestFile,        "",                                         "test",                               "Run the tests of the sources whose path contains this text; repeat the option to accept more"},
    {"--test-tag",         "",    .TestTag,         "",                                         "test",                               "Select the tests by tag; repeat the option to include more tags, or write ! before a tag to exclude it"},
    {"--tag",              "",    .Tag,             "",                                         "sema, doc, test, build, run, suite", "Give a value to the sources, as Name, Name=value or Name:type=value; repeat the option to give more"},
    {"--style",            "",    .FormatStyle,     "preserve, swag",                           "format",                             "Set the layout that the .swc-format files change; preserve rewrites nothing"},
    {"--os",               "",    .TargetOs,        "windows, linux",                           "doc, sema, build",                   "Set the system that the program is made for, or that the documentation describes"},
    {"--doc-output-dir",   "",    .PageDir,         "",                                         "doc",                                "Write the documentation to this directory"},
    {"--css",              "",    .StyleSheet,      "",                                         "doc",                                "Set the path of the style sheet in the directory of the documentation"},
    {"--output-doc",       "",    .PageOutput,      "",                                         "doc",                                "Write the documentation, which is the default"},
    {"--no-output-doc",    "",    .NoPageOutput,    "",                                         "doc",                                "Make the documentation without writing it"},
    {"--dry-run",          "-dr", .DryRun,          "",                                         "format, clean",                      "Count the sources to rewrite, or the files to remove, and change nothing"},
    {"--cache",            "",    .Cache,           "",                                         "clean",                              "Remove the code that is kept for the next run of the scripts"},
    {"--cache-days",       "",    .CacheDays,       "",                                         "clean",                              "Restrict --cache to what no run has used for at least this many days"},
    {"--rebuild",          "",    .Rebuild,         "",                                         "sema, doc, test, build, run",        "Compile everything again, and replace the code that is kept for the scripts"},
    {"--rebuild-module",   "",    .RebuildModule,   "",                                         "sema, doc, test, build, run",        "Compile the module of --workspace-module again, which this compiler always does"},
    {"--run-timeout",      "",    .RunTimeout,      "",                                         "test, smoke",                        "Stop a program that runs as a file after this many seconds, and report it as failed; 300 by default"},
    {"--frames",           "",    .Frames,          "",                                         "smoke",                              "Stop the program after this many frames; 50 by default"},
    {"--test-jit",         "-tj", .TestJit,         "",                                         "test",                               "Run the tests in memory, which is the default"},
    {"--no-test-jit",      "",    .NoTestJit,       "",                                         "test",                               "Do not run the tests in memory"},
    {"--test-native",      "-tn", .TestNative,      "",                                         "test",                               "Run the tests of an executable as a file, which is the default"},
    {"--no-test-native",   "",    .NoTestNative,    "",                                         "test",                               "Do not run the tests as a file"},
    {"--output",           "",    .Output,          "",                                         "test",                               "Let the tests run as a file, which is the default"},
    {"--no-output",        "",    .NoOutput,        "",                                         "test",                               "Write no file, and run the tests in memory only"},
    {"--run-arg",          "",    .RunArg,          "",                                         "run, test",                          "Append one argument to those of the program; repeat the option to append more"},
    {"--silent",           "-s",  .Silent,          "",                                         "",                                   "Leave out the lines of the stages"},
    {"--lex-only",         "",    .LexOnly,         "",                                         "test, suite",                        "Stop after the lexer"},
    {"--syntax-only",      "",    .SyntaxOnly,      "",                                         "test, suite",                        "Stop after the parser"},
    {"--sema-only",        "",    .SemaOnly,        "",                                         "test, suite",                        "Stop after the semantic checks"}]

// Reads the arguments of a command line, without the name of the program.
//
// The first one is the command, and the options are those of `swc` where both have them. Without a command, the
// arguments are the options of `run`, then the path of a script and the arguments of this script.
//
// It returns false when it has reported an error, or shown the help that the arguments ask for: there is then
// nothing to run.
func parseArguments(arguments: [..] const string, options: *Options, writer: *RecordWriter)->bool
{
    let script = findScript(arguments)
    if script != Swag.U64.Max
    {
        options.command  = .Run
        options.script   = arguments[script]
        options.isSilent = true
        for argument in arguments[script + 1 until arguments.count]
        {
            options.arguments.add(argument)
        }

        var reader = ArgumentReader{arguments[until script], 0, options, writer, "run"}
        return reader.readAll()
    }

    let isHelp = arguments.count == 0 or arguments[0] == "help"
    if isHelp and arguments.count < 2
    {
        writeHelp(writer)
        return false
    }

    let name    = arguments[isHelp ? 1_u64 : 0]
    let command = Slice.findLinear(cast([..] const string, CommandNames), name)
    if command == Swag.U64.Max
    {
        writer.error("cmd_err_invalid_command", Format.toString("unknown command '%'", name), Format.toString("available commands are '%'", commandList()))
        return false
    }

    options.command = Commands[command]
    options.isSmoke = name == "smoke"
    if isHelp
    {
        writeCommandHelp(writer, command)
        return false
    }

    var reader = ArgumentReader{arguments, 1, options, writer, name}
    if not reader.readAll()
    {
        return false
    }

    if options.isSmoke
    {
        // The library stops the program and keeps it away from the machine.
        options.engines.clear()
        options.engines.add(.Native)
        options.arguments.add(Format.toString("swag.smoke=%", options.frames))
        options.arguments.add("swag.sandbox")
    }

    // Other commands can take a script too, with its imports.
    if options.files.count == 1 and
       options.directories.isEmpty() and
       not isReadOnly(options.command) and
       isScript(options.files[0].toString())
    {
        options.script = options.files[0]
    }

    return true
}

private func isScript(path: string)->bool => Path.hasExtension(path, ".swgs")

// Returns the index of the script that a command line without a command names, or `U64.Max`.
private func findScript(arguments: [..] const string)->u64
{
    if arguments.count == 0 or
       arguments[0] == "help" or
       Slice.contains(cast([..] const string, CommandNames), arguments[0])
    {
        return Swag.U64.Max
    }

    for argument, i in arguments
        where not Utf8.startsWith(cast([..] const u8, argument), "-") and isScript(argument)
    {
        return i
    }

    return Swag.U64.Max
}

private func commandList()->String
{
    var result: #returntype
    for name, i in CommandNames
    {
        result.append(i ? "|" : "")
        result.append(name)
    }

    return result
}

private struct ArgumentReader
{
    arguments: [..] const string
    next:      u64     // Index of the argument to read
    options:   *Options
    writer:    *RecordWriter
    command:   string
}

private impl ArgumentReader
{
    // Reads every option, and returns whether they are right.
    mtd readAll()->bool
    {
        while .next < .arguments.count
        {
            if not .read()
            {
                return false
            }
        }

        return true
    }

    // Reads one option with its value.
    mtd read()->bool
    {
        var argument = .arguments[.next]
        var value: maybe string
        .next += 1

        let equal = Utf8.indexOf(cast([..] const u8, argument), '=')
        if Utf8.startsWith(cast([..] const u8, argument), "--") and equal != Swag.U64.Max
        {
            value    = argument[equal + 1 until argument.count]
            argument = argument[until equal]
        }

        let found = findOption(argument)
        if not found
        {
            return .refuse("cmd_err_invalid_arg", "unknown command-line argument '%'", argument, "run 'help <command>' to list the options for the command")
        }

        let spec = found
        if not acceptsCommand(spec, .command)
        {
            .writer.error("cmd_err_invalid_cmd_arg", Format.toString("command '%' does not accept argument '%'", .command, argument), "", Format.toString("run 'help %' for options that apply to this command", .command))
            return false
        }

        switch spec.kind
        {
        case .PageOutput, .NoPageOutput, .DryRun, .Cache,
             .Rebuild, .RebuildModule, .Silent, .LexOnly, .SyntaxOnly,
             .SemaOnly, .TestJit, .NoTestJit, .TestNative, .NoTestNative,
             .Output, .NoOutput, .Debug:
            if value
            {
                return .refuse("cmd_err_unexpected_value", "argument '%' does not accept a value", argument)
            }

            .setFlag(spec.kind)
            return true

        default:

            // An argument of the program can be an option of its own.
            if not value and
               .next < .arguments.count and
               (spec.kind == .RunArg or
                not Utf8.startsWith(cast([..] const u8, .arguments[.next]), "-"))
            {
                value = .arguments[.next]
                .next += 1
            }

            if not value or not (value orelse "").count
            {
                return .refuse("cmd_err_missing_arg_val", "argument '%' is missing its value", argument, "supply its value after the option")
            }

            return .setValue(spec, argument, value orelse "")
        }
    }

    mtd setFlag(kind: OptionKind)
    {
        switch kind
        {
        case .PageOutput, .NoPageOutput: .options.hasPages = kind == .PageOutput
        case .DryRun:     .options.isDryRun = true
        case .Debug:      .options.hasDebugInfo = true
        case .Cache:      .options.cleansCache = true
        case .Rebuild, .RebuildModule:     .options.isRebuild = true
        case .TestJit, .NoTestJit:       .options.testsInMemory = kind == .TestJit
        case .TestNative, .NoTestNative: .options.testsAsFile = kind == .TestNative
        case .Output, .NoOutput:         .options.hasOutput = kind == .Output
        case .Silent:     .options.isSilent = true
        case .LexOnly:    .options.stage = .Lex
        case .SyntaxOnly: .options.stage = .Syntax
        case .SemaOnly:   .options.stage = .Sema
        default:          unreachable
        }
    }

    mtd setValue(spec: *const OptionSpec, argument, value: string)->bool
    {
        let options = .options
        switch spec.kind
        {
        case .File:
            options.files.add(value)

        case .Directory:
            options.directories.add(value)

        case .FileFilter:
            options.fileFilters.add(value)

        case .TestFile:
            options.testFiles.add(value)

        case .RunArg:
            options.arguments.add(value)

        case .TestTag:
            options.testTags.add(value)

        case .Tag:
            var tag: CompilerTag
            var id      = ""
            let message = readTag(value, ref tag, ref id)
            if message.length
            {
                .writer.error(id, message)
                return false
            }

            options.tags.add(tag)

        case .Module:
            options.module = value

        case .Workspace:
            options.workspace = value

        case .WorkspaceModule:
            options.workspaceModule = value

        case .ArtifactName:
            options.artifactName = value

        case .ModuleNamespace:
            options.moduleNamespace = value

        case .PageDir:
            options.pageDirectory = value

        case .StyleSheet:
            options.styleSheet = value

        case .OutDir:
            options.outputDirectory = value

        case .WorkDir:
            break

        case .NumCores, .CacheDays, .RunTimeout, .Frames:
            var count = 0_u64
            for c in value
            {
                if c < '0' or c > '9' or count > 100000
                {
                    .writer.error("cmd_err_invalid_int", Format.toString("argument '%' needs an integer value, found '%'", argument, value))
                    return false
                }

                count = count * 10 + (c - '0')
            }

            switch spec.kind
            {
            case .NumCores:   options.workers = cast(u32, Math.min(count, 1000))
            case .RunTimeout: options.runTimeout = cast(u32, count)
            case .Frames:     options.frames = cast(u32, count)
            default:          options.cacheDays = cast(u32, count)
            }

        case .ArtifactKind, .BuildCfg, .Arch, .Engine, .FormatStyle,
             .TargetOs:
            let choices = Tokenize.split(spec.choices, ','_u8)
            var index   = choices.count
            for choice, i in choices where Latin1.trim(choice) == value
            {
                index = i
            }

            if index == choices.count
            {
                var values = String.from(spec.choices)
                values.replace(", ", "|")
                .writer.error("cmd_err_invalid_enum", Format.toString("argument '%' does not accept value '%'", argument, value), Format.toString("'%' accepts one of '%'", spec.long, values))
                return false
            }

            const Artifacts:      [4] Artifact = [.Executable, .SharedLibrary, .Object, .Test]
            const Configurations: [3] BuildConfiguration = [.DevMode, .ReleaseSafe, .Release]
            const Engines:        [3] Engine   = [.Jit, .Interpreter, .Native]
            switch spec.kind
            {
            case .ArtifactKind: options.artifact = Artifacts[index]
            case .BuildCfg:     options.configuration = Configurations[index]
            case .TargetOs:     options.os = index ? .Linux : .Windows
            case .Arch:         break
            case .FormatStyle:  options.formatStyle = index ? .Swag : .Preserve
            default:            options.engines.add(Engines[index])
            }

        default:
            unreachable
        }

        return true
    }

    // Reports an error about one argument, named by the `%` of the message.
    mtd refuse(id, message, argument: string, help = "")->bool
    {
        .writer.error(id, Format.toString(message, argument), "", help)
        return false
    }
}

private func findOption(argument: string)->maybe *const OptionSpec
{
    for ref spec in Specs where spec.long == argument or spec.short.count and spec.short == argument
    {
        return spec
    }

    return null
}

private func acceptsCommand(spec: *const OptionSpec, command: string)->bool
{
    if not spec.commands.count
    {
        return true
    }

    if spec.commands[0] == '!'
    {
        return spec.commands[1 to ] != command
    }

    // `smoke` runs the program too.
    for name in Tokenize.split(spec.commands, ','_u8)
    {
        let known = Latin1.trim(name)
        if known == command or command == "smoke" and known == "run"
        {
            return true
        }
    }

    return false
}

private func writeHelp(writer: *RecordWriter)
{
    var text: String
    text.append("Compile Swag sources with the compiler written in Swag\n")
    text.append("Output is one plain ASCII record per line, as the output of swc\n")
    text.append("Usage:\n  <command> [options]\n  [options of run] <script.swgs> [arguments]\n  help <command>\nCommands:\n")
    for name, i in CommandNames
    {
        text.appendFormat("  %: %\n", name, CommandHelps[i])
    }

    writer.write(text)
}

private func writeCommandHelp(writer: *RecordWriter, command: u64)
{
    let name = CommandNames[command]
    var text: String
    text.appendFormat("Command:\n  %: %\nUsage:\n  %: [options]\nOptions:\n", name, CommandHelps[command], name)
    for ref spec in Specs where acceptsCommand(spec, name)
    {
        text.appendFormat("  %", spec.long)
        if spec.short.count
        {
            text.appendFormat(", %", spec.short)
        }

        text.appendFormat(": %\n", spec.help)
        if spec.choices.count
        {
            text.appendFormat("    choices: %\n", spec.choices)
        }
    }

    writer.write(text)
}

// Returns the name of a command, as the command line spells it.
internal func commandName(command: Command)->string
{
    for value, i in Commands where value == command
    {
        return CommandNames[i]
    }

    return ""
}

// Returns the name of a configuration, as the command line spells it.
internal func configurationName(configuration: BuildConfiguration)->string
{
    switch configuration
    {
    case .DevMode:     return "devmode"
    case .ReleaseSafe: return "release-safe"
    case .Release:     return "release"
    }
}
