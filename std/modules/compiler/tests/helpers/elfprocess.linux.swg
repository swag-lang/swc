#global if #os == Swag.TargetOs.Linux
#global internal

using Core

// Holds programs under test in a directory of their own, removed with it.
#[Swag.NoCopy]
struct ElfDirectory
{
    path: String
}

impl ElfDirectory
{
    func create()->ElfDirectory
    {
        let root = Env.getSpecialDirectory(Env.SpecialDirectory.Temp)
        let name = Format.toString("swag_compiler_%", Guid64.random())
        var it: ElfDirectory
        it.path = Path.combine(root.toString(), name.toString())
        expect Directory.create(it.path.toString())
        return it
    }

    mtd opDrop()
    {
        if .path.count
        {
            assume Directory.delete(.path.toString(), true)
        }
    }

    // Writes a program and returns its path.
    mtd const add(name: string, bytes: [..] const u8)->String
    {
        let file = Path.combine(.path.toString(), name)
        discard expect File.writeAllBytes(file.toString(), bytes)
        let chmod = expect Env.runProcess("/bin/chmod", ["700", file.toString()])
        Swag.require(chmod.exitCode() == 0)
        return file
    }

    // Builds `module`, runs it and returns the finished process.
    mtd const run(module: *const IrModule, options: NativeOptions, arguments: [..] const string = [])->Env.Process
    {
        let check = verifyModule(module)
        Swag.require(check.isValid(), check.message.toString())
        let bytes = expect buildNative(module, options)
        let file  = .add("program", bytes.toSlice())
        return expect Env.runProcess(file.toString(), arguments)
    }
}

// Runs a module once in a directory of its own.
func runNative(module: *const IrModule, options: NativeOptions, arguments: [..] const string = [])->Env.Process
{
    let directory = ElfDirectory.create()
    return directory.run(module, options, arguments)
}

// Runs a compiled program in a directory of its own, and returns the finished process.
func runCompiled(program: *const CompiledProgram)->Env.Process
{
    let directory = ElfDirectory.create()
    return expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
}
