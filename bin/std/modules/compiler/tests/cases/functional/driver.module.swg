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
    Swag.require(Utf8.contains(cast([..] const u8, built), #os == Swag.TargetOs.Windows ? ", m.dll\n" : ", m.so\n"), built.toString())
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

// The functions that a source gives to a type of another namespace see the names of the namespace of that source.
//
// What a source lends to itself comes before what the others lend to it.
#test
{
    const Project = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"
    var work: DriverWorkspace
    work.add("m/module.swg", Project)
    work.add("m/src/shape.swg", "#global namespace Shapes\nfunc size()->s32 => 1\nstruct Shape { n: s32 }\n")
    work.add("m/src/paint.swg", "#global namespace Paint\nusing Shapes\nfunc tint()->s32 => 2\nimpl Shapes.Shape { mtd paint()->s32 => .n + tint() }\n")
    work.add("m/src/other.swg", "#global namespace Other\nusing Paint\nfunc size()->s32 => 5\n")
    work.add("m/src/main.swg", "using Shapes\nfunc total()->s32 => size()\n#main { let shape = Shape{4}\n Swag.print(shape.paint(), total(), \"\\n\") }\n")
    let ran = work.run("run -mf m")
    Swag.require(Utf8.contains(cast([..] const u8, ran), "61\nrun ok: jit"), ran.toString())
}

// A module does not show its namespaces that have nothing for the others, so that they hide no name there.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/base/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.moduleNamespace = \"Base\"\n}\n")
    work.add("w/modules/base/src/a.swg", "namespace Shown { public func one()->s32 => 1 }\nnamespace Hidden { internal func two()->s32 => 2 }\n")
    work.add("w/modules/top/module.swg", "#import(\"base\")\n")
    work.add("w/modules/top/src/a.swg", "using Base\nfunc one()->s32 => Shown.one()\n")
    let shown = work.run("sema -w w -m top")
    Swag.require(Utf8.contains(cast([..] const u8, shown), "exit 0\n"), shown.toString())
    work.add("w/modules/top/src/a.swg", "using Base\nfunc two()->s32 => Hidden.two()\n")
    let hidden = work.run("sema -w w -m top")
    Swag.require(Utf8.contains(cast([..] const u8, hidden), "error[sema_err_unknown_symbol]: unknown name 'Hidden'"), hidden.toString())
}

// `test` takes the tests that the paths and the tags name, and those of a device only when they are named.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#test { Swag.print(\"plain\\n\") }\n#[Swag.TestTag(\"slow\")]\n#test { Swag.print(\"slow\\n\") }\n#[Swag.TestTag(\"integration.gpu\")]\n#test { Swag.print(\"device\\n\") }\n")
    work.add("b.swg", "#test { Swag.print(\"other\\n\") }\n")
    for item in [{command: "test -f a.swg -f b.swg", plain: true, slow: true, device: false, other: true},
                 {command: "test -f a.swg -f b.swg --test-tag !slow", plain: true, slow: false, device: false, other: true},
                 {command: "test -f a.swg -f b.swg --test-tag slow --test-tag integration.gpu", plain: false, slow: true, device: true, other: false},
                 {command: "test -f a.swg -f b.swg --test-file b.swg", plain: false, slow: false, device: false, other: true}]
    {
        let text   = work.run(item.command)
        let actual = cast([..] const u8, text)
        Swag.require(Utf8.contains(actual, "\nplain\n") == item.plain, text.toString())
        Swag.require(Utf8.contains(actual, "\nslow\n") == item.slow, text.toString())
        Swag.require(Utf8.contains(actual, "\ndevice\n") == item.device, text.toString())
        Swag.require(Utf8.contains(actual, "\nother\n") == item.other, text.toString())
    }
}

// The modules that several threads compile report the same thing in the same order, up to the first wrong one.
//
// What comes after the wrong module is given up at any time, so that the command runs several times.
#test
{
    const Names = "abcdefgh"
    var work: DriverWorkspace
    var body: String
    for i in 40
    {
        body.appendFormat("func sum%(x: s32)->s32 { var all = x\n for k in 9 { all += k }\n return all }\n", i)
    }

    for _, i in Names
    {
        let folder = Format.toString("w/modules/%", Names[i to i])
        let source = Format.toString("#main {}\n#test { Swag.print(\"%\\n\"); Swag.require(% == 1) }\npublic func bad!{T}(x: T)->T => x + 1\n%", Names[i to i], i == 5 ? "2" : "1", body)
        work.add(String.join("", folder, "/module.swg"), i ? "#import(\"a\")\n" : Setup)
        work.add(String.join("", folder, "/src/a.swg"), source)
    }

    for command in ["sema -w w", "test -w w"]
    {
        let expected = work.run(Format.toString("% -j 1", command))
        let isTest   = command[0] == 't'
        Swag.require(Utf8.contains(cast([..] const u8, expected), isTest ? "module error: f" : "module ok: h"), expected.toString())
        Swag.require(not isTest or not Utf8.contains(cast([..] const u8, expected), "module ok: g"), expected.toString())
        for 8
        {
            work.require(Format.toString("% -j 4", command), expected)
        }
    }

    // An error in a shared source is reported once, by the first module that sees it.
    work.add("w/modules/a/src/a.swg", "func (\n")
    let expected = work.run("sema -w w -j 1")
    Swag.require(Utf8.contains(cast([..] const u8, expected), "module error: a"), expected.toString())
    work.require("sema -w w -j 4", expected)
}
