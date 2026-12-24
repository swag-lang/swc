#global private

using Core

const Command = "build --module app -od out"
const Program = "#main { Swag.print(Lib.sum(3), Lib.Text, \"\\n\") }\n"

// A module whose code depends on what the program uses first: views, generic functions, variables, constants and types.
const Library = """
    #global public
    const Text = "abc"
    var g_Count: s32
    interface IShape { mtd area()->s32; }
    struct Square { side: s32; }
    struct Circle { radius: s32; name: string; }
    impl IShape for Square { mtd impl area()->s32 => .side * .side }
    impl IShape for Circle { mtd impl area()->s32 => .radius * 3 }
    func pick!{T}(a, b: T)->T => a > b ? a : b
    func sum(x: s32)->s32
    {
        let square = Square{x}
        g_Count += pick(1, 2)
        return areaOf(square) + g_Count
    }
    func areaOf(value: any)->s32 => (expect cast(IShape, value)).area()
    func circle(x: s32)->Circle => {x, "made"}
    func round(x: s32)->s32
    {
        let circle = Circle{x, "round"}
        return pick(areaOf(circle), areaOf(Square{x})) + g_Count
    }
    """

func workspaceOf()->DriverWorkspace
{
    var work: #returntype
    work.add("compiler", "1")
    work.add("app/module.swg", "#import(\"lib\", location: \"../modules\")\n#run {}\n")
    work.add("app/src/app.swg", Program)
    work.add("modules/lib/module.swg", "#run {}\n")
    work.add("modules/lib/src/lib.swg", Library)
    work.options.cacheDirectory = Path.combine(work.directory, "cache")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    return work
}

// Returns the date of what is kept of the imported modules, or zero without anything.
func dateOf(work: *const DriverWorkspace)->Time.DateTime
{
    let files = catch Directory.enumerateFiles(Path.combine(work.directory, "cache/imports"))
    {
        return {}
    }

    for ref file in files where Path.hasExtension(file.fullName, ".held")
    {
        return file.lastWriteTime
    }

    return {}
}

// Changes the program, compiles it, and requires that its file is the one that a compiler without a cache writes.
func requireSame(work: *DriverWorkspace, text: string, command = Command, loc = #callerlocation)->Time.DateTime
{
    Threading.Thread.sleep(5_ms)
    work.add("app/src/app.swg", text)
    let actual = work.run(command)
    Swag.require(actual.endsWith("exit 0\n"), actual.toString(), loc)
    let cache = work.options.cacheDirectory
    work.options.cacheDirectory = ""
    let plain = work.run(Format.toString("% -od plain", command).toString())
    work.options.cacheDirectory = cache
    Swag.require(plain.endsWith("exit 0\n"), plain.toString(), loc)
    let name  = #os == Swag.TargetOs.Windows ? "app.exe" : "app"
    let left  = expect File.readAllBytes(Path.combine(work.directory, "out", name))
    let right = expect File.readAllBytes(Path.combine(work.directory, "plain", name))
    Swag.require(left.toSlice() == right.toSlice(), "another file", loc)
    return dateOf(work)
}

// The third build starts from what the second one kept, and all of them write the same file.
#test
{
    const None = Time.DateTime{}
    var work = workspaceOf()
    Swag.require(requireSame(ref work, Program) == None)
    let first = requireSame(ref work, String.join(Program, "\n"))
    Swag.require(first != None)
    Swag.require(requireSame(ref work, Program) == first)

    // What the kept build did not use, in another order, with its own types, and an error between.
    Swag.require(requireSame(ref work, "struct Mine { a: Lib.Circle; }\n#main { var it = Mine{Lib.circle(1)}; Swag.print(Lib.round(4), Lib.areaOf(it.a), Lib.sum(2)) }\n") == first)
    work.add("app/src/app.swg", "#main { Lib.none() }\n")
    let wrong = work.run(Command)
    Swag.require(not wrong.endsWith("exit 0\n") and Utf8.contains(cast([..] const u8, wrong), "app/src/app.swg:1:"), wrong.toString())
    Swag.require(requireSame(ref work, "func f()->s32 => Lib.pick(1, 2)\n#main { Swag.print(f(), Lib.round(1)) }\n") == first)

    // This name changes the code of the imports: another memory replaces the first one.
    discard requireSame(ref work, "// catchPanic\n#main { Swag.print(Lib.sum(3)) }\n")
    let second = requireSame(ref work, "// catchPanic\n#main { Swag.print(Lib.sum(4)) }\n")
    Swag.require(second != first)
    Swag.require(requireSame(ref work, "// catchPanic\n#main { Swag.print(Lib.sum(5)) }\n") == second)

    // A change of the module that is imported, then of a file that it includes.
    let other = String.join(Library, "\nfunc more()->s32 => #include(\"../more.txt\").count\n")
    work.add("modules/lib/more.txt", "a")
    work.add("modules/lib/src/lib.swg", other)
    const More = "#main { Swag.print(Lib.sum(3), Lib.more()) }\n"
    for text in [More, "#main { Swag.print(Lib.more()) }\n", More, "\n#main { Swag.print(Lib.more()) }\n"]
    {
        discard requireSame(ref work, text)
    }

    Swag.require(dateOf(ref work) != second)
    work.add("modules/lib/more.txt", "abcd")
    discard requireSame(ref work, More)
    discard requireSame(ref work, "#main { Swag.print(Lib.more()) }\n")

    // The other configurations have their own.
    for text in [Program, More, Program]
    {
        discard requireSame(ref work, text, "build --module app -od out -bc release")
        discard requireSame(ref work, text, "build --module app -od out --debug")
    }
}

// Nothing is kept of a module that prints at compile time: each build says it again.
#test
{
    var work = workspaceOf()
    work.add("modules/lib/src/more.swg", "#print(\"seen\\n\")\n")
    for i in 4
    {
        Threading.Thread.sleep(5_ms)
        work.add("app/src/app.swg", i % 2 == 0 ? Program : "#main { Swag.print(Lib.sum(1)) }\n")
        let actual = work.run(Command)
        Swag.require(actual.startsWith("seen\n") and dateOf(ref work) == Time.DateTime{}, actual.toString())
    }
}
