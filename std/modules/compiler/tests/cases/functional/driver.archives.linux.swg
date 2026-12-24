#global if #os == Swag.TargetOs.Linux
#global private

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
        func addTo(value: s32)->s32 { total += abs(value); return total }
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
        let all     = cast(Total, unwrap library.symbol("all"))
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
    const Cases: [..] const {link, name, message: string} = [
        {link: "none.a", name: "addTo", message: "the archive 'none.a' cannot be read"},
        {link: "text.a", name: "addTo", message: "'text.a' is not an object for Linux on x86-64"},
        {link: "provider.a", name: "other", message: "the archive 'provider.a' does not define 'other'"},
        {link: "provider.a", name: "addTo", message: "'provider.o' needs 'missing', which no archive and no library defines"}]
    for ref it in Cases
    {
        work.add("use.swg", Format.toString("#[Swag.Foreign(\"x\", link: \"%\", callconv: .C)]\nfunc %()\n#main { %() }\n", it.link, it.name, it.name))
        let actual = work.run("build -f use.swg -od out")
        Swag.require(Utf8.contains(cast([..] const u8, actual), it.message), actual.toString())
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
    Swag.require(Utf8.contains(cast([..] const u8, actual), "exit 0\n"), actual.toString())
    Swag.require(not Directory.exists(Path.combine(work.directory, "out")))
}
