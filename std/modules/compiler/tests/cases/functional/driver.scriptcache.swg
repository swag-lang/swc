#global private

using Core

const Script = """
    #import("lib", location: "modules")
    const Text = #include("text.txt")
    #main
    {
        for text, i in Swag.args() where i != 0 { Swag.print(text, "|") }
        Swag.print(Lib.twice(21), " ", Text.count, "\\n")
        Swag.assert(Swag.args().count < 3, "too many")
    }
    """

const Library = "#global public\nfunc twice(x: s32)->s32 => x * 2\n"

// Returns the dates of the files that the cache holds, which change when a script is compiled again.
func cached(work: *const DriverWorkspace)->Array!{Time.DateTime}
{
    var result: #returntype
    let files = catch Directory.enumerateFiles(work.options.cacheDirectory)
    {
        return result
    }

    for ref file in files
    {
        result.add(file.lastWriteTime)
    }

    return result
}

// Requires what a script writes, and that it was compiled again or not.
func requireRun(work: *DriverWorkspace, command, expected: string, isKept: bool, loc = #callerlocation)
{
    // A date holds milliseconds.
    Threading.Thread.sleep(5_ms)
    let before = cached(work)
    work.require(command, expected, loc)
    let after = cached(work)
    Swag.require((before.count == after.count and Slice.equals(before.toSlice(), after.toSlice())) == isKept, "the cache is not used as expected", loc)
}

// The second run of a script uses the code of the first one, until something that it comes from changes.
#test
{
    var work: DriverWorkspace
    work.add("a.swgs", Script)
    work.add("text.txt", "abc")
    work.add("compiler", "1")
    work.add("modules/lib/module.swg", "#run {}\n")
    work.add("modules/lib/src/lib.swg", Library)
    work.options.cacheDirectory = Path.combine(work.directory, "cache/scripts")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    requireRun(ref work, "a.swgs", "42 3\nexit 0\n", false)
    requireRun(ref work, "a.swgs", "42 3\nexit 0\n", true)
    requireRun(ref work, "a.swgs one", "one|42 3\nexit 0\n", true)

    // An error names its place in the source.
    let stopped = work.run("a.swgs one two")
    Swag.require(Utf8.contains(cast([..] const u8, stopped), "a.swgs:8:6-12: error[") and
                 Utf8.contains(cast([..] const u8, stopped), "exit 5\n"),
                 stopped.toString())

    // A run can ask to compile the script again.
    requireRun(ref work, "--rebuild a.swgs", "42 3\nexit 0\n", false)
    requireRun(ref work, "a.swgs", "42 3\nexit 0\n", true)

    // Each configuration has its own code.
    requireRun(ref work, "-bc release a.swgs", "42 3\nexit 0\n", false)
    requireRun(ref work, "-bc release a.swgs", "42 3\nexit 0\n", true)
    requireRun(ref work, "a.swgs", "42 3\nexit 0\n", true)

    // The source, the file that it includes, a module, its sources, and the compiler.
    work.add("text.txt", "abcd")
    requireRun(ref work, "a.swgs", "42 4\nexit 0\n", false)
    work.add("modules/lib/src/lib.swg", "#global public\nfunc twice(x: s32)->s32 => x * 3\n")
    requireRun(ref work, "a.swgs", "63 4\nexit 0\n", false)
    work.add("modules/lib/src/more.swg", "func more() {}\n")
    requireRun(ref work, "a.swgs", "63 4\nexit 0\n", false)
    work.add("modules/lib/module.swg", "#run { }\n")
    requireRun(ref work, "a.swgs", "63 4\nexit 0\n", false)
    work.add("compiler", "2")
    requireRun(ref work, "a.swgs", "63 4\nexit 0\n", false)
    work.add("a.swgs", "#main { Swag.print(\"other\\n\") }\n")
    requireRun(ref work, "a.swgs", "other\nexit 0\n", false)
    requireRun(ref work, "a.swgs", "other\nexit 0\n", true)
}

// A damaged file is not used, and a module that comes to a place searched before is.
#test
{
    var work: DriverWorkspace
    work.add("a.swgs", "#import(\"lib\", location: \"lib\")\n#main { Swag.print(Lib.twice(21), \"\\n\") }\n")
    work.add("compiler", "1")
    work.add("lib/lib/module.swg", "#run {}\n")
    work.add("lib/lib/src/lib.swg", Library)
    work.options.cacheDirectory = Path.combine(work.directory, "cache")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    requireRun(ref work, "a.swgs", "42\nexit 0\n", false)
    let files = expect Directory.enumerateFiles(work.options.cacheDirectory)
    Swag.require(files.count == 1)
    var bytes = expect File.readAllBytes(files[0].fullName)
    bytes[bytes.count / 2] ^= 1
    expect File.writeAllBytes(files[0].fullName, bytes.toSlice())
    requireRun(ref work, "a.swgs", "42\nexit 0\n", false)
    work.add("lib/modules/lib/module.swg", "#run {}\n")
    work.add("lib/modules/lib/src/lib.swg", "#global public\nfunc twice(x: s32)->s32 => x\n")
    requireRun(ref work, "a.swgs", "21\nexit 0\n", false)
}

// A script knows when no argument asks for the sandbox. Its code then leaves out what makes one, so that an argument
// that asks for it compiles the script again.
#test
{
    var work: DriverWorkspace
    work.add("a.swgs", "#main { Swag.print(#hastag(\"Swag.NoSandboxArgument\"), \"\\n\") }\n")
    work.add("compiler", "1")
    work.options.cacheDirectory = Path.combine(work.directory, "cache/scripts")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    requireRun(ref work, "a.swgs one", "true\nexit 0\n", false)
    requireRun(ref work, "a.swgs", "true\nexit 0\n", true)
    requireRun(ref work, "a.swgs swag.sandbox=x", "false\nexit 0\n", false)
    requireRun(ref work, "a.swgs swag.sandbox=y", "false\nexit 0\n", true)
}

// Scripts share the syntax of the modules that they import.
#test
{
    var work: DriverWorkspace
    let text = "#import(\"lib\", location: \"modules\")\n#main { Swag.print(Lib.half(%), \"\\n\") }\n"
    work.add("a.swgs", Format.toString(text, 8).toString())
    work.add("b.swgs", Format.toString(text, 6).toString())
    work.add("c.swgs", Format.toString(text, 5).toString())
    work.add("d.swgs", Format.toString(text, 4).toString())
    work.add("compiler", "1")
    work.add("modules/lib/module.swg", "#run {}\n")
    work.add("modules/lib/src/lib.swg", "#global public\nfunc half(x: s32)->s32\n{\n    Swag.assert(x % 2 == 0, \"odd\")\n    return x / 2\n}\n")
    work.add("modules/lib/src/none.swg", "#global if #os == Swag.TargetOs.Windows and #os == Swag.TargetOs.Linux\nfunc none() {}\n")
    work.options.cacheDirectory = Path.combine(work.directory, "cache")
    work.options.compiler       = Path.combine(work.directory, "compiler")
    let kept = Path.combine(work.directory, "cache/modules")
    work.require("a.swgs", "4\nexit 0\n")
    let first = expect Directory.enumerateFiles(kept)
    Swag.require(first.count == 1)
    Threading.Thread.sleep(5_ms)
    work.require("b.swgs", "3\nexit 0\n")
    let second = expect Directory.enumerateFiles(kept)
    Swag.require(second.count == 1 and second[0].lastWriteTime == first[0].lastWriteTime)

    // An error in the module names its place, and a file that something damaged is not used.
    Swag.require(Utf8.contains(cast([..] const u8, work.run("c.swgs")), "lib.swg:4:"))
    var bytes = expect File.readAllBytes(first[0].fullName)
    bytes[bytes.count - 20] ^= 1
    discard expect File.writeAllBytes(first[0].fullName, bytes.toSlice())
    work.require("d.swgs", "2\nexit 0\n")
    let last = expect File.readAllBytes(first[0].fullName)
    Swag.require(last.count == bytes.count and last[bytes.count - 20] != bytes[bytes.count - 20])
}

// The cache gives back what the parser made.
#test
{
    var work: DriverWorkspace
    var long = String.from("const Long = \"")
    for 70000
    {
        long.append('x'_u8)
    }

    long.append("\"\n")
    work.add("src/a.swg", Library)
    work.add("src/b.swg", long.toString())
    work.add("src/c.swg", "")
    work.add("src/d.swg", "#global if #os == Swag.TargetOs.Windows and #os == Swag.TargetOs.Linux\nfunc none() {}\n")
    work.add("compiler", "1")
    work.options.compiler = Path.combine(work.directory, "compiler")
    let source = Path.combine(work.directory, "src")
    var paths: Array!{String}
    for name in ["a.swg", "b.swg", "c.swg", "d.swg"]
    {
        paths.add(Path.combine(source, name))
    }

    var made, read: Driver.SourceSet
    made.load(paths.toSlice(), 1)
    var cache: Driver.SyntaxCache
    cache.open(work.directory, ref work.options, source, 0)
    Swag.require(cache.isOpen() and not cache.load(ref read, 1) and Driver.SyntaxCache.accepts(ref made))
    cache.save(ref made)
    Swag.require(cache.load(ref read, 2) and read.files.count == 4)
    for i in 4
    {
        let a = ref made.units[i]
        let b = ref read.units[i]
        Swag.require(made.files[i].path == read.files[i].path and made.files[i].text() == read.files[i].text())
        Swag.require(Memory.compare(made.files[i].start(), read.files[i].start(), made.files[i].count() + SourceFile.Padding) == 0)
        Swag.require(a.tokens.items.count == b.tokens.items.count and a.tokens.skipped == b.tokens.skipped)
        Swag.require(a.tree.nodes.count == b.tree.nodes.count and a.tree.root == b.tree.root)
        for j in a.tokens.items.count
        {
            Swag.require(a.tokens.lengthOf(cast(u32, j)) == b.tokens.lengthOf(cast(u32, j)))
        }
    }
}

// The mistakes that the values prove come in the order of the functions, whatever the threads that look for them.
#test
{
    var work:   DriverWorkspace
    var source: String
    for i in 100
    {
        let text = i % 25 == 3 ? "func value%()->s32 { let x: s32 = 0; return 5 / x; }\n" : "func value%()->s32 => 1\n"
        source.append(Format.toString(text, i))
    }

    source.append("#main { var x = 0; ")
    for i in 100
    {
        source.append(Format.toString("x += value%(); ", 99 - i))
    }

    source.append("}\n")
    work.add("a.swgs", source.toString())
    let expected = work.run("-j 1 a.swgs")
    for line in [4, 29, 54, 79]
    {
        let place = Format.toString("a.swgs:%:", line)
        Swag.require(Utf8.contains(cast([..] const u8, expected), place.toString()), expected.toString())
    }

    for 5
    {
        let result = work.run("-j 4 a.swgs")
        Swag.require(result == expected, result.toString())
    }
}
