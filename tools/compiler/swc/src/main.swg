#global #[Swag.StrictSafety]
using Core, Compiler

// Runs the compiler written in Swag, with the commands, the options and the records of `swc`.
#main
{
    let arguments = Swag.args()
    if arguments.count > 1 and arguments[1] == Driver.TestProcessArgument
    {
        Env.exit(Driver.runTestProcess(arguments[1 until arguments.count], func(text) => Console.print(text)))
    }

    var options: Driver.Options
    var writer = Driver.RecordWriter{output: func(text) => Console.print(text)}
    options.directory = expect Directory.currentPath()

    // The system gives the file of this program. Argument zero is only its name when `PATH` found it.
    let program = catch Env.Process.currentExecutablePath() orelse String.from(Env.executablePath())
    options.root           = Driver.findRoot(Path.directoryName(program.toString()) orelse ".", options.directory)
    options.compiler       = program
    options.testCompiler   = program
    options.cacheDirectory = Driver.cacheDirectory()
    if Driver.parseArguments(arguments[1 until arguments.count], ref options, ref writer)
    {
        Env.exit(Driver.run(ref options, ref writer))
    }

    Env.exit(writer.errorCount ? Driver.ExitCode.CommandLine : Driver.ExitCode.Success)
}
