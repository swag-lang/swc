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
