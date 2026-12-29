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

// A mistake of the setup is reported where it stands.
#test
{
    var work: DriverWorkspace
    work.add("m/src/a.swg", "#main {}\n")
    work.add("m/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendMath = .None\n}\n")
    let wrong = work.run("sema -mf m")
    Swag.require(Utf8.contains(cast([..] const u8, wrong), "m/module.swg:4:9-20: error[sema_err_unknown_symbol]"), wrong.toString())
    work.add("m/module.swg", "#run\n{\n    var cfg = Swag.compiler().getBuildCfg()\n    cfg = null\n    Swag.panic(\"no setup\")\n}\n")
    let stopped = work.run("sema -mf m")
    Swag.require(Utf8.contains(cast([..] const u8, stopped), "m/module.swg:5:"), stopped.toString())
    Swag.require(Utf8.contains(cast([..] const u8, stopped), "no setup"), stopped.toString())
}

// The setup is a program: it can compute what it chooses, print, and depend on the tags of the command.
#test
{
    const Source = """
        func chosen(first: bool)->string => first ? "First" : "Second"
        #static if #hastag("wrong")
        {
        #error("this tag is wrong")
        }
        #run
        {
        with let cfg = unwrap Swag.compiler().getBuildCfg()
        {
        .backendKind     = .Executable
        .moduleNamespace = chosen(#gettag("count", s32, 0) == 3)
        for i in 2 { .moduleVersion += i }
        if not #hastag("quiet") { Swag.print("version ", .moduleVersion, "\\n") }
        }
        }

        """
    var work: DriverWorkspace
    work.add("m/module.swg", Source)
    work.add("m/src/a.swg", "func who()->string => \"\"\n#main { Swag.print(#fullnameof(who), \" \", #gettag(\"name\", string, \"none\"), \"\\n\") }\n")
    let first = work.run("run -mf m --tag count=3 --tag name:string=swag")
    Swag.require(Utf8.contains(cast([..] const u8, first), "version 1\n"), first.toString())
    Swag.require(Utf8.contains(cast([..] const u8, first), "First.who swag\n"), first.toString())
    let second = work.run("run -mf m --tag quiet --tag count=0x04")
    Swag.require(not Utf8.contains(cast([..] const u8, second), "version"), second.toString())
    Swag.require(Utf8.contains(cast([..] const u8, second), "Second.who none\n"), second.toString())
    let wrong = work.run("sema -mf m --tag wrong")
    Swag.require(Utf8.contains(cast([..] const u8, wrong), "this tag is wrong"), wrong.toString())
}

// A tag that has no meaning is refused.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#main {}\n")
    for item in [("=1", "cmd_err_tag_missing_name"),
                 ("a=", "cmd_err_tag_missing_value"),
                 ("a=word", "cmd_err_tag_untyped_value_invalid"),
                 ("a=3000000000", "cmd_err_tag_int_out_of_range"),
                 ("a:u8=256", "cmd_err_tag_int_out_of_range"),
                 ("a:u8=-1", "cmd_err_tag_int_negative_unsigned"),
                 ("a=1__2", "cmd_err_tag_untyped_value_invalid"),
                 ("a:u8=1_", "cmd_err_tag_int_invalid_literal"),
                 ("a:u8=_1", "cmd_err_tag_int_invalid_literal"),
                 ("a:u8=0x1__2", "cmd_err_tag_int_invalid_literal"),
                 ("a:f64=1__2.5", "cmd_err_tag_float_invalid_literal"),
                 ("a:f64=1_.5", "cmd_err_tag_float_invalid_literal"),
                 ("a:u8=0b12", "cmd_err_tag_int_invalid_digit_base"),
                 ("a:u64=99999999999999999999", "cmd_err_tag_int_too_large"),
                 ("a:bool=1", "cmd_err_tag_bool_invalid"),
                 ("a:f32=x", "cmd_err_tag_float_invalid_literal"),
                 ("a:rune=x", "cmd_err_tag_type_unsupported"),
                 ("Swag.AllocatorSafety=1", "cmd_err_tag_capability_value")]
    {
        let text = work.run(Format.toString("sema -f a.swg --tag %", item.item0))
        Swag.require(Utf8.contains(cast([..] const u8, text), Format.toString("error[%]", item.item1).toString()), text.toString())
    }

    work.add("b.swg", "#main { Swag.print(#gettag(\"a\", s8, 0), \" \", #gettag(\"b\", f32, 0), \" \", #gettag(\"c\", u64, 0), \" \", #hastag(\"d\"), \"\\n\") }\n")
    let read = work.run("run -f b.swg --tag a:s8=-128 --tag b:f32=1.5 --tag c:u64=0xFFFF_FFFF_FFFF_FFFF")
    Swag.require(Utf8.contains(cast([..] const u8, read), "-128 1.50000000 18446744073709551615 false\n"), read.toString())
}

// The imports of a setup depend on the system that the module is made for.
#test
{
    var work: DriverWorkspace
    work.add("m/src/a.swg", "#main {}\n")

    // Only the block of this system counts.
    work.add("m/module.swg", "#static if #os == Swag.TargetOs.Windows\n{\n    #import(\"win\")\n}\nelse\n{\n    #import(\"lin\")\n}\n")
    for system in ["windows", "linux"]
    {
        let actual = work.run(Format.toString("sema -mf m --os %", system))
        let bytes  = cast([..] const u8, actual)
        Swag.require(Utf8.contains(bytes, "error[cmd_err_module_import_missing]"), actual.toString())
        Swag.require(Utf8.contains(bytes, system == "windows" ? "'win'" : "'lin'"), actual.toString())
    }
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

// Each source of a module writes the `using` whose names it takes.
//
// A source can hold an `impl` that uses the private methods of the type. The rest of the module cannot.
#test
{
    const Project = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"
    var work: DriverWorkspace
    work.add("w/modules/one/module.swg", Project)
    work.add("w/modules/one/src/a.swg", "using Lib\nstruct S { n: s32 }\nprivate impl S { mtd one()->s32 => .n + value() }\n")
    work.add("w/modules/one/src/b.swg", "using Lib\nimpl S { mtd all()->s32 => .one() * 10 + value() }\nnamespace Lib { func value()->s32 => 4 }\n")
    work.add("w/modules/one/src/c.txt", "abc")
    work.add("w/modules/one/src/d.swg", "#main { var s = S{1}\n    const C = #include(\"c.txt\")\n    Swag.print(s.all(), C.count, C[2], \"\\n\") }\n")
    let actual = work.run("run -w w -m one")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "54399\nrun ok: jit\n"), actual.toString())

    work.add("w/modules/one/src/d.swg", "#main { var s = S{1}\n    Swag.print(s.one()) }\n")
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
        let source = Format.toString("#main {}\n#test { Swag.print(\"%\\n\")\n    Swag.require(% == 1) }\npublic func bad!{T}(x: T)->T => x + 1\n%", Names[i to i], i == 5 ? "2" : "1", body)
        work.add(String.join("", folder, "/module.swg"), i ? "#import(\"a\")\n" : Setup)
        work.add(String.join("", folder, "/src/a.swg"), source)
    }

    for command in ["sema -w w", "test -w w"]
    {
        let expected = work.run(Format.toString("% -j 1", command))
        let isTest   = command[0] == 't'
        Swag.require(Utf8.contains(cast([..] const u8, expected), isTest ? "module error: f" : "module ok: h"), expected.toString())
        Swag.require(not isTest or not Utf8.contains(cast([..] const u8, expected), "module ok: g"), expected.toString())
        for _ in 8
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

// Without a kind in its setup, a module is a program. The setup also chooses whether floats are contracted.
#test
{
    var work: DriverWorkspace
    work.add("m/src/a.swg", "#[Swag.NoInline]\nfunc mix(a, b, c: f64)->f64 => a * b + c\nvar tenth = 0.1_f64\n#main { Swag.print(mix(tenth, 10, -1) != 0, \"\\n\") }\n")
    for fused in [true, false]
    {
        let setup = Format.toString("#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backend.math.fma = %\n}\n", fused)
        work.add("m/module.swg", setup)
        let built = work.run("build -mf m -bc devmode")
        Swag.require(Utf8.contains(cast([..] const u8, built), "functions, m"), built.toString())
        let read = work.run("run -mf m -bc devmode")
        Swag.require(Utf8.contains(cast([..] const u8, read), Format.toString("%\nrun ok", fused).toString()), read.toString())
    }
}

// The setup describes a program of Windows. Its icon is beside it, and a mistake in it is reported.
#test
{
    var work: DriverWorkspace
    work.add("m/src/a.swg", "#main {}\n")
    work.add("m/a.ico", "nothing")
    work.add("m/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.resAppIcoFileName = \"a.ico\"\n}\n")
    let refused = work.run("build -mf m -bc devmode --os windows")
    Swag.require(Utf8.contains(cast([..] const u8, refused), "error[cmd_err_link_resource_invalid]: cannot use resource"), refused.toString())
    Swag.require(Utf8.contains(cast([..] const u8, refused), "file is not a Windows icon"), refused.toString())

    work.add("m/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.resAppIcoFileName = \"b.ico\"\n}\n")
    let missing = work.run("build -mf m -bc devmode --os windows")
    Swag.require(Utf8.contains(cast([..] const u8, missing), "error[cmd_err_link_resource_read_failed]: cannot read resource"), missing.toString())

    // Without a console, the system is asked for a window.
    work.add("m/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendSubKind = .Default\n    cfg.resAppName = \"Name\"\n}\n")
    let built = work.run("build -mf m -bc devmode --os windows -od o")
    Swag.require(Utf8.contains(cast([..] const u8, built), "m.exe"), built.toString())
    let bytes = expect File.readAllBytes(Path.combine(work.directory, "o/m.exe"))
    let file  = PeReader.openImage(bytes.toSlice())
    Swag.require(file.read!{u16}(file.optional() + 68) == 2 and file.directory(2).size > 0)
}

// The error of a `#run` names the function of the other system that it calls.
#test
{
    var work: DriverWorkspace
    if #os == Swag.TargetOs.Windows
    {
        return
    }

    work.add("m/src/a.swg", "#[Swag.Foreign(\"kernel32\", callconv: Swag.CallConv.C)]\nfunc GetTickCount()->u32\nconst Ticks: u32 = #run GetTickCount()\n#main { Swag.print(Ticks) }\n")
    let refused = work.run("build -d m/src -bc devmode --os windows -od o")
    Swag.require(Utf8.contains(cast([..] const u8, refused), "'GetTickCount'"), refused.toString())
}

// A shared library for Windows comes with the archive that other linkers read.
#test
{
    var work: DriverWorkspace
    work.add("m/src/a.swg", "#global public\n#[Swag.CallingConvention(.C)]\nfunc addTwo(x: s32)->s32 => x + 2\n")
    let built = work.run("build -d m/src -ak shared-library -n lib -bc devmode --os windows -od o")
    let bytes = catch File.readAllBytes(Path.combine(work.directory, "o/lib.lib")) { Swag.panic(built.toString(), #curlocation) }
    Swag.require(Utf8.contains(bytes.toSlice(), cast([..] const u8, "\0addTwo\0")))

    // Only `--debug` describes it to a debugger.
    Swag.require(not work.has("o/lib.pdb"))
    discard work.run("build -d m/src -ak shared-library -n shown -bc devmode --debug --os windows -od o")
    Swag.require(work.has("o/shown.dll") and work.has("o/shown.pdb"))
}

// The errors that a source expects leave the tests that they do not reach, and a test can expect to stop.
#test
{
    var work: DriverWorkspace
    work.add("t/a.swg",
             """
                 func wrong()->s32 => "a"     // swc-expected-error {{sema_err_cannot_cast}}
                 #test { discard wrong() }
                 #test { Swag.print(#module) }
                 func fails() { Swag.assert(false) }     // swc-expected-error {{sema_err_assert_failed}}
                 #test { fails() }

                 """)
    let found = work.run("test -d t -bc devmode")
    Swag.require(Utf8.contains(cast([..] const u8, found), "jit ok: 2 passed"), found.toString())
    Swag.require(Utf8.contains(cast([..] const u8, found), "\nT[swag.test]"), found.toString())
    let named = work.run("test -d t -bc devmode --module-namespace Other")
    Swag.require(Utf8.contains(cast([..] const u8, named), "\nOther[swag.test]"), named.toString())

    work.add("u/a.swg", "#test {}     // swc-expected-error {{safety_err_runtime}}\n")
    let missing = work.run("test -d u -bc devmode")
    Swag.require(Utf8.contains(cast([..] const u8, missing), "unittest_err_not_raised"), missing.toString())
}

// What a source hides is unknown to the others. The message tells who hides it only inside a namespace.
#test
{
    var work: DriverWorkspace
    work.add("m/module.swg", Setup)
    work.add("m/src/a.swg", "private const Hidden = 1\nfunc one()->s32 => Hidden\n")
    work.add("m/src/b.swg", "#main { discard one()\n    discard Hidden }\n")
    let outside = work.run("sema -mf m")
    Swag.require(Utf8.contains(cast([..] const u8, outside), "error[sema_err_unknown_symbol]: unknown name 'Hidden'"), outside.toString())

    work.add("m/src/a.swg", "namespace N { private const Hidden = 1\n    func one()->s32 => Hidden }\n")
    work.add("m/src/b.swg", "#main { discard N.one()\n    discard N.Hidden }\n")
    let inside = work.run("sema -mf m")
    Swag.require(Utf8.contains(cast([..] const u8, inside), "error[sema_err_symbol_private]: 'Hidden' is private to file 'a.swg'"), inside.toString())
}

// A foreign function that is refused does not make the tests of the other sources look for its library.
#test
{
    var work: DriverWorkspace
    work.add("m/module.swg", Setup)
    work.add("m/src/a.swg",
             "#[Swag.Foreign(\"missing\", callconv: cast(Swag.CallConv, 255))]     // swc-expected-error {{sema_err_foreign_invalid_callconv}}\nfunc wrong()\n")
    work.add("m/src/b.swg", "#test { Swag.require(true) }\n")
    let tested = work.run("test -mf m")
    Swag.require(Utf8.contains(cast([..] const u8, tested), "test ok: 1 passed\n"), tested.toString())
}
