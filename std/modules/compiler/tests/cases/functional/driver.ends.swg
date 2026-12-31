#global #[Swag.StrictSafety]
#global private

using Core

const Alpha = """

    #global public
    struct Noisy { public id: s32 }
    impl Noisy { mtd opDrop() { Swag.print("drop ", .id, " ") } }
    var First = Noisy{1}
    func touch() { First.id += 10
        Second.id += 10
        Third.id += 10 }
    #init { Swag.print("+a1 ") }
    #drop { Swag.print("-a1 ") }

    """

// Its declarations are only known once its condition is.
const AlphaChosen = """

    #global public
    #global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
    var Second = Noisy{2}
    #init { Swag.print("+a2 ") }
    #drop { Swag.print("-a2 ") }

    """

const AlphaLast = """

    #global public
    var Third = Noisy{3}
    #init { Swag.print("+a3 ") }
    #drop { Swag.print("-a3 ") }

    """

const Beta = """

    using Alpha
    var One: Noisy = {5}
    var Two: [2] Noisy = [{6}, {7}]
    #init { Swag.print("+b ") }
    #drop { Swag.print("-b ") }
    #main { touch()
        One.id = 4
        Swag.print("main ") }

    """

private func makeWorkspace()->DriverWorkspace
{
    var work: #returntype
    work.add("w/modules/alpha/module.swg", "#run { let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.moduleNamespace = \"Alpha\" }\n")
    work.add("w/modules/alpha/src/a.swg", Alpha)
    work.add("w/modules/alpha/src/b.swg", AlphaChosen)
    work.add("w/modules/alpha/src/c.swg", AlphaLast)
    work.add("w/modules/beta/module.swg", "#import(\"alpha\")\n")
    work.add("w/modules/beta/src/a.swg", Beta)
    return work
}

// Each module ends after those that import it: its `#drop` in the other order than its `#init`, then its variables.
#test
{
    var work = makeWorkspace()
    for engine in ["jit", "interpreter", "native"]
    {
        for configuration in ["devmode", "release"]
        {
            let options = Format.toString("run --module w/modules/beta -e % -bc % -od out -s", engine, configuration)
            work.require(options, "+a1 +a2 +a3 +b main -b drop 6 drop 7 drop 4 -a3 -a2 -a1 drop 13 drop 12 drop 11 exit 0\n")
        }
    }
}

// The tests of a module end the same way.
#test
{
    var work = makeWorkspace()
    work.add("w/modules/beta/tests/a.swg", "using Alpha\n#test { touch()\n    Swag.print(\"test \") }\n")
    for engine in ["jit", "native"]
    {
        let actual = work.run(Format.toString("test --module w/modules/beta -e % -od out", engine))
        Swag.require(actual.contains("-b drop 6 drop 7 drop 5 -a3 -a2 -a1 drop 13 drop 12 drop 11 "), actual.toString())
    }
}

const Head = """

    struct M { x: s32 }
    impl M { mtd opDrop() { Swag.print("drop ", .x, " ") } }


    """

private func requireRuns(source, expected: string, loc = #callerlocation)
{
    var work: DriverWorkspace
    work.add("a.swg", String.join(Head, source))
    for engine in ["jit", "native"]
    {
        for configuration in ["devmode", "release"]
        {
            work.require(Format.toString("run -f a.swg -e % -bc % -od out -s", engine, configuration), Format.toString("%exit 0\n", expected).toString(), loc)
        }
    }
}

// A variable that was moved holds its default value, and one that got another value ends with that one.
#test
{
    requireRuns("var a = M{1}\n#main { let b = #move a\n    Swag.print(b.x, \" \") }", "1 drop 1 drop 0 ")
    requireRuns("var a = M{1}\n#main { a = M{2}\n    Swag.print(\"main \") }", "drop 1 main drop 2 ")
    requireRuns("var a, b = M{1}\n#main { b.x = 2\n    Swag.print(\"main \") }", "main drop 2 drop 1 ")
}

// The variable of a function ends with the program, whether the function ran or not, and once for each of its copies.
#test
{
    requireRuns("func f() { global g = M{5}\n    g.x += 1 }\n#main { f()\n    f()\n    Swag.print(\"main \") }", "main drop 7 ")
    requireRuns("func f() { global g = M{5}\n    g.x += 1 }\n#main { Swag.print(\"main \") }", "main drop 5 ")
    requireRuns("func f!{T}(v: T) { global g = M{5}\n    g.x += cast(s32, v) }\n#main { f(1_s32)\n    f(2_u8)\n    f(3_s32)\n    Swag.print(\"main \") }", "main drop 7 drop 9 ")
}

// The same `global` keeps one value wherever its statement is written.
#test
{
    requireRuns("#[Swag.Inline] func f() { global g = M{5}\n    g.x += 1 }\n#[Swag.Safety(.All, false)] func h() { f() }\n#main { f()\n    h()\n    f()\n    Swag.print(\"main \") }", "main drop 8 ")
    requireRuns("func f(isEarly: bool) { defer { global g = M{5}\n    g.x += 1 }\n    if isEarly\n{\n    return\n}\n    Swag.print(\"end \") }\n#main { f(true)\n    f(false)\n    f(true) }", "end drop 8 ")
}

// A constant is no variable: nothing ends it.
#test
{
    requireRuns("const K = M{3}\n#main { Swag.print(K.x, \" \") }", "3 ")
}

// Nothing ends the variables of a program that a panic or an error stops.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", String.join(Head, "var a = M{1}\n#main { Swag.assert(a.x != 1, \"wrong\") }\n"))
    work.add("b.swg", String.join(Head, "var a = M{1}\n#main { fail Swag.BaseError{\"refused\"} }\n"))
    for name in ["a", "b"]
    {
        for engine in ["jit", "native"]
        {
            let actual = work.run(Format.toString("run -f %.swg -e % -od out", name, engine))
            Swag.require(not actual.contains("drop 1") and actual.contains("error"), actual.toString())
        }
    }
}

// A module pays for the end of its variables only when one of them has an `opDrop`, on both systems.
#test
{
    for system in [Swag.TargetOs.Linux, Swag.TargetOs.Windows]
    {
        for isDropped in [false, true]
        {
            let text    = String.join(isDropped ? Head : "struct M { x: s32 }\n", "var a = M{1}\n#main { a.x += 1 }\n")
            let parsed  = ParsedSources.from([text.toString()])
            var options = LoweringOptions{isFile: true}
            options.system = system
            let program = lowerSources(parsed.sources.toSlice(), options)
            var count: u32
            for ref entry in program.entries where entry.kind == .Drop
            {
                Swag.require(program.module.functions[entry.function].name == "Swag.endVariables")
                count += 1
            }

            Swag.require(program.errorCount == 0 and count == (isDropped ? 1_u32 : 0_u32), Format.toString("% %", system, count).toString())
        }
    }
}
