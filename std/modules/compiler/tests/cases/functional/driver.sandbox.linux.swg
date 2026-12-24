#global if #os == Swag.TargetOs.Linux
#global private

using Core

private const Setup = "#import(\"core\", location: \"swag@std\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"

// Returns the directory that holds the runtime and the library of this repository.
private func rootOfSources()->String
{
    var result = String.from(unwrap #curlocation.fileName)
    for 7
    {
        result = Path.directoryName(result.toString()) orelse ""
    }

    return result
}

// The tests of a module cannot reach the machine, whatever runs them, and its `#main` is as it is outside.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/m/module.swg", Setup)
    work.add("w/modules/m/src/a.swg", "using Core\n#main { Swag.print(\"main \", Env.isSandboxed(), \" \", Swag.args().count, \"\\n\") }\n")
    let outside = Path.combine(work.directory, "escaped")
    let test    = Format.toString("using Core\nconst Outside = \"%\"\n", outside)
    work.add("w/modules/m/tests/t.swg", String.join(test, """
#[Swag.TestTag("integration.x")]
#test
{
    var isRefused: bool
    catch File.writeAllText(Outside, "x") { isRefused = true }
    let file = Path.combine(Env.getSpecialDirectory(.Temp), "kept.txt")
    expect File.writeAllText(file, "x")
    Swag.print("test ", Env.isSandboxed(), " ", isRefused, " ", Env.isInsideSandbox(file), "\\n")

    // The first version of the function that makes a condition refuses the clock of an event.
    var event = Sync.Event.create()
    event.signal()
    event.wait()
    for argument in Swag.args()[1 to]
    {
        let equal = Utf8.indexOf(argument, "=")
        Swag.print("argument ", equal == Swag.U64.Max ? argument : argument[until equal], "\\n")
    }
}
"""))

    // This process can be isolated too, in a directory with the same number.
    let kept = Path.combine(Env.getSpecialDirectory(.Temp), "swc-kept.txt")
    expect File.writeAllText(kept, "kept")
    defer expect File.delete(kept)

    work.root = rootOfSources()
    for engine in ["interpreter", "jit", "native"]
    {
        let actual = work.run(Format.toString("test -w w -od out --test-tag integration.x --engine %", engine))
        let bytes  = cast([..] const u8, actual)
        Swag.require(Utf8.contains(bytes, "test true true true\nargument swag.test\nargument swag.test-tag\nargument swag.sandbox\nargument swag.sandbox.corpus\n"), actual.toString())
        Swag.require(Utf8.contains(bytes, "exit 0\n"), actual.toString())
        Swag.require(File.exists(kept) and not work.has("escaped"))
    }

    let actual = work.run("run -w w")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "main false 1\n"), actual.toString())
}

// No test runs when the library does not isolate them.
#test
{
    var work: DriverWorkspace
    work.root = "tree"
    work.add("tree/std/modules/core/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .SharedLibrary\n}\n")
    work.add("tree/std/modules/core/src/a.swg", "#global public\nfunc three()->s32 => 3\n")
    work.add("w/modules/m/module.swg", Setup)
    work.add("w/modules/m/tests/t.swg", "#test { Swag.print(\"ran \", Core.three(), \"\\n\") }\n")
    for engine in ["interpreter", "jit"]
    {
        let actual = work.run(Format.toString("test -w w --engine %", engine))
        let bytes  = cast([..] const u8, actual)
        Swag.require(Utf8.contains(bytes, "error[cmd_err_program_not_loaded]: the tests do not run: the program is not isolated from the machine\n"), actual.toString())
        Swag.require(not Utf8.contains(bytes, "ran 3") and Utf8.contains(bytes, "exit 5\n"), actual.toString())
    }
}

// A file of tests that someone starts by hand runs its `#main`, as the program does.
#test
{
    var work: DriverWorkspace
    work.add("t.swg", "#test { Swag.print(\"tests\\n\") }\n#main { Swag.print(\"main\\n\") }\n")
    let built = work.run("build -f t.swg -ak test -od out")
    Swag.require(Utf8.contains(cast([..] const u8, built), "exit 0\n"), built.toString())
    let path  = Path.combine(work.directory, "out/t.test")
    let alone = expect Env.runProcess(path)
    Swag.require(alone.exitCode() == 0 and alone.standardOutput() == "main\n", alone.standardOutput())
    let asked = expect Env.runProcess(Env.StartInfo{fileName: path, arguments: ["swag.test"], standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(asked.exitCode() == 0 and asked.standardOutput() == "[swag.test] event=start executed=0 failed=0 name=t.swg:1\ntests\n[swag.test] event=pass executed=1 failed=0 name=t.swg:1\n[swag.test] executed=1 failed=0\n", asked.standardOutput())
}
