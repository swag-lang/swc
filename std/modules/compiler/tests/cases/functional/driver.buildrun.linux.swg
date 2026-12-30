#global if #os == Swag.TargetOs.Linux
#global private

using Core

private const Setup = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .%\n    cfg.moduleNamespace = \"%\"\n}\n"

// Builds `source` in both configurations, and returns what each program prints.
private func requirePrinted(source, expected: string, loc = #callerlocation)
{
    for config in ["devmode", "release"]
    {
        var work: DriverWorkspace
        work.add("a.swg", source)
        let built = work.run(Format.toString("build -f a.swg -od out -bc %", config))
        Swag.require(Utf8.contains(cast([..] const u8, built), "exit 0\n"), built.toString(), loc)
        let process = expect Env.runProcess(Path.combine(work.directory, "out/a"))
        Swag.require(process.exitCode() == 0 and process.standardOutput() == expected, process.standardOutput(), loc)
    }
}

// A `#run` runs once, when the program is built, and not each time the program starts.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#run { Swag.print(\"built\\n\") }\n#main { Swag.print(\"started\\n\") }\n")
    let built = work.run("build -f a.swg -od out")
    Swag.require(Utf8.startsWith(cast([..] const u8, built), "built\n"), built.toString())
    let process = expect Env.runProcess(Path.combine(work.directory, "out/a"))
    Swag.require(process.standardOutput() == "started\n", process.standardOutput())
}

// What it writes in a variable is in the file, also the address of another variable, of a function and of a text.
#test
{
    const Source = #raw """

        struct Pair { a: s32 = 3, next: maybe *Pair, f: maybe func()->s32, name: maybe string }
        func seven()->s32 => 7
        var count: s32 = 4
        var part:  maybe [..] s32
        var items: [3] s32
        var pairs: [2] Pair
        var text:  maybe string
        var place: maybe *s32
        var kept:  s32 = 5
        #run
        {
        items              = [1, 2, 3]
        part               = items[0 to 1]
        count             += 1
        place              = ref count
        pairs[0].next      = ref pairs[1]
        pairs[1].a         = 9
        pairs[1].f         = ref seven
        pairs[1].name      = "abc"
        text               = "txt"
        }
        #main
        {
        items[1] = 8
        count   += 1
        let next = unwrap pairs[0].next
        Swag.print(count, " ", deref unwrap place, " ", (unwrap part)[1], " ", (unwrap part).count, " ")
        Swag.print(next.a, " ", (unwrap next.f)(), " ", unwrap next.name, " ", unwrap text, " ", pairs[0].a, " ", kept, "\n")
        }

        """
    requirePrinted(Source, "6 6 8 2 9 7 abc txt 3 5\n")
}

// One that is long to run ends all the same.
#test
{
    const Source = #raw """

        var total: u64
        #run
        {
        for i in 100_000_000_u64
        {
        total *= #wrap 3
        total += #wrap i
        }
        }
        #main { Swag.print(total != 0, "\n") }

        """
    requirePrinted(Source, "true\n")
}

// The `#run` of a module writes in its variables for those that import it too. Its `#init` runs before the `#run` of
// another module that needs it.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/lib/module.swg", Format.toString(Setup, "SharedLibrary", "Lib"))
    work.add("w/modules/app/module.swg", String.join("#import(\"lib\")\n", Format.toString(Setup, "Executable", "App")))
    work.add("w/modules/lib/src/a.swg", #raw """

        private var g_Table: [4] s32
        private var g_Other: s32
        #run { for i in 4 { g_Table[i] = cast(s32, i) * 10 } }
        #init { g_Other = g_Table[3] + 1 }
        public func table(i: u64)->s32 => g_Table[i]
        public func other()->s32       => g_Other

        """)
    work.add("w/modules/app/src/a.swg", #raw """

        var sum: s32
        #run { sum = Lib.table(1) + Lib.table(2) + Lib.other() }
        #main { Swag.print("sum ", sum, " ", Lib.table(3), " ", Lib.other(), "\n") }

        """)
    for engine in ["jit", "native"]
    {
        let actual = work.run(Format.toString("run -w w -m app -od out -e %", engine))
        Swag.require(Utf8.contains(cast([..] const u8, actual), "sum 61 30 31\n"), actual.toString())
    }
}

// Every expression evaluated at compile time finds the modules that it uses as the program does: a constant, an
// `#assert`, a default value, the size of an array. A module does not start before its own expressions.
#test
{
    const Library = #raw """

        private var g_Table: [4] s32
        private var g_Made  = 5
        private var g_Last  = 1
        private var g_Alone = 9
        #run { for i in 4 { g_Table[i] = cast(s32, i) * 10 } }
        #init { g_Made = g_Table[2] + 1 }
        #premain { g_Last = g_Made + 1 }
        public func made()->s32  => g_Made
        public func last()->s32  => g_Last
        public func alone()->s32 => g_Alone
        #[Swag.ConstExpr]
        public func constant()->s32 => g_Made
        public const Own = #run made()

        """
    const Other = #raw """

        private var g_Sum = 2
        private var g_Ran = 3
        #run { g_Ran = Lib.made() + g_Sum }
        #init { g_Sum = Lib.made() + 100 }
        public func sum()->s32 => g_Sum
        public func ran()->s32 => g_Ran
        public const Before = #run sum()
        public const Below  = #run Lib.last()

        """
    const Program = #raw """

        const Made: s32 = #run Lib.made()
        const Constant  = Lib.constant()
        const Deep      = #run Other.sum()
        #assert(Made == 21 and Constant == 21 and Deep == 121)
        #assert(#run Lib.last() == 22)
        #assert(#run Lib.alone() == 9)
        #assert(#run Other.ran() == 23)
        #assert(Lib.Own == 5 and Other.Before == 2 and Other.Below == 22)
        func given(x: s32 = #run Lib.made())->s32 => x
        var items: [#run cast(u64, Lib.made())] u8
        #main
        {
        const Local = #run { let x = Other.sum()
            return x + 1 }
        #static if #run Lib.made() == 21 { Swag.print("started ") }
        Swag.print(given(), " ", #sizeof(items), " ", Local, " ", Lib.made(), " ", Other.sum(), " ", Other.ran(), "\n")
        }

        """
    var work: DriverWorkspace
    work.add("w/modules/lib/module.swg", Format.toString(Setup, "SharedLibrary", "Lib"))
    work.add("w/modules/other/module.swg", String.join("#import(\"lib\")\n", Format.toString(Setup, "SharedLibrary", "Other")))
    work.add("w/modules/app/module.swg", String.join("#import(\"lib\")\n#import(\"other\")\n", Format.toString(Setup, "Executable", "App")))
    work.add("w/modules/lib/src/a.swg", Library)
    work.add("w/modules/other/src/a.swg", Other)
    work.add("w/modules/app/src/a.swg", Program)
    for engine in ["jit", "native"]
    {
        for config in ["devmode", "release"]
        {
            let actual = work.run(Format.toString("run -w w -m app -od out -e % -bc %", engine, config))
            Swag.require(Utf8.contains(cast([..] const u8, actual), "started 21 21 122 21 121 23\n"), actual.toString())
        }
    }

    // The same for another system, whose compiler only interprets.
    let other = work.run("build -w w -m app -od windows --os windows")
    Swag.require(Utf8.contains(cast([..] const u8, other), "exit 0\n"), other.toString())
}

// A module that needs a library to start has no value on a system without it: what uses one is an error, and the rest
// of the program is not concerned.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/lib/module.swg", Format.toString(Setup, "SharedLibrary", "Lib"))
    work.add("w/modules/app/module.swg", String.join("#import(\"lib\")\n", Format.toString(Setup, "Executable", "App")))
    work.add("w/modules/lib/src/a.swg", #raw """

        #[Swag.Foreign("other.dll")]
        func other()->s32
        private var g_Made   = 5
        private var g_Asked  = 6
        private var g_Quiet  = 7
        #init { g_Made = 21 }
        #init { g_Asked = other() }
        public func made()->s32  => g_Made
        public func asked()->s32 => g_Asked
        public func quiet()->s32 => g_Quiet

        """)
    work.add("w/modules/app/src/a.swg", "#assert(#run Lib.made() == 21)\n#assert(#run Lib.quiet() == 7)\n#main {}\n")
    let good = work.run("build -w w -m app -od out --os windows")
    Swag.require(Utf8.contains(cast([..] const u8, good), "exit 0\n"), good.toString())
    work.add("w/modules/app/src/a.swg", "const Asked = #run Lib.asked()\nconst Made = #run Lib.made()\n#main { Swag.print(Asked, Made) }\n")
    let bad = work.run("build -w w -m app -od out --os windows")
    Swag.require(Utf8.contains(cast([..] const u8, bad), "1 error") and Utf8.contains(cast([..] const u8, bad), "g_Asked"), bad.toString())
}

// A library gives the public functions of the branches that the program takes.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/lib/module.swg", Format.toString(Setup, "SharedLibrary", "Lib"))
    work.add("w/modules/lib/src/a.swg", #raw """

        #static if #os == Swag.TargetOs.Linux
        {
        public func onLinux()->s32 => 21
        }
        else
        {
        public func onWindows()->s32 => 22
        }
        #static switch #sizeof(*void)
        {
        case 8: { public func onWide()->s32 => 23 }
        default: { public func onNarrow()->s32 => 24 }
        }

        """)
    let actual = work.run("build -w w -m lib -od out")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "command ok"), actual.toString())

    var library = expect NativeLibrary.load(Path.combine(work.directory, "out/lib.so"))
    defer library.close()
    let first  = library.symbol("onLinux")
    let second = library.symbol("onWide")
    Swag.require(first != null and second != null)
    Swag.require(cast(func()->s32, first)() + cast(func()->s32, second)() == 44)
    Swag.require(library.symbol("onWindows") == null and library.symbol("onNarrow") == null)
}

// The build of a library fails where its `#run` does.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/lib/module.swg", Format.toString(Setup, "SharedLibrary", "Lib"))
    work.add("w/modules/lib/src/a.swg", "struct Wrong { using base: Swag.BaseError }\nfunc check(x: s32) fail { if x != 3 { fail Wrong{} } }\n#run { expect check(3) }\n#run { expect check(4) }\n")
    let actual = work.run("build -w w -m lib -od out")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "w/modules/lib/src/a.swg:4:8-14: error[sema_err_compiler_panic]"), actual.toString())
    Swag.require(not Utf8.contains(cast([..] const u8, actual), "a.swg:3:"), actual.toString())
    Swag.require(not File.exists(Path.combine(work.directory, "out/lib.so")))
}

// A variable cannot keep the address of memory that ends with the evaluation.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "var place: maybe *s32\nvar room = 0\n#run\n{\n    var local = 3\n    place = cast(*s32, cast(u64, ref local))\n}\n#main { Swag.print(place != null, room) }\n")
    let actual = work.run("build -f a.swg -od out")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "a.swg:1:5-10: error[sema_err_constant_storage_not_static]"), actual.toString())
}

// An exported function can have the name of a function that the library imports.
#test
{
    var work: DriverWorkspace
    work.add("lib.swg", "#[Swag.Foreign(\"c\", callconv: .C)] func abs(x: s32)->s32\nnamespace Mine { public func abs(x: s32)->s32 => x * 2 }\npublic func both(x: s32)->s32 => abs(x) + Mine.abs(x)\n")
    let actual = work.run("build -f lib.swg -ak shared-library -od out")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "exit 0\n"), actual.toString())
}

// A test keeps the assertions of its module in release, but not those of the modules it imports, which are the ones
// that a program uses.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/lib/module.swg", Format.toString(Setup, "SharedLibrary", "Lib"))
    work.add("w/modules/app/module.swg", String.join("#import(\"lib\")\n", Format.toString(Setup, "Executable", "App")))
    work.add("w/modules/lib/src/a.swg", "public func half(x: s32)->s32 { Swag.assert(x & 1 == 0)\n    return x / 2 }\n")
    work.add("w/modules/app/src/a.swg", "#main {}\nfunc check(x: s32) { Swag.assert(x == 1) }\n#test { check(Lib.half(3)) }\n#test { check(Lib.half(4)) }\n")
    let release = work.run("test -w w -m app -bc release -od out")
    Swag.require(Utf8.contains(cast([..] const u8, release), "1 passed, 1 did not pass"), release.toString())
    Swag.require(Utf8.contains(cast([..] const u8, release), "app/src/a.swg:2:"), release.toString())
    let devmode = work.run("test -w w -m app -od out")
    Swag.require(Utf8.contains(cast([..] const u8, devmode), "lib/src/a.swg:1:"), devmode.toString())
}

// Renaming either file leaves both values and the emitted global unchanged.
#test
{
    const Shared = #raw """

        var counter: s32

        func bump(place: *s32, amount: s32)->s32
        {
            deref place += amount
            return deref place
        }

        #main { Swag.print(First, " ", Second, " ", counter, "\n") }

        """
    const First = "const First = #run bump(ref counter, 1)\n"
    const Second = #raw """

        const Second = #run
        {
            counter += 10
            return counter
        }

        """

    var work: DriverWorkspace
    work.add("first/a.swg", First)
    work.add("first/b.swg", Second)
    work.add("first/shared.swg", Shared)
    work.add("second/a.swg", Second)
    work.add("second/b.swg", First)
    work.add("second/shared.swg", Shared)
    work.require("run -d first -e native -bc release -s", "1 10 0\nexit 0\n")
    work.require("run -d second -e native -bc release -s", "1 10 0\nexit 0\n")
}
