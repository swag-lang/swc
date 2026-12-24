#global internal

using Core

// A directory that keeps results from one program to the next.
struct ResultStore
{
    directory: String
}

impl ResultStore
{
    func create()->ResultStore
    {
        return {Path.combine(Env.getSpecialDirectory(Env.SpecialDirectory.Temp), Format.toString("swag_results_%", Guid64.random()))}
    }

    mtd opDrop() { discard catch Directory.delete(.directory, recurse: true) }

    mtd const files()->Array!{File.FileInfo} => expect Directory.enumerate(.directory, {wantDirectories: false})

    // Compiles a program, whose data must be the one that a compilation without results gives, and requires the number of
    // results that it found and that it wrote.
    #[Swag.Discardable]
    mtd const compile(source: string, reused, kept: u32, options: LoweringOptions = {}, loc = #callerlocation)->LoweredProgram
    {
        let file = SourceFile.fromText("test.swg", source)
        var unit, other: SyntaxUnit
        unit.parse(ref file)
        other.parse(ref file)
        var choices = options
        let plain   = lowerSources([LoweringSource{ref file, ref other}], choices)
        choices.evaluations   = .directory.toString()
        choices.evaluationKey = choices.evaluationKey.count != 0 ? choices.evaluationKey : "one"
        var result = lowerSources([LoweringSource{ref file, ref unit}], choices)
        Swag.require(result.errorCount == 0, unit.diagnostics.items.isEmpty() ? result.addedError.toString() : unit.diagnostics.items[0].message.toString(), loc)
        Swag.require(result.reused == reused and result.kept == kept, Format.toString("% reused and % kept", result.reused, result.kept), loc)
        Swag.require(plain.errorCount == 0 and isSameData(ref plain.module, ref result.module), "the data is not the same", loc)
        return result
    }
}

func isSameData(a, b: *const IrModule)->bool
{
    if not Slice.equals(a.data.toSlice(), b.data.toSlice()) or
       a.relocations.count != b.relocations.count or
       a.variables.count != b.variables.count
    {
        return false
    }

    for ref item, i in a.relocations
    {
        let other = ref b.relocations[i]
        if item.offset != other.offset or
           item.target != other.target or
           item.isFunction != other.isFunction or
           item.parts != other.parts
        {
            return false
        }
    }

    for ref item, i in a.variables
    {
        let other = ref b.variables[i]
        if item.offset != other.offset or
           item.size != other.size or
           item.isConstant != other.isConstant
        {
            return false
        }
    }

    return true
}

// A long evaluation, where a function that only another one calls uses a constant and a variable.
const Long = """
    const Factor = 31_u32
    var g_Start = 5_u32
    func step(x, i: u32)->u32 => x * #wrap Factor + #wrap i
    func turn(x, i: u32)->u32 => (step(x, i) >> 1) + 1
    func work()->u32
    {
        var x = g_Start
        for i in 100000_u32 { x = turn(x, i) }
        return x
    }
    const Result = #run work()
    #main { Swag.print(Result) }
    """

// Returns a program with another text in it.
func changed(source, text, other: string)->String
{
    var result = String.from(source)
    result.replace(text, other)
    Swag.require(result != source, text)
    return result
}

// The second program finds the result, unless something that it comes from changed.
#test
{
    let store = ResultStore.create()
    store.compile(Long, 0, 1)
    store.compile(Long, 1, 0)

    // What comes before moves the code and the data, and changes neither.
    let moved = Format.toString("func other(x: s32)->s32 => x * 3\nconst Text = \"more\"\nvar g_Other: [300] u8\n#main { Swag.print(other(2), Text, g_Other[1]) }\n%", changed(Long, "#main", "func last()"))
    store.compile(moved, 1, 0)

    // A function reached through two others, a constant, a variable, and a check.
    store.compile(changed(Long, "+ #wrap i", "- #wrap i"), 0, 1)
    store.compile(changed(Long, "31_u32", "33_u32"), 0, 1)
    store.compile(changed(Long, "5_u32", "6_u32"), 0, 1)
    store.compile(Long, 0, 1, {safety: {overflow: false}})

    // The compiler, and a program that asks to use nothing.
    store.compile(Long, 0, 1, {evaluationKey: "two"})
    store.compile(Long, 0, 0, {skipsKept: true})
    store.compile(Long, 1, 0)
}

// A tag that the sources read is only in the key when the code depends on it.
#test
{
    let store  = ResultStore.create()
    let source = changed(Long, "= 31_u32", "= #gettag(\"factor\", u32, 31)")
    let tags   = [CompilerTag{name: "factor", kind: .Unsigned, bits: 33}]
    store.compile(source, 0, 1)
    store.compile(source, 0, 1, {tags: tags})
    store.compile(source, 1, 0, {tags: tags})
    store.compile(source, 1, 0)
}

// The result keeps its texts, what its pointers lead to, and the addresses of the program.
#test
{
    const Source = """
        struct Item
        {
            text:  string
            place: maybe *const s32
            next:  maybe *const Item
            call:  maybe func(s32)->s32
            bound: any
            list:  [..] const string
        }
        const Texts = ["a", "bc", "a", ""]
        var g_Value = 7_s32
        func twice(x: s32)->s32 => x * 2
        func thrice(x: s32)->s32 => x * 3
        func one(text: string, isOdd: bool)->Item
        {
            return {text: text, place: ref g_Value, next: null, call: isOdd ? ref twice : ref thrice, bound: "bc", list: @Texts}
        }
        func make()->[2] Item
        {
            var x = 1_u32
            for i in 100000_u32 { x = x * #wrap 31 + #wrap i }
            return [one("same", x & 1 != 0), one("bc", x & 1 == 0)]
        }
        const Items = #run make()
        #main { for ref item in Items { Swag.print(item.text, item.call!(2), deref unwrap item.place, item.list.count, item.list[1], assume cast(string, item.bound)) } }
        """
    let store  = ResultStore.create()
    let source = changed(Source, "@Texts", "Texts")
    store.compile(source, 0, 1)
    store.compile(source, 1, 0)
}

// An evaluation that can take an address for a number needs a second build to give the same result.
#test
{
    let store  = ResultStore.create()
    let source = changed(Long, "return x", "return cast(u64, ref x) == 1 ? 0 : x")
    store.compile(source, 0, 1)
    store.compile(source, 0, 1)
    store.compile(source, 1, 0)
}

// Two builds that find another result make it useless for good.
#test
{
    let store = ResultStore.create()
    let key: Semantic.EvaluationKey = [1, 2]
    for value, i in [1_u8, 2, 2, 2]
    {
        var cache: Semantic.EvaluationCache
        cache.open(store.directory, "one", true)
        var log: Semantic.ResultLog
        log.bytes.add(value)
        cache.writeResult(key, ref log, 0, false)
        Swag.require(cache.kept == (i < 2 ? 1_u32 : 0))
        var found: Semantic.ResultLog
        var steps: s64
        Swag.require(not cache.readResult(key, ref found, ref steps))
    }
}

// What an evaluation says or changes is not in its result.
#test
{
    const Sources = [
        changed(Long, "return x", "Swag.print(\"told\"); return x"),
        changed(Long, "return x", "g_Start = 9; return x")]
    let store = ResultStore.create()
    for ref source in Sources
    {
        store.compile(source.toString(), 0, 0)
        store.compile(source.toString(), 0, 0)
    }
}

// A file that something changed is not used, and is written again.
#test
{
    let store = ResultStore.create()
    store.compile(Long, 0, 1)
    let path  = store.files()[0].fullName
    var bytes = expect File.readAllBytes(path)
    for i in [0_u64, 20, bytes.count / 2, bytes.count - 1]
    {
        bytes[i] ^= 1
        expect File.writeAllBytes(path, bytes.toSlice())
        store.compile(Long, 0, 1)
        bytes = expect File.readAllBytes(path)
    }

    for size in [0_u64, 7, bytes.count / 2, bytes.count - 1]
    {
        expect File.writeAllBytes(path, bytes.toSlice()[0 until size])
        store.compile(Long, 0, 1)
    }

    store.compile(Long, 1, 0)
    Swag.require(store.files().count == 1)
}
