#global private

using Core

private const Library = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .SharedLibrary\n}\n"
private const Program = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n#import(\"beta\")\n"

// The module `alpha` needs `beta`, which needs `delta`.
private const Beta =
    """

               public func two()->s32 => 2
        public struct P
        {
           public x: s32
           y: s32
           private z: s32
           public readonly r: s32
        }
        public impl P
        {
           mtd sum()->s32 => .x + .y + .z + .r + hidden(0)
           internal mtd low()->s32 => .y
        }
        public struct Hiding { label: string }
        public enum Color { Red, Green }
        public func bigger!{T}(x: T)->T => hidden(x)
        func hidden!{T}(x: T)->T => x + 1
        private func own()->s32 => 1
        public func four()->s32 => own() + Delta.three()

        """

private func prepare(work: *DriverWorkspace, alpha: string)
{
    work.add("w/modules/alpha/module.swg", Program)
    work.add("w/modules/alpha/src/a.swg", alpha)
    work.add("w/modules/beta/module.swg", String.join(Library, "#import(\"delta\")\n"))
    work.add("w/modules/beta/src/b.swg", Beta)
    work.add("w/modules/delta/module.swg", Library)
    work.add("w/modules/delta/src/d.swg", "#global public\nfunc three()->s32 => 3\ninternal func inner()->s32 => 1\n")
}

private func requireError(alpha, expected: string, loc = #callerlocation)
{
    var work: DriverWorkspace
    prepare(ref work, alpha)
    let actual = work.run("sema -w w -m alpha")
    Swag.require(Utf8.contains(cast([..] const u8, actual), expected), actual.toString(), loc)
    Swag.require(Utf8.contains(cast([..] const u8, actual), "workspace error: w [alpha], 2/3 modules\n"), actual.toString(), loc)
}

// A program uses the public names of the modules that it needs, and of those behind them.
#test
{
    var work: DriverWorkspace
    prepare(ref work,
            """

                using Beta
                func f()->s32
                {
                   var p: P
                   p.x = Beta.two()
                   return p.sum() + two() + four() + Delta.three()
                }
                func color()->Beta.Color => .Green
                #main { Swag.print(f() == 12 and bigger(6) == 7 and color() == .Green ? "right\\n" : "wrong\\n") }

                """)
    for configuration in ["devmode", "release"]
    {
        let actual = work.run(Format.toString("run -w w -m alpha -bc %", configuration))
        Swag.require(Utf8.contains(cast([..] const u8, actual), "right\nrun ok: jit\nmodule ok: alpha, 3 files\nworkspace ok: w [alpha], 3 modules\n"), actual.toString())
    }
}

// The names that a module does not publish stay its own.
#test
{
    requireError("func f()->s32 => two()\n", "a.swg:1:18-21: error[sema_err_unknown_symbol]: unknown name 'two'")
    requireError("func f()->s32 => Beta.hidden(1)\n", "a.swg:1:23-29: error[sema_err_unknown_symbol]: namespace 'Beta' has no member 'hidden'")
    requireError("func f()->s32 => Beta.own()\n", "error[sema_err_unknown_symbol]: namespace 'Beta' has no member 'own'")
    requireError("func f()->s32 => Delta.inner()\n", "error[sema_err_unknown_symbol]: namespace 'Delta' has no member 'inner'")
    requireError("func f(p: *Beta.P)->s32 => p.y\n", "error[sema_err_field_internal]: field 'y' of 'P' is internal to the module that declares it")
    requireError("func f(p: *Beta.P)->s32 => p.z\n", "error[sema_err_field_private]: field 'z' is private to 'P'")
    requireError("func f(p: *Beta.P) { p.r = 1 }\n", "error[")
    requireError("func f()->Beta.P => Beta.P{y: 1}\n", "error[sema_err_struct_cast_field_access]: field 'y' of 'P' cannot be initialized here")
    requireError("func f(p: *Beta.P)->s32 => p.low()\n", "error[sema_err_unknown_public_member]: struct 'P' comes from another module and has no public member 'low'")

    // The field without a value is not named: the module cannot give it one.
    requireError("func f() { let h = Beta.Hiding{}\n    discard h }\n", "error[sema_err_type_requires_init]: type 'Hiding' needs complete initialization")

    // An `impl` in another module adds functions to a type, and opens nothing.
    requireError("impl Beta.P { mtd more()->s32 => .z }\nfunc f(p: *Beta.P)->s32 => p.more()\n", "error[sema_err_field_private]: field 'z' is private to 'P'")
    requireError("impl Beta.P { mtd more() { .r = 1 } }\nfunc f(p: *Beta.P) { p.more() }\n", "error[")
    requireError("using Alpha\nfunc f() {}\n", "a.swg:1:7-12: error[sema_err_using_module_namespace]: 'using' cannot import the current module namespace 'Alpha'")
}

// An interface is implemented in its own module or in that of the struct, so that who knows both knows whether the struct has it.
#test
{
    const Named = "#global public\ninterface INamed { mtd size()->s32, }\nstruct Far { v: s32 }\nstruct Box!{T} { v: T }\nstruct Outer!{T}\n{\n    v: T\n    struct In { w: s32 }\n}\n"
    const Use   = "func f(x: Delta.INamed)->s32 => x.size()\n#main { var p: %\n    Swag.print(f(p) == 4 ? \"right\\n\" : \"wrong\\n\") }\n"
    for text, index in ["impl Delta.INamed for Beta.P { mtd impl size()->s32 => 4 }\n",
                        "struct Q { v: s32 }\nimpl Delta.INamed for Q { mtd impl size()->s32 => 4 }\n",
                        "struct Q { using p: Beta.P }\nimpl Delta.INamed for Q { mtd impl size()->s32 => 4 }\n",
                        "interface IOwn { mtd size()->s32, }\nimpl IOwn for Beta.P { mtd impl size()->s32 => 4 }\nfunc g(p: *Beta.P)->IOwn => p\n",
                        "impl Delta.INamed for Delta.Far { mtd impl size()->s32 => 4 }\n",
                        "alias A = Beta.P\nalias I = Delta.INamed\nimpl I for A { mtd impl size()->s32 => 4 }\n",
                        "impl Delta.INamed for Delta.Box!{s32} { mtd impl size()->s32 => 4 }\n",
                        "impl Delta.INamed for Delta.Outer!{s32}.In { mtd impl size()->s32 => 4 }\n"]
    {
        var work: DriverWorkspace
        prepare(ref work, String.join(text, index == 1 or index == 2 ? Format.toString(Use, "Q").toString() : "#main {}\n"))
        work.add("w/modules/delta/src/n.swg", Named)
        let actual = work.run("sema -w w -m alpha")
        let refused: [?] string = ["P", "", "", "", "Far", "P", "Box", "In"]
        if refused[index].count == 0
        {
            Swag.require(Utf8.contains(cast([..] const u8, actual), "workspace ok: w [alpha], 3 modules\n"), actual.toString())
        }
        else
        {
            let error = Format.toString("error[sema_err_impl_outside_modules]: interface 'INamed' and struct '%' both come from other modules", refused[index])
            Swag.require(Utf8.contains(cast([..] const u8, actual), error.toString()), actual.toString())
        }
    }

    // The module of the struct gives it the interface of another module, and a third one uses it.
    var work: DriverWorkspace
    prepare(ref work, Format.toString(Use, "Beta.P"))
    work.add("w/modules/delta/src/n.swg", Named)
    work.add("w/modules/beta/src/c.swg", "impl Delta.INamed for P { mtd impl size()->s32 => 4 }\n")
    let actual = work.run("run -w w -m alpha")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "right\n"), actual.toString())
}

// A module that is not needed is not there, whatever the others need.
#test
{
    var work: DriverWorkspace
    prepare(ref work, "#main {}\n")
    work.add("w/modules/beta/src/c.swg", "func f() { Alpha.g() }\n")
    let actual = work.run("sema -w w")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "c.swg:1:12-17: error[sema_err_unknown_symbol]: unknown name 'Alpha'"), actual.toString())

    // Nothing is said twice of a module that others need.
    Swag.require(not Utf8.contains(cast([..] const u8, actual), "module ok: alpha"), actual.toString())
    Swag.require(Utf8.contains(cast([..] const u8, actual), "workspace error: w, 1/3 modules\n"), actual.toString())
}

// The types of the fields of a public struct can be named, and no other hidden type.
#test
{
    const Types = "#global internal\npublic struct Box { late item: *Hidden }\nstruct Hidden { color: Tint }\nenum Tint { Red }\nstruct Alone { v: s32 }\n"
    for name in ["Hidden", "Tint", "Alone"]
    {
        var work: DriverWorkspace
        prepare(ref work, Format.toString("func f(_: maybe *Beta.%) {}\n", name))
        work.add("w/modules/beta/src/c.swg", Types)
        let actual   = work.run("sema -w w -m alpha")
        let expected = name == "Alone" ? "namespace 'Beta' has no member 'Alone'" : "workspace ok: w [alpha], 3 modules\n"
        Swag.require(Utf8.contains(cast([..] const u8, actual), expected), actual.toString())
    }
}

// A module is itself before the modules that it needs.
#test
{
    var work: DriverWorkspace
    prepare(ref work,
            """

                func two()->s32 => 5
                namespace Delta { func three()->s32 => 30 }
                #main { Swag.print(two() + Alpha.two() + Beta.two() + Delta.three() == 42 ? "right\\n" : "wrong\\n") }

                """)
    let actual = work.run("run -w w")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "right\nrun ok: jit\n"), actual.toString())
}

// The modules start in the order of their needs and stop in the other one, what `#premain` holds runs once all
// have started, and only the tests of the
// module that is asked run.
#test
{
    var work: DriverWorkspace
    prepare(ref work, "#premain { Swag.print(\"pa \") }\n#init { Swag.print(\"+a \") }\n#drop { Swag.print(\"-a \") }\n#test { Swag.print(\"ta \") }\n")
    work.add("w/modules/beta/src/i.swg", "#premain { Swag.print(\"pb \") }\n#init { Swag.print(\"+b \") }\n#drop { Swag.print(\"-b \") }\n#test { Swag.print(\"tb \") }\n")
    work.add("w/modules/delta/src/i.swg", "#init { Swag.print(\"+d \") }\n#drop { Swag.print(\"-d \") }\n#test { Swag.print(\"td \") }\n")
    let actual = work.run("test -w w -m alpha")
    let bytes  = cast([..] const u8, actual)
    Swag.require(Utf8.contains(bytes, "+d +b +a pb pa "), actual.toString())
    Swag.require(Utf8.contains(bytes, "ta "), actual.toString())
    Swag.require(Utf8.contains(bytes, "-a -b -d "), actual.toString())
    Swag.require(not Utf8.contains(bytes, "tb ") and not Utf8.contains(bytes, "td "), actual.toString())
    Swag.require(Utf8.contains(bytes, "test ok: 1 passed\nmodule ok: alpha, 5 files, 1 passed\n"), actual.toString())
}

// The modules that `#run` needs have started when it runs.
#test
{
    var work: DriverWorkspace
    prepare(ref work, "#run { Swag.require(Beta.started() == 7) }\n#main { Swag.print(\"done\\n\") }\n")
    work.add("w/modules/beta/src/i.swg", "var gState: s32\n#init { gState = 7 }\npublic func started()->s32 => gState\n")
    let actual = work.run("run -w w -m alpha")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "done\nrun ok: jit\n"), actual.toString())
}

// Their `#premain` functions have run too, after every `#init` of theirs, and nothing of the module that holds `#run`.
#test
{
    var work: DriverWorkspace
    prepare(ref work, "var g: s32\n#init { g = 1 }\n#premain { Swag.require(g == 1) }\n#run { Swag.require(Beta.started() == 9 and g == 0) }\n#main { Swag.print(g, \" \", Beta.started(), \"\\n\") }\n")
    work.add("w/modules/beta/src/i.swg", "var gState: s32\n#premain { gState += Delta.ready() }\n#init { gState = 7 }\npublic func started()->s32 => gState\n")
    work.add("w/modules/delta/src/i.swg", "#global public\nprivate var gReady: s32\n#init { gReady = 2 }\nfunc ready()->s32 => gReady\n")
    for engine in ["jit", "native"]
    {
        let actual = work.run(Format.toString("run -w w -m alpha -e %", engine))
        Swag.require(actual.contains("1 9\n") and actual.contains(Format.toString("run ok: %", engine).toString()), actual.toString())
    }
}

// What an unnamed struct or union of a public type borrows is known in the modules that need it.
#test
{
    var work: DriverWorkspace
    prepare(ref work, "#main { var m: Beta.Many\n    m.x = 1\n    m.first.y = 2\n    Swag.print(m.z == 131073 and m.pair.y == 2 ? \"right\\n\" : \"wrong\\n\") }\n")
    work.add("w/modules/beta/src/u.swg", "public struct Many { public using first: union { public using pair: struct { public x: s16, public y: s16 }, public z: s32 }, w: s32 }\n")
    let actual = work.run("run -w w -m alpha")
    Swag.require(Utf8.contains(cast([..] const u8, actual), "right\nrun ok: jit\n"), actual.toString())
}
