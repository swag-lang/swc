#global internal

using Core

// The setups of a module that is a library or a program, with or without `core`.
const LibrarySetup     = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .SharedLibrary\n}\n"
const ProgramSetup     = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"
const CoreLibrarySetup = "#import(\"core\", location: \"swag@std\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .SharedLibrary\n}\n"
const CoreProgramSetup = "#import(\"core\", location: \"swag@std\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"

// Holds a directory of sources on which a test runs the driver, deleted with the value.
#[Swag.NoCopy]
struct DriverWorkspace
{
    directory: String
    root:      String     // Directory of `runtime` and `std`, from this one, or nothing
    options:   Driver.Options = {configuration: .DevMode}     // DevMode baseline for fixtures that do not exercise the default
}

impl DriverWorkspace
{
    mtd opDrop()
    {
        if .directory.length
        {
            discard catch Directory.delete(.directory, recurse: true)
        }
    }

    // Writes a source, and the directories that hold it.
    mtd add(name, text: string)
    {
        if .directory.isEmpty()
        {
            .directory = Path.combine(Env.getSpecialDirectory(Env.SpecialDirectory.Temp), Format.toString("swag_driver_%", Guid64.random()))
        }

        let path      = Path.combine(.directory, name)
        let directory = Path.directoryName(path) orelse "."
        if not Directory.exists(directory)
        {
            expect Directory.create(directory, recurse: true)
        }

        expect File.writeAllText(path, text)

        // The driver keeps nothing that was written after it started: the next run has to start later.
        passClock()
    }

    // Writes the only source of a library `mm` and that of a program `use` that imports it, both with `core`.
    mtd addPair(library, program: string)
    {
        const Setup = "#import(\"core\", location: \"swag@std\")\n#import(\"mm\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"
        .add("w/modules/mm/module.swg", CoreLibrarySetup)
        .add("w/modules/mm/src/m.swg", library)
        .add("w/modules/use/module.swg", Setup)
        .add("w/modules/use/src/u.swg", program)
    }

    // Makes the driver keep what it compiles in a directory, for the version that the file `compiler` holds.
    mtd keepIn(directory: string)
    {
        .options.cacheDirectory = Path.combine(.directory, directory)
        .options.compiler       = Path.combine(.directory, "compiler")
    }

    // Returns the text of a source.
    mtd text(name: string)->String => expect File.readAllText(Path.combine(.directory, name))

    // Returns whether a file is there.
    mtd has(name: string)->bool => File.exists(Path.combine(.directory, name))

    // Runs a command line, whose arguments hold no space, and returns its records and then its exit code.
    mtd run(command: string)->String
    {
        var result: String
        var options = .options
        options.directory = .directory
        let output: Driver.Output = func|ref result|(text) { result.append(text) }
        var writer    = Driver.RecordWriter{output: output}
        let arguments = Tokenize.split(command, ' '_u8)
        let isReady   = Driver.parseArguments(arguments.toSlice(), ref options, ref writer)
        options.hasDurations = false
        if .root.length
        {
            options.root = Path.isRooted(.root) ? String.from(.root) : Path.combine(.directory, .root)
        }

        if isReady
        {
            let code = Driver.run(ref options, ref writer)
            Swag.require(openPlaceholder(result) == "", result)
            result.appendFormat("exit %\n", code)
        }

        return result
    }

    // Requires the records of a command line.
    mtd require(command, expected: string, loc = #callerlocation)
    {
        let actual = .run(command)
        Swag.require(actual == expected, actual.toString(), loc)
    }

    // Requires that `app` is the same file with what the compiler kept and with nothing.
    mtd requireSameFile(command: string, loc = #callerlocation)
    {
        let actual = .run(command)
        Swag.require(actual.endsWith("exit 0\n"), actual.toString(), loc)
        let cache = .options.cacheDirectory
        .options.cacheDirectory = ""
        let plain = .run(Format.toString("% -od plain", command).toString())
        .options.cacheDirectory = cache
        Swag.require(plain.endsWith("exit 0\n"), plain.toString(), loc)
        let name  = #os == Swag.TargetOs.Windows ? "app.exe" : "app"
        let left  = expect File.readAllBytes(Path.combine(.directory, "out", name))
        let right = expect File.readAllBytes(Path.combine(.directory, "plain", name))
        Swag.require(left.toSlice() == right.toSlice(), "another file", loc)
    }
}

// Returns once the wall clock reads a later time, which the files written from now on carry too. A file
// time holds milliseconds, and the driver compares it to the time it started.
func passClock()
{
    let before = Time.DateTime.utcNow()
    Threading.waitUntil("the wall clock advances", func|before|()->bool => Time.DateTime.utcNow() > before)
}

// Returns the directory that holds `std` and `runtime`.
func rootOfSources()->String
{
    var result = String.from(unwrap #curlocation.fileName)
    for _ in 6
    {
        result = Path.directoryName(result.toString()) orelse ""
    }

    return result
}
