#global if #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

using Core

#[Swag.CallingConvention(.C)]
alias Total = func()->s32

// Functions for programs of other languages, with data, addresses in it, and functions of the C library.
const Provider = """

    #global public
    const Names: [3] string = ["zero", "one", "two"]
    var total = 5

    #[Swag.Foreign("c", callconv: .C)]
    func abs(value: s32)->s32
    #[Swag.Foreign("m", callconv: .C)]
    func floor(value: f64)->f64

    #[Swag.CallingConvention(.C)]
    {
    func lengthOf(index: s32)->s32 => cast(s32, Names[index].count)
    func addTo(value: s32)->s32 { total += abs(value)
        return total }
    func lowOf(value: f64)->s32 => cast(s32, floor(value))
    }

    """

const Consumer = """

    #[Swag.Foreign("provider", link: "%", callconv: .C)]
    {
    func lengthOf(index: s32)->s32
    func addTo(value: s32)->s32
    func lowOf(value: f64)->s32
    }

    #[Swag.CallingConvention(.C)]
    public func all()->s32 => addTo(-3) * 100 + lengthOf(2) * 10 + lowOf(4.5)

    #main { Swag.print(all(), "\\n") }
    #test { Swag.require(all() == 834) }

    """

// A program holds the functions of an archive or of an object, and runs and tests as a file.
#test
{
    var work: DriverWorkspace
    work.add("provider.swg", Provider)
    for file, i in ["provider.a", "provider.o"]
    {
        let kind   = i ? "object" : "static-library"
        let source = Format.toString("use%.swg", i)
        work.add(source, Format.toString(Consumer, file))
        work.require(Format.toString("build -f provider.swg -ak % -od . -s", kind), "exit 0\n")
        for configuration in ["devmode", "release"]
        {
            work.require(Format.toString("run -f % -bc % -od out -s", source, configuration), "834\nexit 0\n")
            let tested = work.run(Format.toString("test -f % -bc % -od out -s", source, configuration))
            Swag.require(Utf8.endsWith(cast([..] const u8, tested), "executed=1 failed=0\nexit 0\n"), tested.toString())
        }

        // A shared library holds them too.
        work.require(Format.toString("build -f % -ak shared-library -od out -s", source), "exit 0\n")
        var library = expect NativeLibrary.load(Path.combine(work.directory, Format.toString("out/use%.so", i)))
        var all: Total
        #[Swag.Trusted("the compiled export all has the Total signature and C calling convention")]
        {
            all = cast(Total, unwrap library.symbol("all"))
        }
        Swag.require(all() == 834)
        library.close()
    }
}

// What cannot be linked says why.
#test
{
    var work: DriverWorkspace
    work.add("provider.swg", "#[Swag.Foreign(\"other\", callconv: .C)]\nfunc missing()\npublic func addTo() { missing() }\n")
    work.add("text.a", "not an archive")
    work.require("build -f provider.swg -ak static-library -od . -s", "exit 0\n")
    const Cases: [..] const struct {link, name, message: string} = [
        {link: "none.a",     name: "addTo", message: "the archive 'none.a' cannot be read"},
        {link: "text.a",     name: "addTo", message: "'text.a' is not an object for Linux on x86-64"},
        {link: "provider.a", name: "other", message: "the archive 'provider.a' does not define 'other'"},
        {link: "provider.a", name: "addTo", message: "'provider.o' needs 'missing', which no archive and no library defines"}]
    for ref it in Cases
    {
        work.add("use.swg", Format.toString("#[Swag.Foreign(\"x\", link: \"%\", callconv: .C)]\nfunc %()\n#main { %() }\n", it.link, it.name, it.name))
        let actual = work.run("build -f use.swg -od out")
        requirePart(actual, it.message)
    }
}

// A static library for Windows is an archive with both lists of names.
#test
{
    var work: DriverWorkspace
    work.add("provider.swg", Provider)
    work.require("build -f provider.swg --os windows -ak static-library -od . -s", "exit 0\n")
    let bytes = expect File.readAllBytes(Path.combine(work.directory, "provider.lib"))
    let text  = cast(string, bytes.toSlice())
    Swag.require(text[until 8] == "!<arch>\n" and Utf8.contains(cast([..] const u8, text), "addTo"))
}

// An interface module makes no file.
#test
{
    var work: DriverWorkspace
    work.add("provider.swg", Provider)
    let actual = work.run("build -f provider.swg -ak export -od out")
    requirePart(actual, "exit 0\n")
    Swag.require(not Directory.exists(Path.combine(work.directory, "out")))
}

// A program that holds an archive or an object runs what it asks for at its start and at its end.
#test
{
    const Started = """

        #global public
        var total = 5
        var table: [4] s32

        #init { total = 40
            table[2] = 2 }
        #drop { Swag.print("dropped\\n") }

        #[Swag.CallingConvention(.C)]
        func count()->s32 => total + table[2]

        """

    var work: DriverWorkspace
    work.add("provider.swg", Started)
    for file, i in ["provider.a", "provider.o"]
    {
        let kind = i ? "object" : "static-library"
        work.add("use.swg", Format.toString("#[Swag.Foreign(\"provider\", link: \"%\", callconv: .C)]\nfunc count()->s32\n#main { Swag.print(count(), \"\\n\") }\n", file))
        for configuration in ["devmode", "release"]
        {
            work.require(Format.toString("build -f provider.swg -ak % -bc % -od . -s", kind, configuration), "exit 0\n")
            work.require(Format.toString("build -f use.swg -bc % -od out -s", configuration), "exit 0\n")
            let printed = expect Env.runProcess(Env.StartInfo{fileName: Path.combine(work.directory, "out/use"), standardOutput: .Pipe})
            Swag.require(String.from(printed.standardOutput()) == "42\ndropped\n", String.from(printed.standardOutput()).toString())
        }
    }

    // Two of them start in the order of the program, each once, and end in the opposite one.
    for name in ["one", "two"]
    {
        work.add(Format.toString("%.swg", name), Format.toString("#init { Swag.print(\"+%\") }\n#drop { Swag.print(\"-%\") }\n#[Swag.CallingConvention(.C)]\npublic func get%() {}\n", name, name, name))
        work.require(Format.toString("build -f %.swg -ak static-library -od . -s", name), "exit 0\n")
    }

    work.add("both.swg", """

        #[Swag.Foreign("a", link: "one.a", callconv: .C)]
        func getone()
        #[Swag.Foreign("b", link: "two.a", callconv: .C)]
        func gettwo()
        #main { getone()
            gettwo()
            Swag.print(" main ") }
        #[Swag.CallingConvention(.C)]
        public func use() { getone()
            gettwo() }

        """)
    work.require("build -f both.swg -od out -s", "exit 0\n")
    let printed = expect Env.runProcess(Env.StartInfo{fileName: Path.combine(work.directory, "out/both"), standardOutput: .Pipe})
    Swag.require(String.from(printed.standardOutput()) == "+one+two main -two-one", String.from(printed.standardOutput()).toString())

    // A library that holds them ends them when it is unloaded, and leaves nothing for the end of the process.
    work.require("build -f both.swg -ak shared-library -od out -s", "exit 0\n")
    work.add("load.swg", Format.toString("""

        #[Swag.Foreign("libc.so.6", callconv: .C)]
        {
        func dlopen(path: *const u8, flags: s32)->maybe *void
        func dlclose(library: *void)->s32
        }

        #main
        {
        var path: string = "%\\0"
        let library = unwrap dlopen(ref path[0], 2)
        Swag.print(" loaded ")
        discard dlclose(library)
        Swag.print(" unloaded")
        }

        """, Path.combine(work.directory, "out/both.so")))
    work.require("build -f load.swg -od out -s", "exit 0\n")
    let loaded = expect Env.runProcess(Env.StartInfo{fileName: Path.combine(work.directory, "out/load"), standardOutput: .Pipe})
    Swag.require(loaded.exitCode() == 0, Format.toString("exit %", loaded.exitCode()))
    Swag.require(String.from(loaded.standardOutput()) == "+one+two loaded -two-one unloaded", String.from(loaded.standardOutput()).toString())
}
