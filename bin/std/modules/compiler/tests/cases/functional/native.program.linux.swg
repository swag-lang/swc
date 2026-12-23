#global if #os == Swag.TargetOs.Linux
#global private

using Core

const Libc: [1] HostOrigin = [{"Libc.getpid", {null, "libc.so.6"}}]

func requireRefused(sources: [..] const LoweringSource, options: ProgramOptions, message: string)
{
    discard catch compileProgram(sources, options) as e
    {
        let refusal = expect cast(Errors.BadParameterError, e)
        let found   = refusal.message orelse ""
        Swag.require(found == message, found)
        return
    }

    Swag.require(false, message)
}

// A program prints what the interpreter prints, and needs no library.
#test
{
    const Source = """
        func fib(n: u64)->u64 => n < 2 ? n : fib(n - 1) + fib(n - 2)
        #init { Swag.print("init\\n") }
        #main
        {
            var x = 0.1
            for i in 30
            {
                x = x * 7.3 + 0.123456789
                Swag.print(fib(i), " ", x, " ", -x, " ", Swag.round(x), " ", i % 2 == 0, "\\n")
            }
        }
        """

    let parsed    = ParsedSources.from([Source])
    let directory = ElfDirectory.create()
    let expected  = interpretProgram(Source, .None)
    for level in OptimizationLevel
    {
        let program = expect compileProgram(parsed.sources.toSlice(), {level: level})
        Swag.require(program.errorCount == 0)
        let elf = ElfReader.open(program.bytes.toSlice(), 2)
        Swag.require(elf.find(".interp") == 0)
        let file    = directory.add("program", program.bytes.toSlice())
        let process = expect Env.runProcess(file.toString())
        Swag.require(process.exitCode() == 0 and process.standardError().count == 0)
        Swag.require(process.standardOutput() == Format.toString("init\n%", expected.output))
    }
}

// The least signed integer is the last float that has all its digits.
#test
{
    let parsed    = ParsedSources.from(["#main { var x = -9223372036854775808.0; Swag.print(x, x * 2) }"])
    let program   = expect compileProgram(parsed.sources.toSlice())
    let directory = ElfDirectory.create()
    let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
    Swag.require(process.standardOutput() == "-9223372036854775808.0-1.8446744073709552e+19", process.standardOutput())
}

// A mistake ends the process with its place, in a program of several sources.
#test
{
    let parsed    = ParsedSources.from(["#main\n{\n    Swag.print(\"start\")\n    check(3)\n}\n", "func check(x: s32)\n{\n    for i in x + 1\n    {\n        Swag.assert(i != x)\n    }\n}\n"])
    let program   = expect compileProgram(parsed.sources.toSlice(), {level: .Fast})
    let directory = ElfDirectory.create()
    let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
    Swag.require(process.exitCode() == 102)
    Swag.require(process.standardOutput() == "start")
    Swag.require(process.standardError() == "b.swg:5:14: error: assertion does not hold\n", process.standardError())
}

// The tests run in place of `#main`, and the functions of the host come from where the options say.
#test
{
    let parsed    = ParsedSources.from(["namespace Libc { func getpid()->s32; func mine()->s64; }", """
        #main { Swag.print("main") }
        #test { Swag.print("test ", Libc.getpid() == cast(s32, Libc.mine())) }
        #drop { Swag.print(" drop") }
        """], 1)
    let hosts     = [Libc[0], HostOrigin{"Libc.mine", {systemCall: 39}}]
    let program   = expect compileProgram(parsed.sources.toSlice(), {isTest: true, hosts: hosts})
    let directory = ElfDirectory.create()
    let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
    Swag.require(process.standardOutput() == "test true drop", process.standardOutput())
    requireRefused(parsed.sources.toSlice(), {isTest: true, hosts: Libc}, "the host function `Libc.mine` has no library")
}

// A program calls the shared libraries that its foreign functions name, and what it writes through
// the streams of the C library leaves them when it ends.
#test
{
    let parsed    = ParsedSources.from(["""
        #[Swag.Foreign(module: "libc.so.6", callconv: .C)]
        func printf(format: [*] const u8, args: ...)->s32
        #[Swag.Foreign(module: "libm.so.6", callconv: .C)]
        func hypot(x, y: f64)->f64
        #main { discard printf("%d %.1f %s".buffer, 7, hypot(3, 4), "end".buffer) }
        """])
    let directory = ElfDirectory.create()
    for level in OptimizationLevel
    {
        let program = expect compileProgram(parsed.sources.toSlice(), {level: level})
        Swag.require(program.errorCount == 0)
        let process = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
        Swag.require(process.exitCode() == 0)
        Swag.require(process.standardOutput() == "7 5.0 end", process.standardOutput())
    }
}

// The errors of the sources go to their units, and a program needs a `#main`.
#test
{
    let wrong = ParsedSources.from(["#main { unknown() }"])
    let none  = expect compileProgram(wrong.sources.toSlice())
    Swag.require(none.errorCount == 1 and none.bytes.isEmpty() and wrong.units[0].diagnostics.errorCount == 1)

    let empty = ParsedSources.from(["#test {}"])
    requireRefused(empty.sources.toSlice(), {}, "the program has no `#main`")
}

// The entry of a program can end with a system call.
#test
{
    var module: IrModule
    addHost(ref module, "leave", null, .Void, [.I32])
    addHost(ref module, "half", null, .I64, [.F64])
    let b = IrWriter.start(ref module, "main", .I32)
    discard b.call(.CallIndirect, .I64, b.op(.HostAddress, .I64, 0), [b.integer(.I32, 9)])
    b.ret(b.integer(.I32, 1))

    var imports = [NativeImport{systemCall: 60}, NativeImport{}]
    let options = NativeOptions{output: .Executable, entry: 0, exit: 0, imports: imports}
    let process = runNative(ref module, options)
    Swag.require(process.exitCode() == 9)

    imports[1].systemCall = 1
    discard catch buildNative(ref module, options) as e
    {
        let refusal = expect cast(Errors.BadParameterError, e)
        Swag.require((refusal.message orelse "") == "the host function `half` does not have the signature of a system call")
        return
    }

    Swag.require(false)
}
