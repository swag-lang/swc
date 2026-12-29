#global private

using Core

const Command = "build --module app -od out -bc release"

// Functions that the optimizer copies, computes, and gives constants to, with addresses, tables and recursive calls.
const Start = """

    const Names = ["one", "two", "three"]
    const Table: [6] s32 = [1, 2, 3, 5, 8, 13]
    var g_Left, g_Right: s32
    struct Point { x, y: s32, }
    struct Setting { width: s32 = 640, height: s32 = 480, ratio: f32 = 1.5, name: string = "first", }
    func small(p: *Point)->s32 => p.x + p.y
    func large(p: *Point, k: s32)->s32
    {
    var sum: s32
    for i in k { sum += Table[i] * small(p) }
    // What can stop the program keeps its place in the sources.
    return sum / p.y
    }
    func fibonacci(n: s32)->s32 => n < 2 ? n : fibonacci(n - 1) + fibonacci(n - 2)
    func even(n: s32)->bool => n == 0 ? true : odd(n - 1)
    func odd(n: s32)->bool => n == 0 ? false : even(n - 1)
    func apply(call: func(s32)->s32, n: s32)->s32 => call(n) + call(n + 1)
    var g_Text = "a text of the program"
    #[Swag.NoInline]
    func find(text: string)->s32
    {
    for name, i in Names { if name == text { return cast(s32, i) } }
    return -1
    }
    func area(it: *const Setting)->s32 => it.width * it.height
    func left(n: s32) { g_Left += n
        g_Right -= n }

    """

const End = """

    #main
    {
    var p = Point{3, 4}
    var setting: Setting
    left(2)
    Swag.print(area(ref setting), " ", setting.ratio, " ", setting.name, " ", find(g_Text), " ", find(setting.name), "\\n")
    Swag.print(large(ref p, 5), " ", fibonacci(10), " ", fibonacci(p.x), " ", even(p.y), " ")
    Swag.print(apply(func(n) => n * 3, 2), " ", Names[p.x - 1], " ", g_Left, " ", g_Right, "\\n")
    }

    """

// Compiles sources with what was kept, then with nothing, and requires the same file.
func requireSame(work: *DriverWorkspace, first, last: string, command = Command, loc = #callerlocation)
{
    Threading.Thread.sleep(5_ms)
    work.add("app/src/a.swg", first)
    work.add("app/src/b.swg", last)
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
}

func replaced(text, from, by: string)->String
{
    var result = String.from(text)
    Swag.require(result.contains(from), from)
    result.replace(from, by)
    return result
}

// Every change gives the file that a compiler without a cache writes, and so does going back.
#test
{
    var work: DriverWorkspace
    work.add("compiler", "1")
    work.add("app/module.swg", "#run {}\n")
    work.options.cacheDirectory = Path.combine(work.directory, "cache")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    requireSame(ref work, Start, End)
    let kept = expect Directory.enumerateFiles(Path.combine(work.directory, "cache/imports"), ".code")
    Swag.require(kept.count == 1)
    let changes: [..] const struct {from, by: string} = [
        {"const Names", "\n\nconst Names"},             // The place of every function
        {"\"two\"", "\"twenty\""},                      // The place of the data
        {"\"three\"", "\"seven\""},                     // A text that only an address in the data leads to
        {"\"one\", \"two\"", "\"two\", \"one\""},       // The same texts at other places
        {"\"three\"", "\"first\""},                     // One text for two addresses
        {"5, 8, 13", "5, 9, 13"},                       // Data that the optimizer reads
        {"height: s32 = 480", "height: s32 = 481"},     // A default value, which no code names
        {"\"first\"", "\"other\""},
        {"p.x + p.y", "p.x * p.y"},     // A function that is copied
        {"n < 2 ? n", "n < 2 ? 1"},     // One that is computed
        {"? true", "? false"},          // One of a cycle
        {"g_Left += n\n    g_Right -= n", "g_Right += n\n    g_Left -= n"},     // The same code with other variables
        {"call(n) + call", "call(n) - call"},
        {"func small(", "func more(n: s32)->s32 => n * fibonacci(n)\nfunc small("}]
    for change in changes
    {
        requireSame(ref work, replaced(Start, change.from, change.by), End)
        requireSame(ref work, Start, End)
    }

    requireSame(ref work, Start, replaced(End, "large(ref p, 5)", "large(ref p, 5), large(ref p, 6)"))
    requireSame(ref work, Start, replaced(End, "large(ref p, 5)", "large(ref p, 5), \"more\", small(ref p)"))
}

// Changes to a closure that was inlined after reading its address from the data invalidate the caller.
#test
{
    const Apply = """
        #[Swag.Inline]
        func apply(call: func||(s32)->s32, n: s32)->s32 => call(n) + call(n + 1)
        """
    const Main = """
        #main
        {
        Swag.print(apply(func(n) => n * 3, 2), apply(func(n) => n + 4, 7))
        }
        """
    var work: DriverWorkspace
    work.add("compiler", "1")
    work.add("app/module.swg", "#run {}\n")
    work.options.cacheDirectory = Path.combine(work.directory, "cache")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    requireSame(ref work, Apply, Main)
    requireSame(ref work, Apply, replaced(Main, "n * 3", "n * 5"))
    requireSame(ref work, Apply, Main)
}

// A function of a cycle that the optimizer leaves as it is gives its new code to those that copied the old one.
#test
{
    const Types = """

        struct Text { items: [64] u64, count: u64, }
        impl Text
        {
        mtd add(value: u64) { .items[.count] = value
            .count += 1 }
        mtd opDrop() { .count = 0 }
        }
        struct Inner { first: u64, }
        struct Names { count: u64, }
        struct Holder { inner: Inner, names: Names, }
        impl Inner
        {
        mtd const walk(text: *Text, n: u32, names: *const Names, holder: *const Holder)
        {
        for i in n
        {
        text.add(holder.pick(i).count)
        text.add(holder.pick(i / 2).count)
        text.add(holder.pick(i / 3).count)
        }
        text.add(names.count)
        }
        }
        impl Holder
        {
        mtd const pick(n: u32)->Text
        {
        var result: Text
        .inner.walk(ref result, n, ref .names, me)
        return result
        }
        }

        """
    const Main  = """

        #[Swag.NoInline]
        func ask(holder: *const Holder, n: u32)->u64
        {
        let text = holder.pick(n)
        return text.items[0]
        }
        #main
        {
        var holder: Holder
        holder.names.count = 7
        Swag.print(ask(ref holder, 0), "\\n")
        }

        """
    var work: DriverWorkspace
    work.add("compiler", "1")
    work.add("app/module.swg", "#run {}\n")
    work.options.cacheDirectory = Path.combine(work.directory, "cache")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    for _ in 3
    {
        requireSame(ref work, Types, Main)
    }

    requireSame(ref work, replaced(Types, "first: u64,", "first: u64, more: u64,"), Main)
}

// The machine code is also kept without the optimizer, and a damaged file is only a file with less in it.
#test
{
    const Checked = "build --module app -od out -bc devmode"
    var work: DriverWorkspace
    work.add("compiler", "1")
    work.add("app/module.swg", "#run {}\n")
    work.options.cacheDirectory = Path.combine(work.directory, "cache")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    requireSame(ref work, Start, End, Checked)
    let imports = Path.combine(work.directory, "cache/imports")
    let kept    = expect Directory.enumerateFiles(imports, ".machine")
    Swag.require(kept.count == 1)
    requireSame(ref work, replaced(Start, "p.x + p.y", "p.x * p.y"), End, Checked)
    requireSame(ref work, Start, replaced(End, "fibonacci(10)", "fibonacci(10), \"more\""), Checked)

    let path  = kept[0].fullName.toString()
    let whole = expect File.readAllBytes(path)
    for step in 1 until 24
    {
        var damaged = whole
        for i in whole.count where i % 24 == cast(u64, step)
        {
            damaged[i] ^= 0x55
        }

        discard expect File.writeAllBytes(path, damaged.toSlice())
        requireSame(ref work, Start, End, Checked)
    }

    discard expect File.writeAllBytes(path, whole.toSlice()[0 until whole.count / 2])
    requireSame(ref work, Start, End, Checked)
}

// Builds the file of a source with the machine code that is kept, and returns the number of functions written again.
//
// With `isMerged`, the variables of the module become a single one, which changes no instruction.
func countWritten(work: *const DriverWorkspace, text: string, isMerged = false)->u64
{
    let file = SourceFile.fromText("test.swg", text)
    var unit: SyntaxUnit
    unit.parse(ref file)
    var program = lowerSources([LoweringSource{ref file, ref unit}], {isFile: true})
    Swag.require(program.errorCount == 0)
    if isMerged
    {
        let variables = ref program.module.variables
        variables.resize(1)
        variables[0].size = program.module.data.count - variables[0].offset
    }

    let path   = Path.combine(work.directory, "test.machine")
    var pieces = X64.KeptPieces{path: path.toString()}
    let known  = expect buildNativeAgain(ref program.module, {output: .Object}, 2, null, ref pieces)
    let plain  = expect buildNative(ref program.module, {output: .Object}, 2)
    Swag.require(known.toSlice() == plain.toSlice())
    return pieces.made
}

// Only the machine code that changed is written again, whatever the numbers of the functions.
#test
{
    var work: DriverWorkspace
    work.add("compiler", "1")
    let text = String.join(Start, End)
    Swag.require(countWritten(ref work, text) > 5)

    // The first function is always written.
    Swag.require(countWritten(ref work, text) <= 2)
    Swag.require(countWritten(ref work, replaced(text, "p.x + p.y", "p.x * p.y")) <= 4)
    Swag.require(countWritten(ref work, String.join(text, "func added(n: s32)->s32 => fibonacci(n) + 1\n#init { g_Left = added(3) }\n")) <= 6)
}

// What can overlap depends on where the variables start and end.
#test
{
    const Text = """

        var g_First, g_Second: [4] u64
        func change(i: u32)->u64
        {
        let value = g_Second[1]
        g_First[i] = 5
        return value + g_Second[1]
        }
        func other(n: u64)->u64 => n * 3
        #main { Swag.print(change(1) + other(2), "\\n") }

        """
    var work: DriverWorkspace
    work.add("compiler", "1")
    Swag.require(countWritten(ref work, Text) > 2)
    let same = countWritten(ref work, Text)
    Swag.require(countWritten(ref work, Text, isMerged: true) > same)
}

// Optimizes a source with what is kept in a file, and returns the functions that were optimized and those that were not.
func countReused(work: *const DriverWorkspace, text: string)->struct {made, reused: u64}
{
    let file = SourceFile.fromText("test.swg", text)
    var unit: SyntaxUnit
    unit.parse(ref file)
    var program = lowerSources([LoweringSource{ref file, ref unit}], {isFile: true})
    Swag.require(program.errorCount == 0)
    let path = Path.combine(work.directory, "test.code")
    var kept = KeptCode{path: path.toString()}
    var names: ModuleNames
    names.read(ref program.module)
    names.readLinks(ref program.module)
    discard placeData(ref program.module, ref names, ref kept.places)
    kept.addSource("test.swg", cast([..] const u8, file.text()))
    names.read(ref program.module)
    optimizeModule(ref program.module, ref names, .Full, 2, code: ref kept)
    let reused = kept.reused.load()
    return {program.module.functions.count - reused, reused}
}

// A change goes to the functions that read the code of the one that changed, and no further.
#test
{
    var work: DriverWorkspace
    work.add("compiler", "1")
    let text  = String.join(Start, End)
    let first = countReused(ref work, text)
    Swag.require(first.reused == 0 and first.made > 5)
    Swag.require(countReused(ref work, text).made == 0)

    // The place of every function, then of the data.
    Swag.require(countReused(ref work, String.join("\n\n", text)).made == 0)
    Swag.require(countReused(ref work, replaced(text, "\" \", fibonacci(10)", "\"  \", fibonacci(10)")).made == 1)

    // Only the caller that copies the function is optimized again, and not the one that calls this caller.
    Swag.require(countReused(ref work, replaced(text, "g_Left += n", "g_Left += n * 2")).made == 2)
    Swag.require(countReused(ref work, replaced(text, "p.x + p.y", "p.x * p.y")).made == 2)
}

// The file is written again as soon as what it does not have holds much of the code, even in a single function.
#test
{
    var work: DriverWorkspace
    work.add("compiler", "1")
    var text = String.from("var g_Values: [6000] u32\n#[Swag.NoInline]\nfunc fill(n: u32)\n{\n")
    for i in 6000
    {
        text += Format.toString("    g_Values[%] = n ^ %\n", i, i * 3 + 1)
    }

    text += "}\n#main { fill(7) }\n"
    let next = replaced(text, "g_Values[7] = n ^ 22", "g_Values[7] = n ^ 23")
    discard countReused(ref work, text)
    discard countWritten(ref work, text)
    Swag.require(countReused(ref work, next).made == 1 and countWritten(ref work, next) != 0)
    Swag.require(countReused(ref work, next).made == 0 and countWritten(ref work, next) <= 2)
}
