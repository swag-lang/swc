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
    New        // Write the first sources of a script or of a module
    Fix        // Apply the changes that the output of an earlier command describes
    Info       // Show where the compiler finds and keeps its files
    Audit      // Count what the sources leave to trust
}

// Selects what `new` writes.
enum ProjectKind: u8
{
    Script     // One source that runs by itself
    Module     // A module that makes a program, in a workspace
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
    Check      // After every semantic and safety check
}

// Selects the file that `build` writes.
enum Artifact: u8
{
    Executable        // A program that runs `#main`
    SharedLibrary     // A library that programs load
    Object            // A relocatable object, for a linker
    StaticLibrary     // An archive with such an object
    Export            // Nothing: programs only use the sources of the module
    Test              // A program that runs the `#test` functions
    Default           // What the module asks for, or a program that runs `#main`
}

// Names a set of choices about the generated code.
enum BuildConfiguration: u8
{
    DevMode         // Checks, and a quick optimization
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
        moduleFile:      String             // Setup in this directory, used in place of its `module.swg` and with the sources of `files` and `directories` only, or nothing
        workspace:       String             // Directory of a workspace, or nothing
        script:          String             // Source with its own imports, as `name.swgs`, or nothing
        arguments:       Array!{String}     // Arguments of the program
        importModules:   Array!{String}     // Modules of the standard library to use through their interface
        importDirs:      Array!{String}     // Directories where the interface of an import is, in `<module>/<kind>/<configuration>/<processor>`
        importFiles:     Array!{String}     // Sources of interfaces to add to the program
        exportDirectory: String             // Where to write the interface of the module, or nothing
        workspaceModule: String             // Module of the workspace, with those that it imports from it; all of them when empty
        directory:       String             // Absolute directory that the other paths start from, also left out of the shown ones

        artifact:        Artifact         = .Default     // File that `build` writes
        artifactName:    String                          // Name of the file without its extension, or nothing for the name of the source or of the module
        moduleNamespace: String                          // Namespace that holds the declarations of the sources given one by one or by directory, or nothing for their name
        outputDirectory: String                          // Directory of the file, or nothing for `.output`
        workDirectory:   String                          // Directory that the setup of a module reads as `workDir`, or nothing; the compiler writes nothing there
        configuration:   BuildConfiguration = .ReleaseSafe // Choices about the generated code
        hasDebugInfo:    bool                            // Let a debugger show the lines and the variables, whatever the configuration
        hasLevel:        bool                            // Take `level` instead of the choice of the configuration and of the setup
        level:           OptimizationLevel               // Work of the optimizer
        cpu:             String                          // Value of `#cpu`, or nothing for `x86_64`
        warnAsErrors:    Array!{String}                  // Warnings to report as errors; each text can hold several names separated by `|`, or `all`
        warnAsWarnings:  Array!{String}                  // Warnings to report as warnings, whatever the two other lists hold for `all`
        warnDisabled:    Array!{String}                  // Warnings not to report
        engines:         Array!{Engine}                  // What executes the program, one after the other; when empty, the JIT, then a file for the tests of an executable
        testsInMemory:   bool             = true         // Run the tests with the JIT, without `engines`
        testsAsFile:     bool             = true         // Run the tests of an executable as a file, without `engines`
        isDelivery:      bool                            // Run only a native test executable with the build's safety policy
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
        cacheDirectory:  String                          // Absolute directory that keeps the code of scripts for their next run, and what the builds read and wrote, or nothing
        compiler:        String                          // Path of the running program, whose change makes this code useless, or nothing
        testCompiler:    String                          // Program that runs the tests after one that was stopped, with [[Compiler.Driver.runTestProcess]], or nothing to run them in this process
        os:              Swag.TargetOs    = #os          // System that the sources are read for, which must be the running one to run a program
        pageDirectory:   String                          // Directory of the documentation, or nothing for `.output/doc`
        styleSheet:      String                          // Path of the style sheet there, or nothing for the choice of each module
        hasPages:        bool             = true         // Write the documentation, and not only check that it can be made
        isDryRun:        bool                            // Show what the command would do and change nothing; only `format` reads the sources then
        showsOptions:    bool                            // Show the value of the options, and do nothing else
        shaderDirectory: String                          // Where to write the module of each shader of the program, or nothing
        shaders:         Array!{ShaderPlace}             // Shaders to compile without the rest of the program, or nothing for the program
        showsShaders:    bool                            // Write what each shader of the program costs
        showsChecks:     bool                            // Write how many tests of each kind the file of `build` makes while it runs
        showsLayout:     bool                            // Show the layout options of the first source or directory as a `.swc-format` file, for `format`, and do nothing else
        showsExpected:   bool                            // Write the messages that the sources of `test` expect too, which are no failure
        expectedFilter:  String                          // Only write those whose name or text holds this one, or all
        cleansCache:     bool                            // Remove the content of `cacheDirectory` too, for `clean`
        cacheDays:       u32                             // Only remove from there what has not been used for this number of days, or everything when zero
        isRebuild:       bool                            // Compile everything again, whatever `cacheDirectory` holds
        earlyStartSize:  u64              = 4000         // Functions from which a script runs before all of them are compiled
        project:         ProjectKind                     // What `new` writes
        projectName:     String                          // Path of the script or name of the module that `new` writes
        editsFile:       String                          // Saved output of the compiler, whose `edit` records `fix` applies
        writesClauses:   bool                            // Write in the sources of `module` the clauses that its signatures lack, for `fix`
        checksClauses:   bool                            // Report the public functions that do more than their clauses say, for `sema`
        includesTests:   bool                            // Read module tests and use the test source mode, for `audit`
        isSilent:        bool                            // Leave out the lines of the stages
        hasDurations:    bool             = true         // End these lines with a duration
    }
}

impl Options
{
    // Returns the value of `#cpu`.
    mtd const cpuName()->string => .cpu.length ? .cpu.toString() : "x86_64"

    // Returns the work of the optimizer for a program without a setup.
    mtd const optimizationLevel()->OptimizationLevel
    {
        return .hasLevel ? .level : .configuration == .DevMode ? .Fast : .Full
    }

    // Returns whether to read the test sources and their conditional code.
    internal mtd const readsTests()->bool => .command == .Test or (.command == .Audit and .includesTests)

    // Returns whether the command leaves tests out.
    internal mtd const isFiltered()->bool => not .testTags.isEmpty() or not .testFiles.isEmpty() or choosesTests(ref .arguments)

    // Returns whether it is a mistake that no test runs.
    internal mtd const needsTests()->bool => (.isDelivery or .isFiltered()) and not listsTests(ref .arguments)

    // Returns whether the options ask for something that only the code of the program tells, so that it is made again.
    internal mtd const showsCode()->bool => .showsChecks or .showsShaders or .shaderDirectory.length != 0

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
    commands: string     // Commands that accept it, nothing for all of them, or those that do not after `!`
    help:     string
}

private enum OptionKind: u8
{
    File
    Directory
    FileFilter
    ImportModule
    ImportDir
    ImportFile
    ExportDir
    Module
    Workspace
    WorkspaceModule
    ModuleFile
    ConfigFile
    ShowConfig
    ShowChecks
    ShadersDir
    ShowShaders
    Shader
    DumpConfig
    VerboseVerify
    VerifyFilter
    Edits
    Clauses
    CheckClauses
    IncludeTests
    Cpu
    OptimLevel
    WarnAsError
    WarnAsWarning
    WarnDisable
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
    DryRun
    Cache
    CacheDays
    Rebuild
    RebuildModule
    RunArg
    RunTimeout
    Frames
    TestJit
    TestNative
    Output
    Silent
    LexOnly
    SyntaxOnly
    SemaOnly
    CheckOnly
    Delivery
}

private const CommandNames = ["syntax", "sema", "run", "test", "build", "format", "suite", "doc", "clean", "smoke", "new", "fix", "info", "audit"]

private const Commands: [?] Command = [.Syntax, .Sema, .Run, .Test, .Build, .Format, .Suite, .Doc, .Clean, .Run, .New, .Fix, .Info, .Audit]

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
    "Run the program as a file for a few frames, away from the machine, to check that it starts",
    "Write a script or a module that runs, as a start for a program",
    "Apply the 'edit' records of a saved output to the sources that they were made for",
    "Show the compiler, its libraries, and the directories where it keeps files",
    "List the trusted blocks of the sources, and count what they say for the strict safety rules"]

private const Specs: [?] OptionSpec = [
    {"--directory",             "-d",   .Directory,       "",                                                                 "!clean, new, fix, info",                    "Take every source of a directory and of the directories inside, from the directory of the module if there is one; repeat the option to add more"},
    {"--file",                  "-f",   .File,            "",                                                                 "!clean, new, fix, info",                    "Take one source, from the directory of the module if there is one; repeat the option to add more"},
    {"--file-filter",           "-ff",  .FileFilter,      "",                                                                 "!clean, new, fix, info",                    "Keep the sources of the directories whose path contains this text"},
    {"--module",                "-mf",  .Module,          "",                                                                 "!new",                                      "Take the sources of this module directory: module.swg, src, and tests for the test command"},
    {"--workspace",             "-w",   .Workspace,       "",                                                                 "!fix",                                      "Take the modules of this workspace directory, each one after those it imports; new makes it when it does not exist"},
    {"--workspace-module",      "-m",   .WorkspaceModule, "",                                                                 "!new, fix",                                 "With --workspace, take this module and those that it imports from the workspace"},
    {"--module-file",           "",     .ModuleFile,      "",                                                                 "!clean, new, fix, info",                    "Set up the module with this file; its directory is the one of the module, and only the sources of --file and --directory are taken"},
    {"--import-api-module",     "",     .ImportModule,    "",                                                                 "sema, doc, build, run, test, smoke",        "Use a module of the standard library through its interface, in std/.output/<module>/<kind>/<configuration>/x86_64; repeat the option to add more"},
    {"--import-api-dir",        "",     .ImportDir,       "",                                                                 "sema, doc, build, run, test, smoke",        "Look for the interface of the imports in <module>/<kind>/<configuration>/x86_64 of this directory, before their sources; repeat the option to add more"},
    {"--import-api-file",       "",     .ImportFile,      "",                                                                 "sema, doc, build, run, test, smoke",        "Add one source of an interface that --export-api-dir wrote; repeat the option to add more"},
    {"--export-api-dir",        "",     .ExportDir,       "",                                                                 "sema, build",                               "Write the interface of the module in this directory: its sources, without the code that its library gives"},
    {"--config-file",           "-cf",  .ConfigFile,      "",                                                                 "!new",                                      "Read options from a file of 'name = value' lines before those of the command line; its paths start from its own directory"},
    {"--show-config",           "",     .ShowConfig,      "",                                                                 "!suite, clean, new, fix, info",             "Show the value of the options, and do nothing else"},
    {"--show-checks",           "",     .ShowChecks,      "",                                                                 "build",                                     "Show how many tests of each kind the written code makes while it runs, such as those of the indices, and how many of them are in a loop"},
    {"--shaders-dir",           "",     .ShadersDir,      "",                                                                 "sema, build",                               "Write the SPIR-V module of each function with a shader stage attribute in this directory, as '<function>.spv'"},
    {"--shader-stats",          "",     .ShowShaders,     "",                                                                 "sema, build",                               "Show how many instructions the module of each function with a shader stage attribute has, and what makes a device slower: buffers read as words, vectors taken apart, scopes left early"},
    {"--shader",                "",     .Shader,          "",                                                                 "sema",                                      "Compile this shader alone, without the rest of the program, and write a line that describes it; add ':' and the bits of its generic arguments, as 'trace:4,1', and repeat the option for others"},
    {"--dump-config",           "",     .DumpConfig,      "",                                                                 "format",                                    "Show the layout that the first source or directory gets, as a complete '.swc-format' file, and do nothing else"},
    {"--verbose-verify",        "-vv",  .VerboseVerify,   "",                                                                 "test",                                      "Write the messages that the sources expect too, which are no failure"},
    {"--verbose-verify-filter", "-vvf", .VerifyFilter,    "",                                                                 "test",                                      "Only write those whose name or text holds this one"},
    {"--edits",                 "",     .Edits,           "",                                                                 "fix",                                       "Read the 'edit' records of this saved output, and apply them to the files that they name"},
    {"--clauses",               "",     .Clauses,         "",                                                                 "fix",                                       "Write in the sources of --module the clauses that its signatures lack, as far as the analyses of today know what the functions do"},
    {"--check-clauses",         "",     .CheckClauses,    "",                                                                 "sema",                                      "Report the public functions of the module that do more than their clauses say, for the strict sources that call them"},
    {"--include-tests",         "",     .IncludeTests,    "",                                                                 "audit",                                     "Include module test sources and read all sources as the test command does"},
    {"--cpu",                   "-cpu", .Cpu,             "",                                                                 "sema, doc, test, build, run",               "Set the value of #cpu, which changes no generated code"},
    {"--optim-level",           "-O",   .OptimLevel,      "0, 1, 2",                                                          "sema, doc, test, build, run, suite",        "Set the work of the optimizer, whatever the configuration and the setup say: 0 for none, 1 for what is quick, 2 for everything"},
    {"--warn-as-error",         "-we",  .WarnAsError,     "",                                                                 "!clean, new, fix, info, format",            "Report these warnings as errors; separate the names with '|', use 'all' for every warning, or repeat the option"},
    {"--warn-as-warning",       "-ww",  .WarnAsWarning,   "",                                                                 "!clean, new, fix, info, format",            "Report these warnings as warnings, even when another option names 'all'"},
    {"--warn-disable",          "-wo",  .WarnDisable,     "",                                                                 "!clean, new, fix, info, format",            "Do not report these warnings"},
    {"--artifact-kind",         "-ak",  .ArtifactKind,    "executable, shared-library, static-library, object, export, test", "sema, doc, test, build, run",               "Set the kind of file to write; the tests of an executable also run as a file"},
    {"--artifact-name",         "-n",   .ArtifactName,    "",                                                                 "sema, doc, test, build, run",               "Set the name of the file, without its extension"},
    {"--module-namespace",      "",     .ModuleNamespace, "",                                                                 "sema, doc, test, build, run, suite",        "Set the name of the module of the sources, which holds their declarations"},
    {"--build-cfg",             "-bc",  .BuildCfg,        "devmode, release-safe, release",                                   "!clean, new, fix, info",                    "Set the checks and the optimizations of the generated code; the default is release-safe"},
    {"--debug",                 "",     .Debug,           "",                                                                 "test, build, run, suite",                   "Let a debugger show the lines and the variables of the written files, kept under '<config>-debug' directories"},
    {"--arch",                  "-a",   .Arch,            "x86_64",                                                           "!clean, new, fix, info",                    "Set the processor that the program is made for"},
    {"--out-dir",               "-od",  .OutDir,          "",                                                                 "sema, doc, build, run, test, suite, clean", "Set the directory of the written files"},
    {"--work-dir",              "-wd",  .WorkDir,         "",                                                                 "!new, fix, info",                           "Set the work directory that the setup of a module reads; this compiler writes no intermediate file"},
    {"--num-cores",             "-j",   .NumCores,        "",                                                                 "!clean, new, fix, info",                    "Set the largest number of threads; use 0 for one per processor"},
    {"--engine",                "-e",   .Engine,          "jit, interpreter, native",                                         "run, test, suite",                          "Execute the program with this engine; repeat the option to use several"},
    {"--delivery",              "",     .Delivery,        "",                                                                 "test",                                      "Build and run native tests with the build's safety and optimization settings"},
    {"--test-file",             "",     .TestFile,        "",                                                                 "test",                                      "Run the tests of the sources whose path contains this text; repeat the option to accept more"},
    {"--test-tag",              "",     .TestTag,         "",                                                                 "test",                                      "Select the tests by tag; repeat the option to include more tags, or write ! before a tag to exclude it"},
    {"--tag",                   "",     .Tag,             "",                                                                 "sema, doc, test, build, run, suite",        "Give a value to the sources, as Name, Name=value or Name:type=value; repeat the option to give more"},
    {"--style",                 "",     .FormatStyle,     "preserve, swag",                                                   "format",                                    "Set the layout that the .swc-format files change; preserve rewrites nothing"},
    {"--os",                    "",     .TargetOs,        "windows, linux",                                                   "doc, sema, build, fix, audit, test",        "Select the target operating system"},
    {"--doc-output-dir",        "",     .PageDir,         "",                                                                 "doc",                                       "Write the documentation to this directory"},
    {"--css",                   "",     .StyleSheet,      "",                                                                 "doc",                                       "Set the path of the style sheet in the directory of the documentation"},
    {"--output-doc",            "",     .PageOutput,      "",                                                                 "doc",                                       "Write the documentation, which is the default; use --no-output-doc to only check that it can be made"},
    {"--dry-run",               "-dr",  .DryRun,          "",                                                                 "!suite, new, info",                         "Show the sources, the stages and the files of the command, or count what format, clean and fix would change, and change nothing"},
    {"--cache",                 "",     .Cache,           "",                                                                 "clean",                                     "Remove the code that is kept for the next run of the scripts, and what is kept of the builds"},
    {"--cache-days",            "",     .CacheDays,       "",                                                                 "clean",                                     "Restrict --cache to what no run has used for at least this many days"},
    {"--rebuild",               "",     .Rebuild,         "",                                                                 "sema, doc, test, build, run",               "Compile everything again, even when nothing changed, and replace what is kept for the scripts and the builds"},
    {"--rebuild-module",        "",     .RebuildModule,   "",                                                                 "sema, doc, test, build, run",               "Compile the module of --workspace-module again, even when nothing changed, with those that it imports from the workspace"},
    {"--run-timeout",           "",     .RunTimeout,      "",                                                                 "test, smoke",                               "Stop a program that runs as a file after this many seconds, and report it as failed; 300 by default"},
    {"--frames",                "",     .Frames,          "",                                                                 "smoke",                                     "Stop the program after this many frames; 50 by default"},
    {"--test-jit",              "-tj",  .TestJit,         "",                                                                 "test",                                      "Run the tests in memory, which is the default; use --no-test-jit to leave it out"},
    {"--test-native",           "-tn",  .TestNative,      "",                                                                 "test",                                      "Run the tests of an executable as a file, which is the default; use --no-test-native to leave it out"},
    {"--output",                "",     .Output,          "",                                                                 "test",                                      "Let the tests run as a file, which is the default; use --no-output to write no file and run them in memory only"},
    {"--run-arg",               "",     .RunArg,          "",                                                                 "run, test",                                 "Append one argument to those of the program; repeat the option to append more"},
    {"--silent",                "-s",   .Silent,          "",                                                                 "!new",                                      "Leave out the lines of the stages"},
    {"--lex-only",              "",     .LexOnly,         "",                                                                 "test, suite",                               "Stop after the lexer"},
    {"--syntax-only",           "",     .SyntaxOnly,      "",                                                                 "test, suite",                               "Stop after the parser"},
    {"--sema-only",             "",     .SemaOnly,        "",                                                                 "test, suite",                               "Stop after the semantic checks"},
    {"--check-only",            "",     .CheckOnly,       "",                                                                 "test",                                      "Check the test bodies and their safety rules without running the tests"}]

// Reads the arguments of a command line, without the name of the program.
//
// The first one is the command, and the options are those that `swc help` lists. Without a command, the
// arguments are the options of `run`, then the path of a script and the arguments of this script. An argument
// `@path` stands for those that a file holds, separated by blanks.
//
// It returns false when it has reported an error, or shown the help that the arguments ask for: there is then
// nothing to run.
func parseArguments(arguments: [..] const string, options: *Options, writer: *RecordWriter)->bool
{
    // A script receives its own arguments as they are.
    let limit = Math.min(findScript(arguments), arguments.count)
    var held:  Array!{String}
    var given: Array!{string}
    if not expandArguments(arguments[until limit], options.directory, ref held, writer)
    {
        return false
    }

    for ref argument in held
    {
        given.add(argument.toString())
    }

    given.add(arguments[limit until arguments.count])

    let isHelp = given.isEmpty() or given[0] == "help"
    if isHelp and given.count < 2
    {
        writeHelp(writer)
        return false
    }

    let script = isHelp ? Swag.U64.Max : findScript(given.toSlice())
    var reader = ArgumentReader{arguments: given.toSlice(), options: options, writer: writer}
    if script != Swag.U64.Max
    {
        reader.arguments = given.toSlice()[until script]
    }

    if not isHelp and not reader.readConfig()
    {
        return false
    }

    if script != Swag.U64.Max
    {
        options.command  = .Run
        options.script   = given[script]
        options.isSilent = true
        reader.command   = "run"
        for argument in given.toSlice()[script + 1 until given.count]
        {
            options.arguments.add(argument)
        }

        return reader.readAll()
    }

    if isHelp or not Utf8.startsWith(cast([..] const u8, given[0]), "-")
    {
        reader.command = given[isHelp ? 1_u64 : 0]
        reader.next    = 1
    }
    else if not reader.command.count
    {
        writer.error("cmd_err_missing_command", "the command line is missing a command", "", "run 'help' to list the commands")
        return false
    }

    let name    = reader.command
    let command = Slice.findLinear(cast([..] const string, CommandNames), name)
    if command == Swag.U64.Max
    {
        writer.error("cmd_err_invalid_command",
                     Format.toString("unknown command '%'", name),
                     Format.toString("available commands are '%'", commandList()),
                     suggestionOf(name, CommandNames))
        return false
    }

    options.command = Commands[command]
    options.isSmoke = name == "smoke"
    if isHelp
    {
        writeCommandHelp(writer, command)
        return false
    }

    if options.command == .New and not reader.readProject() or not reader.readAll()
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
       options.module.isEmpty() and
       options.workspace.isEmpty() and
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
    command:   string = ""
    config:    String       // Absolute path of the file of options, or nothing
    place:     String       // Line of this file that is being read, or nothing for the command line
    stages:    [4] bool     // Which options ask to stop before execution
    isPartial: bool         // `--rebuild-module` is on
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

        return .finish()
    }

    // Checks the options that go together.
    mtd finish()->bool
    {
        const Names = ["--lex-only", "--syntax-only", "--sema-only", "--check-only"]
        const Stages: [4] Stage = [.Lex, .Syntax, .Sema, .Check]
        let options = .options
        var first   = ""
        for name, i in Names where .stages[i]
        {
            if first.count
            {
                return reportConflict(.writer, name, first)
            }

            first         = name
            options.stage = Stages[i]
        }

        if .isPartial
        {
            if options.isRebuild
            {
                return reportConflict(.writer, "--rebuild-module", "--rebuild")
            }

            if options.workspaceModule.isEmpty()
            {
                .writer.error("cmd_err_rebuild_module_requires_workspace_module", "argument '--rebuild-module' needs '--workspace-module'")
                return false
            }

            options.isRebuild = true
        }

        if options.moduleFile.length and options.module.isEmpty()
        {
            options.module = Path.directoryName(absolutePath(options.directory, options.moduleFile)) orelse ""
        }

        return true
    }

    // Reads what `new` makes, and its name.
    mtd readProject()->bool
    {
        const Kinds = ["script", "module"]
        let kind = .positional()
        if not kind
        {
            .writer.error("cmd_err_new_kind_missing", "command 'new' needs 'script' or 'module'")
            return false
        }

        .options.project = kind == "module" ? .Module : .Script
        if kind != "script" and kind != "module"
        {
            .writer.error("cmd_err_new_kind_invalid",
                          Format.toString("command 'new' does not accept project kind '%'", kind),
                          "accepted values are 'script|module'",
                          suggestionOf(kind, Kinds))
            return false
        }

        let name = .positional()
        .options.projectName = name orelse ""
        if not name and .options.project == .Module
        {
            .writer.error("cmd_err_new_module_name_missing", "new module is missing its name", "", "write 'new module <name>'")
            return false
        }

        return true
    }

    // Returns the next argument when it is no option.
    mtd positional()->maybe string
    {
        if .next == .arguments.count or Utf8.startsWith(cast([..] const u8, .arguments[.next]), "-")
        {
            return null
        }

        .next += 1
        return .arguments[.next - 1]
    }

    // Finds the file of options that the arguments name and applies it, so that the arguments come after it.
    mtd readConfig()->bool
    {
        var name: maybe string
        for argument, i in .arguments
        {
            var value: maybe string
            let option = splitValue(argument, ref value)
            if option == "--config-file" or option == "-cf"
            {
                name = value orelse (i + 1 < .arguments.count ? .arguments[i + 1] : null)
            }
        }

        // An option without its value is reported in its turn.
        if not name
        {
            return true
        }

        let path  = absolutePath(.options.directory, name)
        let shown = displayPath(.options.directory, path)
        if Path.fileName(path) == ".swc-format"
        {
            .writer.error("cmd_err_config_file_format_options",
                          Format.toString("'--config-file' needs command-line options, found formatter configuration '%'", shown),
                          "",
                          "leave out '--config-file': 'format' reads '.swc-format' from the directory of each source and those above")
            return false
        }

        let bytes = catch File.readAllBytes(path)
        {
            .writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': %", shown, File.exists(path) ? "the file cannot be read" : "path does not exist"))
            return false
        }

        .config = path
        defer .place.clear()
        let text = cast(string, bytes.toSlice())
        var entries: Formatting.ConfigReader
        for
        {
            let entry = catch entries.next(text) as failure
            {
                let because = (catch cast(Swag.BaseError, failure) orelse {}).message orelse ""
                .writer.error("cmd_err_config_invalid_entry", Format.toString("cannot apply config entry at '%:%': %", shown, entries.line, because))
                return false
            }

            if entry.isEmpty()
            {
                return true
            }

            .place = Format.toString("%:%", shown, entries.line)
            if not .apply(entry.name, entry.value)
            {
                return false
            }
        }
    }

    // Applies an entry of the file of options.
    mtd apply(name, value: string)->bool
    {
        if name == "command"
        {
            let index = Slice.findLinear(cast([..] const string, CommandNames), value)
            if index == Swag.U64.Max
            {
                return .refuseChoice(name, value, commandList(), suggestionOf(value, CommandNames))
            }

            .command = CommandNames[index]
            return true
        }

        let found = findOption(String.join("--", name))
        if not found
        {
            var names: Array!{string}
            for ref spec in Specs
            {
                names.add(spec.long[2 to])
            }

            .writer.error("cmd_err_config_unknown_key", Format.toString("unknown config key '%' at '%'", name, .place), "", suggestionOf(name, names.toSlice()))
            return false
        }

        if not isFlag(found.kind)
        {
            return .setValue(found, name, isPath(found.kind) ? absolutePath(Path.directoryName(.config) orelse "", value).toString() : value)
        }

        switch String.toLower(value).toString()
        {
        case "true", "yes", "on", "1":
            .setFlag(found.kind, true)

        case "false", "no", "off", "0":
            .setFlag(found.kind, false)

        default:
            .writer.error("cmd_err_config_invalid_bool", Format.toString("config key '%' at '%' needs a boolean value, found '%'", name, .place, value))
            return false
        }

        return true
    }

    // Reads one option with its value.
    mtd read()->bool
    {
        let whole    = .arguments[.next]
        var value: maybe string
        let argument = splitValue(whole, ref value)
        .next += 1

        if not Utf8.startsWith(cast([..] const u8, whole), "-")
        {
            if .options.command == .New
            {
                return .refuse("cmd_err_new_unexpected_positional", "command 'new' does not accept positional argument '%'", whole)
            }
        }
        else if whole == "--"
        {
            return .next == .arguments.count or .refuse("cmd_err_unexpected_positional", "positional argument '%' is not accepted after '--'", .arguments[.next])
        }

        let isNegated = Utf8.startsWith(cast([..] const u8, argument), "--no-")
        let positive  = isNegated ? String.join("--", argument[5 to]) : String.from(argument)
        let found     = findOption(positive)
        if not found
        {
            let near = suggestArgument(argument)
            .writer.error("cmd_err_invalid_arg",
                          Format.toString("unknown command-line argument '%'", argument),
                          near.length ? Format.toString("use '%' instead", near) : String{},
                          "run 'help <command>' to list the options for the command")
            return false
        }

        let spec = found
        if isNegated and not isFlag(spec.kind)
        {
            .writer.error("cmd_err_invalid_bool", Format.toString("cannot negate argument '%'", argument), Format.toString("'%' is not a boolean", spec.long))
            return false
        }

        if not acceptsCommand(spec, .command)
        {
            .writer.error("cmd_err_invalid_cmd_arg", Format.toString("command '%' does not accept argument '%'", .command, argument), "", Format.toString("run 'help %' for options that apply to this command", .command))
            return false
        }

        if isFlag(spec.kind)
        {
            if value
            {
                return .refuse("cmd_err_unexpected_value", "argument '%' does not accept a value", argument)
            }

            .setFlag(spec.kind, not isNegated)
            return true
        }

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

    mtd setFlag(kind: OptionKind, isOn: bool)
    {
        switch kind
        {
        case .PageOutput:    .options.hasPages = isOn
        case .DryRun:        .options.isDryRun = isOn
        case .Debug:         .options.hasDebugInfo = isOn
        case .ShowConfig:    .options.showsOptions = isOn
        case .ShowChecks:    .options.showsChecks = isOn
        case .ShowShaders:   .options.showsShaders = isOn
        case .DumpConfig:    .options.showsLayout = isOn
        case .VerboseVerify: .options.showsExpected = isOn
        case .Cache:         .options.cleansCache = isOn
        case .Rebuild:       .options.isRebuild = isOn
        case .Clauses:       .options.writesClauses = isOn
        case .CheckClauses:  .options.checksClauses = isOn
        case .IncludeTests:  .options.includesTests = isOn
        case .RebuildModule: .isPartial = isOn
        case .TestJit:       .options.testsInMemory = isOn
        case .TestNative:    .options.testsAsFile = isOn
        case .Delivery:      .options.isDelivery = isOn
        case .Output:        .options.hasOutput = isOn
        case .Silent:        .options.isSilent = isOn
        case .LexOnly:       .stages[0] = isOn
        case .SyntaxOnly:    .stages[1] = isOn
        case .SemaOnly:      .stages[2] = isOn
        case .CheckOnly:     .stages[3] = isOn
        default:             unreachable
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

        case .ImportModule:
            options.importModules.add(value)

        case .ImportDir:
            options.importDirs.add(value)

        case .ImportFile:
            options.importFiles.add(value)

        case .ExportDir:
            options.exportDirectory = value

        case .ShadersDir:
            options.shaderDirectory = value

        case .Shader:
            let colon = Utf8.indexOf(value, ":")
            var place = ShaderPlace{name: value[until Math.min(colon, value.count)]}
            if colon < value.count
            {
                for word in Tokenize.split(value[colon + 1 until value.count], ','_u8)
                {
                    let number = catch StrConv.parseU64(word)
                    {
                        return .refuse("cmd_err_invalid_int", "argument '--shader' needs an integer for each generic argument, found '%'", word)
                    }

                    place.arguments.add(number.value)
                }
            }

            options.shaders.add(place)

        case .WorkDir:
            options.workDirectory = value

        case .ModuleFile:
            options.moduleFile = value

        case .Edits:
            options.editsFile = value

        case .VerifyFilter:
            options.expectedFilter = value

        case .Cpu:
            options.cpu = value

        case .WarnAsError:
            options.warnAsErrors.add(value)

        case .WarnAsWarning:
            options.warnAsWarnings.add(value)

        case .WarnDisable:
            options.warnDisabled.add(value)

        case .ConfigFile:
            break     // Read before the others

        case .NumCores, .CacheDays, .RunTimeout, .Frames:
            var count = 0_u64
            for c in value
            {
                if c < '0' or c > '9' or count > 100000
                {
                    if .place.length
                    {
                        .writer.error("cmd_err_config_invalid_int", Format.toString("config key '%' at '%' needs an integer value, found '%'", argument, .place, value))
                    }
                    else
                    {
                        .writer.error("cmd_err_invalid_int", Format.toString("argument '%' needs an integer value, found '%'", argument, value))
                    }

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
             .TargetOs, .OptimLevel:
            var choices = Tokenize.split(spec.choices, ','_u8)
            for ref choice in choices
            {
                deref choice = Latin1.trim(deref choice)
            }

            let index = Slice.findLinear(choices.toSlice(), value)
            if index == Swag.U64.Max
            {
                var values = String.from(spec.choices)
                values.replace(", ", "|")
                return .refuseChoice(argument, value, values, suggestionOf(value, choices.toSlice()))
            }

            const Artifacts:      [6] Artifact = [.Executable, .SharedLibrary, .StaticLibrary, .Object, .Export, .Test]
            const Configurations: [3] BuildConfiguration = [.DevMode, .ReleaseSafe, .Release]
            const Engines:        [3] Engine   = [.Jit, .Interpreter, .Native]
            switch spec.kind
            {
            case .ArtifactKind:
                options.artifact = Artifacts[index]

            case .BuildCfg:
                options.configuration = Configurations[index]

            case .TargetOs:
                options.os = index ? .Linux : .Windows

            case .Arch:
                break

            case .OptimLevel:
                const Levels: [3] OptimizationLevel = [.None, .Fast, .Full]
                options.hasLevel = true
                options.level    = Levels[index]

            case .FormatStyle:
                options.formatStyle = index ? .Swag : .Preserve

            default:
                options.engines.add(Engines[index])
            }

        default:
            unreachable
        }

        return true
    }

    // Reports a value that is none of the choices `values`.
    mtd refuseChoice(argument, value, values, help: string)->bool
    {
        if .place.length
        {
            .writer.error("cmd_err_config_invalid_enum",
                          Format.toString("config key '%' at '%' does not accept value '%'", argument, .place, value),
                          Format.toString("accepted values are '%'", values),
                          help)
            return false
        }

        .writer.error("cmd_err_invalid_enum",
                      Format.toString("argument '%' does not accept value '%'", argument, value),
                      Format.toString("'%' accepts one of '%'", argument, values),
                      help)
        return false
    }

    // Reports an error about one argument, named by the `%` of the message.
    mtd refuse(id, message, argument: string, help = "")->bool
    {
        .writer.error(id, Format.toString(message, argument), "", help)
        return false
    }
}

// Separates an option from the value that follows its `=`, if there is one.
private func splitValue(argument: string, value: *(maybe string))->string
{
    let equal = Utf8.indexOf(cast([..] const u8, argument), '=')
    if not Utf8.startsWith(cast([..] const u8, argument), "-") or equal == Swag.U64.Max
    {
        return argument
    }

    deref value = argument[equal + 1 until argument.count]
    return argument[until equal]
}

// Returns whether an option is on or off, without a value.
private func isFlag(kind: OptionKind)->bool
{
    switch kind
    {
    case .PageOutput, .DryRun, .Cache, .Rebuild, .Clauses, .CheckClauses, .IncludeTests, .RebuildModule,
         .Silent, .LexOnly, .SyntaxOnly, .SemaOnly, .CheckOnly, .TestJit, .TestNative, .Delivery, .Output,
         .ShowConfig, .ShowChecks, .ShowShaders, .DumpConfig, .VerboseVerify, .Debug:
        return true

    default: return false
    }
}

// Returns whether the value of an option is a path, which starts from the directory of the file that holds it.
private func isPath(kind: OptionKind)->bool
{
    switch kind
    {
    case .File, .Directory, .Module, .ModuleFile, .Workspace, .OutDir,
         .WorkDir, .PageDir, .Edits, .ImportDir, .ImportFile, .ExportDir:
        return true

    default: return false
    }
}

// Returns the option that a mistyped one probably meant, or nothing.
private func suggestArgument(argument: string)->String
{
    var names: Array!{String}
    for ref spec in Specs
    {
        names.add(spec.long)
        names.add(spec.short)
        if isFlag(spec.kind)
        {
            names.add(String.join("--no-", spec.long[2 to]))
        }
    }

    var search = NameSearch{text: argument}
    for ref name in names
    {
        search.add(name.toString())
    }

    return search.result()
}

// Returns the help that names the choice closest to a mistyped one, or nothing.
private func suggestionOf(value: string, choices: [..] const string)->String
{
    var search = NameSearch{text: value}
    for choice in choices
    {
        search.add(choice)
    }

    let near = search.result()
    return near.count ? Format.toString("use '%' instead", near) : String{}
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

    // `smoke` runs the program too.
    let isExcluding = spec.commands[0] == '!'
    for name in Tokenize.split(spec.commands[isExcluding ? 1_u64 : 0 to], ','_u8)
    {
        let known = Latin1.trim(name)
        if known == command or command == "smoke" and known == "run"
        {
            return not isExcluding
        }
    }

    return isExcluding
}

private func writeHelp(writer: *RecordWriter)
{
    var text: String
    text.append("Compile Swag sources with the compiler written in Swag\n")
    text.append("Output is one plain ASCII record per line\n")
    text.append("Usage:\n  <command> [options]\n  new script [path]\n  new module <name> [--workspace <path>]\n")
    text.append("  [options of run] <script.swgs> [arguments]\n  help <command>\n  @<file>: arguments that a file holds\nCommands:\n")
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
    text.appendFormat("Command:\n  %: %\nUsage:\n", name, CommandHelps[command])
    text.append(name == "new" ? "  new script: [path]\n  new module: <name> [options]\n" : Format.toString("  %: [options]\n", name).toString())
    text.append("Options:\n")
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
