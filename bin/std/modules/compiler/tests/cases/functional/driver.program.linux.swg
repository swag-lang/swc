#global if #os == Swag.TargetOs.Linux
#global private

using Core

// The program that `build` writes runs alone, and its panic ends it as the one of `swc`.
#test
{
    var work: DriverWorkspace
    work.add("ok.swg", "#main { Swag.print(\"built\\n\") }\n")
    work.add("stop.swg", "#test\n{\n    Swag.require(false)\n}\n")
    let built = work.run("build -f ok.swg -od out")
    Swag.require(Utf8.contains(cast([..] const u8, built), "command ok: build ok.swg, devmode\nexit 0\n"), built.toString())
    let process = expect Env.runProcess(Path.combine(work.directory, "out/ok"))
    Swag.require(process.exitCode() == 0 and process.standardOutput() == "built\n")

    // A second build replaces the file.
    work.require("run -f ok.swg -od out -e native -s", "built\nexit 0\n")

    let stopped = work.run("test -f stop.swg -od out -e native")
    Swag.require(Utf8.contains(cast([..] const u8, stopped), "exited with code 102 (0x00000066)"), stopped.toString())
}

// A source without `#main` makes a library and an object, but no executable.
#test
{
    var work: DriverWorkspace
    work.add("lib.swg", "#global public\nfunc add(a, b: s32)->s32 => a + b\n")
    let refused = work.run("build -f lib.swg -od out")
    Swag.require(Utf8.contains(cast([..] const u8, refused), "error[cmd_err_native_main_missing]: "), refused.toString())
    for kind in ["shared-library", "object"]
    {
        let actual = work.run(Format.toString("build -f lib.swg -ak % -od out", kind))
        Swag.require(Utf8.contains(cast([..] const u8, actual), "exit 0\n"), actual.toString())
    }

    Swag.require(File.exists(Path.combine(work.directory, "out/lib.so")))
    Swag.require(File.exists(Path.combine(work.directory, "out/lib.o")))
}
