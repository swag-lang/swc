using Core, Compiler

// Runs the compiler written in Swag, with the commands, the options and the records of `swc`.
#main
{
    let arguments = Swag.args()
    var options: Driver.Options
    var writer    = Driver.RecordWriter{output: func(text) => Console.print(text)}
    options.directory = expect Directory.currentPath()
    options.root      = Driver.findRoot(Path.directoryName(Env.executablePath()) orelse ".", options.directory)
    if options.root.isEmpty()
    {
        options.root = Driver.findRoot(Env.variable("SWAG_PATH"), options.directory)
    }

    options.compiler       = Env.executablePath()
    options.cacheDirectory = Driver.cacheDirectory()
    if Driver.parseArguments(arguments[1 until arguments.count], ref options, ref writer)
    {
        Env.exit(Driver.run(ref options, ref writer))
    }

    Env.exit(writer.errorCount ? Driver.ExitCode.CommandLine : Driver.ExitCode.Success)
}
