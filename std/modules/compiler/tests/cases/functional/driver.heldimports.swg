#global private

using Core

const Command = "build --module app -od out"
const Program = "#main { Swag.print(Lib.sum(3), Lib.Text, \"\\n\") }\n"

// A module whose code depends on what the program uses first: views, generic functions, variables, constants and types.
const Library = """

    #global public
    const Text = "abc"
    var g_Count: s32
    interface IShape { mtd area()->s32, }
    struct Square { side: s32, }
    struct Circle { radius: s32, name: string, }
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
    Swag.require(requireSame(ref work, "struct Mine { a: Lib.Circle, }\n#main { var it = Mine{Lib.circle(1)}\n    Swag.print(Lib.round(4), Lib.areaOf(it.a), Lib.sum(2)) }\n") == first)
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

// Another compiler, and `--rebuild`, take nothing of what is kept, and the next build does not either.
#test
{
    const None  = Time.DateTime{}
    const Other = "#main { Swag.print(Lib.sum(4)) }\n"
    var work = workspaceOf()
    discard requireSame(ref work, Program)
    let first = requireSame(ref work, Other)
    Swag.require(first != None and requireSame(ref work, Program) == first)

    work.add("compiler", "2 ")
    discard requireSame(ref work, Other)
    let second = requireSame(ref work, Program)
    Swag.require(second != first and requireSame(ref work, Other) == second)

    // The use is the same as before, and so is the name of the memory.
    let actual = work.run(String.join(Command, " --rebuild").toString())
    Swag.require(actual.endsWith("exit 0\n") and dateOf(ref work) == None, actual.toString())
    let third = requireSame(ref work, Program)
    Swag.require(third != None and third != second)
}

// Nothing is kept of a module that prints at compile time: each build says it again.
#test
{
    var work = workspaceOf()
    work.add("modules/lib/src/more.swg", "#print(\"seen\\n\")\n")
    for i in 4
    {
        work.add("app/src/app.swg", i % 2 == 0 ? Program : "#main { Swag.print(Lib.sum(1)) }\n")
        let actual = work.run(Command)
        Swag.require(actual.startsWith("seen\n") and dateOf(ref work) == Time.DateTime{}, actual.toString())
    }
}

// Variables whose end the program runs, when it uses them.
const Ended = """

    #global public
    struct Noisy { id: s32, }
    impl Noisy { mtd opDrop() { Swag.print("drop ", .id, " ") } }
    struct Leading { id: s32, }
    impl Leading { mtd opDrop() { Swag.print("end ", .id, " ")
        g_Behind.id += 1 } }
    var g_One = Noisy{1}
    var g_Two = Leading{2}
    var g_Behind = Noisy{3}
    var g_Table: [2] Noisy = [{4}, {5}]
    var g_Quiet: s32
    func one()->s32 => g_One.id
    func two()->s32 => g_Two.id
    func table(i: s32)->s32 => g_Table[i].id
    func quiet()->s32 => g_Quiet
    func inside!{T}(value: T)->s32
    {
    global kept = Noisy{cast(s32, #sizeof(T)) * 10}
    kept.id += 1
    return kept.id
    }

    """

// Returns what the program prints.
func outputOf(work: *DriverWorkspace)->String
{
    let process = expect Env.runProcess(Env.StartInfo{fileName: Path.combine(work.directory, "out/app"), standardOutput: .Pipe, standardError: .Pipe, consoleWindow: false})
    return String.from(process.standardOutput())
}

// What the kept memory knows of a variable does not make the program end it: only its use does.
#test
{
    var work = workspaceOf()
    work.add("modules/lib/src/lib.swg", Ended)
    const All      = "#main { Swag.print(Lib.one(), Lib.two(), Lib.table(1), Lib.inside(1_u16), \" \") }\n"
    const None     = "#main { Swag.print(Lib.quiet(), \" \") }\n"
    const One      = "#main { Swag.print(Lib.one(), \" \") }\n"
    const Two      = "#main { Swag.print(Lib.two(), \" \") }\n"
    const Table    = "#main { Swag.print(Lib.table(1), Lib.one(), \" \") }\n"
    const Uncalled = "func f()->s32 => Lib.one()\n#main { Swag.print(Lib.quiet(), \" \") }\n"
    const Address  = "var g_Call: func()->s32 = ref Lib.one\n#main { Swag.print(g_Call(), \" \") }\n"
    const Short    = "#main { Swag.print(Lib.inside(1_u8), \" \") }\n"
    const Both     = "#main { Swag.print(Lib.inside(1_u8), Lib.inside(1_u64), \" \") }\n"
    const Turned   = "#main { Swag.print(Lib.inside(1_u64), Lib.inside(1_u8), \" \") }\n"

    // What the first program uses is kept for the others.
    const AllEnd = "12521 drop 21 drop 4 drop 5 drop 3 end 2 drop 1 "
    const Cases  = [
        [All, AllEnd], [One, "1 drop 1 "],
        [None, "0 "], [One, "1 drop 1 "], [None, "0 "], [Two, "2 drop 3 end 2 "], [One, "1 drop 1 "], [None, "0 "],
        [Table, "51 drop 4 drop 5 drop 1 "], [Uncalled, "0 drop 1 "], [Address, "1 drop 1 "], [None, "0 "],
        [Both, "1181 drop 11 drop 81 "], [Turned, "8111 drop 11 drop 81 "], [Short, "11 drop 11 "], [None, "0 "]]
    for command in [Command, "build --module app -od out -bc release"]
    {
        var kept: Time.DateTime
        for i in 2
        {
            for it, j in Cases
            {
                kept = requireSame(ref work, it[0], command)
                let output = outputOf(ref work)
                Swag.require(output == it[1], Format.toString("%, %: %", i, j, output))
            }
        }

        Swag.require(kept != Time.DateTime{})
    }
}

// A program tells its libraries which variables it has: only those that it uses.
#test
{
    var work = workspaceOf()
    work.add("modules/lib/src/lib.swg", Ended)
    work.add("provider/module.swg", "#import(\"lib\", location: \"../modules\")\n#run {}\n")
    work.add("provider/src/provider.swg", "#global public\nfunc first()->s32 => Lib.one()\n")
    work.add("app/module.swg", "#import(\"lib\", location: \"../modules\")\n#import(\"provider\")\n#run {}\n")
    const Place = "api/provider/shared-library/release/x86_64"
    work.require(Format.toString("build --module provider -ak shared-library -bc release -od % --export-api-dir % -s", Place, Place), "exit 0\n")
    const Names = ["Provider.first(), Lib.one(), Lib.two()", "Provider.first()", "Provider.first(), 1", "Provider.first(), Lib.one()", "1"]
    var kept: Time.DateTime
    for name in Names
    {
        kept = requireSame(ref work, Format.toString("#main { Swag.print(%) }\n", name), "build --module app -od out -bc release --import-api-dir api")
    }

    Swag.require(kept != Time.DateTime{})
}

// A build that was stopped leaves a file whose name ends with the number of its process. It goes once it is old, and the
// others stay.
#test
{
    var work: DriverWorkspace
    let names = ["1.held.42", "1.0.code.42", "1.held", "1.0.code", "1.use", "42", "1.held.4x"]
    for name in names
    {
        work.add(String.join("cache/", name), name)
    }

    var latest = Time.Timestamp.utcNow()
    latest.addHours(-1)
    Driver.deleteUnfinished(Path.combine(work.directory, "cache"), latest.toDateTime())
    for name in names
    {
        Swag.require(work.has(String.join("cache/", name)), name)
    }

    latest.addHours(2)
    Driver.deleteUnfinished(Path.combine(work.directory, "cache"), latest.toDateTime())
    for name, i in names
    {
        Swag.require(work.has(String.join("cache/", name)) == (i >= 2), name)
    }
}

// A build that writes a memory removes such a file of another one, but not the file that another build writes now.
#static if #os == Swag.TargetOs.Linux
{
    #test
    {
        var work = workspaceOf()
        work.add("cache/imports/1.held.42", "old")
        work.add("cache/imports/2.held.42", "new")
        let path    = Path.combine(work.directory, "cache/imports/1.held.42")
        let touched = expect Env.runProcess("touch", ["-d", "2 hours ago", path.toString()])
        Swag.require(touched.exitCode() == 0)
        discard requireSame(ref work, Program)
        Swag.require(requireSame(ref work, String.join(Program, "\n")) != Time.DateTime{})
        Swag.require(not work.has("cache/imports/1.held.42") and work.has("cache/imports/2.held.42"))
    }
}

// Functions that lead to what they receive: by a field, by the type of a value, or after they released it.
const Leading = """

    #global public
    struct Box { value: s32, other: maybe *s32, }
    struct Pair { public first, second: Box, }
    struct Owner { public block: maybe *s32, }
    impl Owner
    {
    mtd opDrop() { .clear() }
    mtd clear()
    {
    if .block { release(.block) }
    .block = null
    }
    }
    func release(block: *s32)
    {
    var request = Swag.AllocatorRequest{address: block, size: 4}
    Swag.getContext().allocator!.free(ref request)
    }
    func open(box: *Box)->*s32 => ref box.value
    func second(pair: *Pair)->*s32 => open(ref pair.second)
    func keep(box: *Box, value: *s32) { box.other = value }
    func inside(value: any)->maybe *s32 => catch cast(maybe *s32, value) orelse null
    func deeper(value: any)->maybe *s32 => inside(value)
    func copy(box: *Box)->s32 => box.value

    """

// Requires that the program has a mistake, told in the same words as a compiler without a cache does.
func requireMistake(work: *DriverWorkspace, text: string, id: string, loc = #callerlocation)
{
    work.add("app/src/app.swg", text)
    let actual = work.run(Command)
    let cache  = work.options.cacheDirectory
    work.options.cacheDirectory = ""
    let plain = work.run(Command)
    work.options.cacheDirectory = cache
    Swag.require(actual == plain, Format.toString("%\n%", actual, plain), loc)
    Swag.require(Utf8.contains(cast([..] const u8, actual), id), actual.toString(), loc)
}

// What is known of the views and of the releases of the imports is kept with them, and the program that uses it can bring its
// own types.
#test
{
    const All    = "#main { var pair: Lib.Pair\n    var it: Lib.Owner\n    Lib.keep(ref pair.first, Lib.second(ref pair))\n    it.block = null\n    Swag.print(Lib.copy(ref pair.first), Lib.deeper(3) == null) }\n"
    const Escape = "sanity_err_borrow_escape"
    var work = workspaceOf()
    work.add("modules/lib/src/lib.swg", Leading)
    discard requireSame(ref work, All)
    let first = requireSame(ref work, String.join(All, "\n"))
    Swag.require(first != Time.DateTime{})
    for _ in 2
    {
        requireMistake(ref work, "func f()->*s32 { var it: Lib.Box\n    return Lib.open(ref it) }\n#main { discard f() }\n", Escape)
        requireMistake(ref work, "func f()->*s32 { var it: Lib.Pair\n    return Lib.second(ref it) }\n#main { discard f() }\n", Escape)
        requireMistake(ref work, "func f(box: *Lib.Box) { var it = 1\n    Lib.keep(box, ref it) }\n#main { var it: Lib.Box\n    f(ref it) }\n", Escape)
        requireMistake(ref work, "func f()->maybe *s32 { var it = 1\n    return Lib.deeper(it) }\n#main { discard f() }\n", Escape)
        requireMistake(ref work, "struct Mine { a: Lib.Pair, b: s32, }\nfunc f()->maybe *s32 { var it: Mine\n    return Lib.deeper(it) }\n#main { discard f() }\n", Escape)
        requireMistake(ref work, "func f(it: *Lib.Owner)->s32 { let block = it.block\n    it.clear()\n    return block ? deref block : 0 }\n#main { var it: Lib.Owner\n    Swag.print(f(ref it)) }\n", "sanity_err_borrow_invalidated")
        requireMistake(ref work, "func f(block: *s32)->s32 { Lib.release(block)\n    return deref block }\n#main { var it = 1\n    Swag.print(f(ref it)) }\n", "sanity_err_use_after_free")
        Swag.require(requireSame(ref work, "struct Mine { a: Lib.Pair, b: s32, }\n#main { var it: Mine\n    Swag.print(Lib.deeper(it) == null, Lib.copy(ref it.a.second)) }\n") == first)
    }
}

// A module that gives a value to its variables when it starts, with the one of another function for one of them.
const Started = """

    #global public
    var g_Table: [4] s32
    var g_Last:  s32
    var g_Other: s32
    #init { for i in 4_u32 { g_Table[i] = cast(s32, i) * 3 } }
    #init { g_Last = g_Table[3] + 1 }
    #run { g_Other = 5 }
    func at(i: u32)->s32 => g_Table[i]
    func last()->s32 => g_Last
    func other()->s32 => g_Other

    """

// What an expression needs a module to start with is known from one build to the next.
#test
{
    const At    = "const X = #run Lib.at(2)\n#main { Swag.print(X, \" \") }\n"
    const Last  = "const X = #run Lib.last()\n#main { Swag.print(X, \" \") }\n"
    const Other = "const X = #run Lib.other() + Lib.at(1)\n#main { Swag.print(X, Lib.last(), \" \") }\n"
    var work = workspaceOf()
    work.add("modules/lib/src/lib.swg", Started)
    for command in [Command, "build --module app -od out -bc release"]
    {
        for it in [[At, "6 "], [Last, "10 "], [At, "6 "], [Other, "810 "], [Last, "10 "], [Other, "810 "]]
        {
            discard requireSame(ref work, it[0], command)
            let output = outputOf(ref work)
            Swag.require(output == it[1], output.toString())
        }
    }
}

// Strict code fills a struct with a block as long as nothing in its module believes the fields: a source that starts to do it, there or in
// another module, changes the answer of the next build, which takes the rest from what is kept.
#test
{
    const Filled = "#global #[Swag.StrictSafety]\nfunc fill%(span: *%)->u64 { span.count = 5\n    return span.count }\n"
    const Struct = "struct % { public data: maybe [*] u8, public count: u64, }\n"
    const Reader = "func firstOf%(span: *%)->u8 => span.data ? span.data[0] : 0\n"
    var work = workspaceOf()
    work.add("modules/lib/src/span.swg", Format.toString(cast(string, String.join("#global public\n", Struct)), "Span").toString())
    work.add("app/src/own.swg", Format.toString(Struct, "Own").toString())
    work.add("app/src/fill.swg", Format.toString(Filled, "Span", "Lib.Span").toString())
    work.add("app/src/fillown.swg", Format.toString(Filled, "Own", "Own").toString())
    work.add("modules/lib/src/reader.swg", "")
    work.add("app/src/reader.swg", "")
    let checked = func|work = ref work|(refused: string, loc = #callerlocation)
    {
        for i in 3
        {
            work.add("app/src/app.swg", Format.toString("#main { Swag.print(Lib.sum(%)) }\n", i).toString())
            let result = work.run(Command)
            let text   = cast([..] const u8, result)
            Swag.require(result.endsWith("exit 0\n") == (refused.count == 0), result.toString(), loc)
            Swag.require(refused.count == 0 or Utf8.contains(text, refused) and Utf8.contains(text, "strict_err_untrusted_operation"), result.toString(), loc)
        }
    }

    checked("")
    work.add("modules/lib/src/reader.swg", String.join("#global public\n", Format.toString(Reader, "Span", "Span").toString()).toString())
    checked("app/src/fill.swg:2:")
    work.add("modules/lib/src/reader.swg", "")
    checked("")
    work.add("app/src/reader.swg", Format.toString(Reader, "Own", "Own").toString())
    checked("app/src/fillown.swg:2:")
    work.add("app/src/reader.swg", "")
    checked("")
}
