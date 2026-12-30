#global private

using Core

// Each function of the module is one that a script can leave for later.
const Library = """

    #global public
    struct Counter { value: s32 }
    var g_Total: s32
    var g_Text: String
    struct String { value: s32 }
    impl String { mtd opDrop() { if .value != 0 { Swag.print("drop ", .value, "\\n") } } }
    impl Counter { mtd add(x: s32)->s32 { .value += x
        return .value } }
    func twice(x: s32)->s32 => x * 2
    func half(x: s32)->s32 { Swag.assert(x % 2 == 0, "odd")
        return x / 2 }
    func mix(a, b, c, d, e, f, g, h: s32, i, j: f64)->f64 { return cast(f64, a + 2 * b + 3 * c + 4 * d + 5 * e + 6 * f + 7 * g + 8 * h) + i * 2 + j }
    func grow(x: s32)->s32 { g_Total += x
        return g_Total }
    func keep(x: s32) { g_Text.value = x }
    func chosen(isTwice: bool)->(func(s32)->s32) => isTwice ? ref twice : ref grow
    func largest!{T}(a, b: T)->T => a > b ? a : b
    interface IShape { mtd area()->s32 }
    struct Square { public size: s32 }
    impl IShape for Square { mtd impl area()->s32 => .size * .size }
    func areaOf(value: any)->s32
    {
    if value is IShape as shape { return shape.area() }
    return value is Counter ? -1 : -2
    }
    func read(address: u64)->s32 => deref cast(*const s32, address)

    """

// Names functions that the script does not run, which others then leave for later.
const Unused = "if Lib.g_Total == 1 { Swag.print(Lib.half(2), Lib.mix(1, 1, 1, 1, 1, 1, 1, 1, 1, 1), Lib.grow(1), Lib.read(0), Lib.chosen(true)(1))\n    Lib.keep(1) }\n"

func prepare(work: *DriverWorkspace)
{
    work.add("compiler", "1")
    work.add("modules/lib/module.swg", "#run {}\n")
    work.add("modules/lib/src/lib.swg", Library)
    work.options.cacheDirectory = Path.combine(work.directory, "cache")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    work.options.earlyStartSize = 1
}

func requireScript(work: *DriverWorkspace, name, body, expected: string, before = "", loc = #callerlocation)
{
    work.add(name, Format.toString("#import(\"lib\", location: \"modules\")\n%\n#main\n{\n%\n}\n", before, body))

    // The first run comes from the sources, and the second one from the cache.
    work.require(name, expected, loc)
    work.require(name, expected, loc)
}

// A script starts with the functions that others needed, and waits for the ones that nothing called yet.
#test
{
    var work: DriverWorkspace
    prepare(ref work)
    requireScript(ref work, "a.swgs", String.join(Unused, "Swag.print(Lib.twice(21), \"\\n\")"), "42\nexit 0\n")
    let files = expect Directory.enumerateFiles(Path.combine(work.directory, "cache/modules"))
    var count: u32
    for ref file in files where Path.hasExtension(file.fullName, ".use")
    {
        count += 1
    }

    Swag.require(count == 1)
    requireScript(ref work, "b.swgs", "Swag.print(Lib.half(8), \" \", Lib.twice(4), \"\\n\")", "4 8\nexit 0\n")

    // Every argument reaches a function that comes later.
    requireScript(ref work, "c.swgs", "Swag.print(Lib.mix(1, 2, 3, 4, 5, 6, 7, 8, 0.25, 0.125), \"\\n\")", "204.62500000\nexit 0\n")

    // Both parts share their variables and the addresses of their functions.
    requireScript(ref work,
                  "d.swgs",
                  """

                       let first = Lib.chosen(true)
                       Lib.g_Total = 5
                       let other = Lib.chosen(false)
                       Swag.print(first == ref Lib.twice, " ", other == ref Lib.grow, " ", other(3), " ", Lib.g_Total, " ", first(4), "\\n")
                       
                      """,
                  "true true 8 8 8\nexit 0\n")

    // A generic function that is new for the module is there from the start.
    requireScript(ref work, "e.swgs", "var c: Lib.Counter\nSwag.print(Lib.largest(3, 7), \" \", c.add(2), \"\\n\")", "7 2\nexit 0\n")
}

// Returns how many functions of the modules no script needed yet.
func countUnused(work: *const DriverWorkspace)->u64
{
    let files = expect Directory.enumerateFiles(Path.combine(work.directory, "cache/modules"))
    for ref file in files where Path.hasExtension(file.fullName, ".use")
    {
        let bytes  = expect File.readAllBytes(file.fullName)
        var reader = Driver.CacheReader{bytes: bytes.toSlice()}
        discard reader.text()
        var unused: Array!{u64}
        reader.items(ref unused)
        return unused.count
    }

    return 0
}

// A script that waits once tells about every function that it lacked, and not only about the first one.
#test
{
    const Pairs     = 8
    const StepCount = 2000     // Enough for the second part to come after the first call
    const All       = "if Lib.g_Total == 1 { Lib.all() }\n"
    var work: DriverWorkspace
    prepare(ref work)
    var library = String.from(Library)
    var all     = String.from("func all()\n{\n")
    for i in StepCount
    {
        library.append(Format.toString("\nfunc step%(x: s32)->s32 { g_Total += x * %\n    return g_Total }", i, i + 1))
        all.append(Format.toString("discard step%(1)\n", i))
    }

    library.append("\n")
    library.append(all)
    library.append("}\n")
    work.add("modules/lib/src/lib.swg", library)
    requireScript(ref work, "a.swgs", String.join(All, "Swag.print(Lib.twice(1), \"\\n\")"), "2\nexit 0\n")

    // The second part can still be there before the program calls it, which then tells nothing.
    var best: u64
    for i in Pairs where best < 2
    {
        let before = countUnused(ref work)
        requireScript(ref work,
                      Format.toString("b%.swgs", i),
                      Format.toString("%discard Lib.step%(1)\nSwag.print(Lib.step%(0) != 0, \"\\n\")", All, i * 2, i * 2 + 1),
                      "true\nexit 0\n")
        best = Math.max(best, before - countUnused(ref work))
    }

    Swag.require(best >= 2)
}

// The program finds what only the second part describes. Its variables end with the program, even those that
// only the second part uses.
#test
{
    var work: DriverWorkspace
    prepare(ref work)
    requireScript(ref work, "a.swgs", String.join(Unused, "Swag.print(Lib.twice(1), \"\\n\")"), "2\nexit 0\n")
    requireScript(ref work,
                  "b.swgs",
                  """

                       var mine   = Mine{5}
                       var square = Lib.Square{3}
                       var counter: Lib.Counter
                       Swag.print(Lib.areaOf(mine), " ", Lib.areaOf(square), " ", Lib.areaOf(counter), " ", Lib.areaOf(1), "\\n")
                       
                      """,
                  "5 9 -1 -2\nexit 0\n",
                  before: "struct Mine { x: s32 }\nimpl Lib.IShape for Mine { mtd impl area()->s32 => .x }")
    requireScript(ref work, "c.swgs", "Lib.keep(3)\nSwag.print(\"end\\n\")", "end\ndrop 3\nexit 0\n")
}

// A mistake of the script is reported before anything runs, and one in a function that comes later names its place.
#test
{
    var work: DriverWorkspace
    prepare(ref work)
    requireScript(ref work, "a.swgs", String.join(Unused, "Swag.print(Lib.twice(1), \"\\n\")"), "2\nexit 0\n")
    work.add("b.swgs", "#import(\"lib\", location: \"modules\")\n#main\n{\n    Swag.print(Lib.twice(1))\n    Lib.unknown()\n}\n")
    let wrong = work.run("b.swgs")
    Swag.require(Utf8.contains(cast([..] const u8, wrong), "b.swgs:5:") and not Utf8.contains(cast([..] const u8, wrong), "2\n"))
    work.add("c.swgs", "#import(\"lib\", location: \"modules\")\n#main { Swag.print(Lib.half(3)) }\n")
    Swag.require(Utf8.contains(cast([..] const u8, work.run("c.swgs")), "lib.swg:"))
    work.add("d.swgs", "#import(\"lib\", location: \"modules\")\n#main { Swag.print(Lib.read(64)) }\n")
    Swag.require(Utf8.contains(cast([..] const u8, work.run("d.swgs")), "lib.swg:"))
}

// A strict source does not keep a script from starting early.
#test
{
    var work: DriverWorkspace
    prepare(ref work)
    work.add("modules/lib/src/strict.swg", "#global #[Swag.StrictSafety]\n#global public\nfunc thrice(x: s32)->s32 => x * 3\n")
    requireScript(ref work, "a.swgs", String.join(Unused, "Swag.print(Lib.thrice(2), \"\\n\")"), "6\nexit 0\n")
    let files = expect Directory.enumerateFiles(Path.combine(work.directory, "cache/modules"))
    var count: u32
    for ref file in files where Path.hasExtension(file.fullName, ".use")
    {
        count += 1
    }

    Swag.require(count == 1, "the strict program did not start early")
}

// The code that stands for a function that is not there yet reads nothing, but the function reads what it is given.
#test
{
    const Reader = """

        #global public
        var g_Never: bool
        struct Path { first = 5, count = 7 }
        func countOf(path: *const Path)->s32 => path.first * 10 + path.count
        func twice(x: s32)->s32 => x * 2

        """
    var work: DriverWorkspace
    prepare(ref work)
    work.options.hasLevel = true
    work.options.level    = .Full
    work.add("modules/lib/src/lib.swg", Reader)
    requireScript(ref work, "a.swgs", "if Lib.g_Never { var path: Lib.Path\ndiscard Lib.countOf(ref path) }\nSwag.print(Lib.twice(2), \"\\n\")", "4\nexit 0\n")
    requireScript(ref work, "b.swgs", "var path: Lib.Path\nSwag.print(Lib.countOf(ref path), \"\\n\")", "57\nexit 0\n")
}

// An element copied onto itself is not a write in a value that a call uses, whether the program starts early or not.
#test
{
    const List = """

        #global public
        struct Item { public x: f64, public edge: u64 }
        #[Swag.NoInline]
        func assign(values: *[3] Item, index: u64, value: Item) { (deref values)[index] = value }
        func keep(values: *[3] Item) { for i in 3 { assign(values, i, (deref values)[i]) } }

        """
    var work: DriverWorkspace
    prepare(ref work)
    work.add("modules/lib/src/lib.swg", List)
    requireScript(ref work, "a.swgs", "var values: [3] Lib.Item\nvalues[1].edge = 4\nLib.keep(ref values)\nSwag.print(values[1].edge, \"\\n\")", "4\nexit 0\n")
}

// The checkers of strict safety read the clauses of a method that nothing calls. The types that these name have
// functions that nothing writes, and the program starts without them.
#test
{
    const Strict = """

        #global public
        #global #[Swag.StrictSafety]
        struct Kept { value: s32 }
        struct Box!{T} { count: s32, item: T }
        #[Swag.ConstExpr]
        func isLarge(type: const typeinfo)->bool => type.sizeof > 100
        impl Box
        {
        #static if isLarge(T)
        {
        mtd opDrop() {}
        }
        }
        interface IShape { mtd size()->s32, mtd grow() where ends any Box!{Kept} }
        struct Square { side: s32 }
        impl IShape for Square
        {
        mtd impl size()->s32 => .side
        mtd impl grow()
        where ends any Box!{Kept}
        {
        }
        }
        func twice(x: s32)->s32 => x * 2
        func half(x: s32)->s32 => x / 2

        """
    var work: DriverWorkspace
    prepare(ref work)
    work.add("modules/lib/src/lib.swg", Strict)
    requireScript(ref work, "a.swgs", "Swag.print(Lib.twice(21), \"\\n\")", "42\nexit 0\n")
    requireScript(ref work, "b.swgs", "Swag.print(Lib.half(8), \"\\n\")", "4\nexit 0\n")
}
