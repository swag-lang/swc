#global private

using Core

private const Setup = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.moduleNamespace = \"Alpha\"\n    cfg.backendKind     = .Executable\n    cfg.genDoc.icon     = \"icon.svg\"\n}\n"

// A module is made of `src`, and of `tests` for the test command, without the data of the tests.
#test
{
    var work: DriverWorkspace
    work.add("m/module.swg", Setup)
    work.add("m/src/a.swg", "#main { Swag.print(\"main\\n\") }\nfunc one()->s32 => 1\n")
    work.add("m/tests/t.swg", "#test { Swag.require(one() == 1) }\n")
    work.add("m/tests/fixtures/bad.swg", "for\n")
    let ran = work.run("run -mf m")
    Swag.require(Utf8.contains(cast([..] const u8, ran), "sema ok: 1 file, "), ran.toString())
    Swag.require(Utf8.contains(cast([..] const u8, ran), "main\nrun ok: jit\ncommand ok: run m, devmode\nexit 0\n"), ran.toString())
    let tested = work.run("test -mf m")
    Swag.require(Utf8.contains(cast([..] const u8, tested), "sema ok: 2 files, "), tested.toString())
    Swag.require(Utf8.contains(cast([..] const u8, tested), "test ok: 1 passed\ncommand ok: test m, devmode\nexit 0\n"), tested.toString())
}

// The setup is read, not run: what it could compute is refused where it stands.
#test
{
    var work: DriverWorkspace
    work.add("m/src/a.swg", "#main {}\n")
    work.add("m/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendMath = .None\n}\n")
    work.require("sema -mf m", "m/module.swg:4:9-20: error[cmd_err_module_setup_not_supported]: this module setup is not supported yet by this compiler\n    cfg.backendMath = .None\nexit 1\n")

    // Only the block of this system counts.
    work.add("m/module.swg", "#static if #os == Swag.TargetOs.Windows\n{\n    #import(\"win\")\n}\nelse\n{\n    #import(\"lin\")\n}\n")
    let missing = #os == Swag.TargetOs.Windows ? "win" : "lin"
    let actual  = work.run("sema -mf m")
    let bytes   = cast([..] const u8, actual)
    Swag.require(Utf8.contains(bytes, "error[cmd_err_module_import_missing]"), actual.toString())
    Swag.require(Utf8.contains(bytes, missing), actual.toString())
}

// The modules of a workspace come after those that they import, whatever their names.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/a/module.swg", "#import(\"b\")\n")
    work.add("w/modules/a/src/a.swg", "")
    work.add("w/modules/b/module.swg", Setup)
    work.add("w/modules/b/src/b.swg", "#main {}\n")
    work.require("syntax -w w -m a", "syntax ok: 2 files\nmodule ok: b, 2 files\nsyntax ok: 2 files\nmodule ok: a, 2 files\nworkspace ok: w [a], 2 modules\ncommand ok: syntax w [a]\nexit 0\n")
    work.require("sema -w w -m d", "error[cmd_err_workspace_requested_module_missing]: workspace 'w' does not contain module 'd'\nworkspace error: w [d]\ncommand error: sema w [d], 1 error\nexit 5\n")
    work.add("w/modules/b/module.swg", "#import(\"a\")\n")
    work.require("sema -w w", "error[cmd_err_workspace_dependency_cycle]: workspace dependency cycle detected involving module 'a'\nworkspace error: w\ncommand error: sema w, 1 error\nexit 5\n")
}

// The kind of the file can depend on the command, and the checks of the configuration can change.
#test
{
    var work: DriverWorkspace
    work.add("m/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = #command == Swag.CompilerCommand.Test ? .Executable : .SharedLibrary\n    cfg.backendSubKind = .Default\n    cfg.safetyGuards |= .Assert\n}\n")
    work.add("m/src/a.swg", "public func check(x: s32) { Swag.assert(x == 1) }\n#main { check(2) }\n")
    let built = work.run("build -mf m -bc release")
    Swag.require(Utf8.contains(cast([..] const u8, built), ", m.so\n"), built.toString())
    let ran = work.run("run -mf m -bc release")
    Swag.require(Utf8.contains(cast([..] const u8, ran), "assertion does not hold"), ran.toString())
    work.add("m/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.safetyGuards = .None\n}\n")
    let unguarded = work.run("run -mf m -bc devmode")
    Swag.require(Utf8.contains(cast([..] const u8, unguarded), "run ok: jit\n"), unguarded.toString())
}

// Every source of a module sees the names that a `using` at the top of one of them lends.
//
// A source can hold an `impl` that uses the private methods of the type. The rest of the module cannot.
#test
{
    const Project = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"
    var work: DriverWorkspace
    work.add("w/modules/one/module.swg", Project)
    work.add("w/modules/one/src/a.swg", "using Lib\nstruct S { n: s32 }\nprivate impl S { mtd one()->s32 => .n + value() }\n")
    work.add("w/modules/one/src/b.swg", "impl S { mtd all()->s32 => .one() * 10 + value() }\nnamespace Lib { func value()->s32 => 4 }\n")
    work.add("w/modules/one/src/c.txt", "abc")
    work.add("w/modules/one/src/d.swg", "#main { var s = S{1}; const C = #include(\"c.txt\"); Swag.print(s.all(), C.count, C[2], \"\\n\") }\n")
    let actual = work.run("run -w w -m one")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "54399\nrun ok: jit\n"), actual.toString())

    work.add("w/modules/one/src/d.swg", "#main { var s = S{1}; Swag.print(s.one()) }\n")
    let refused = work.run("run -w w -m one")
    Swag.require(Utf8.contains(cast([..] const u8, refused), "error[sema_err_method_private]: method 'one' is private to 'S'"), refused.toString())
}

// A source whose `#global if` is false lends nothing, whatever its `using` names.
#test
{
    const Project = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"
    var work: DriverWorkspace
    work.add("w/modules/one/module.swg", Project)
    work.add("w/modules/one/src/a.swg", "#global if false\nusing Missing\nfunc a() { nothing() }\n")
    work.add("w/modules/one/src/b.swg", "#main { Swag.print(\"right\\n\") }\n")
    let actual = work.run("run -w w -m one")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "right\nrun ok: jit\n"), actual.toString())
}
