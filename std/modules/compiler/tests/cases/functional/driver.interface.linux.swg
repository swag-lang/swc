#global if #os == Swag.TargetOs.Linux
#global private

using Core

// Shows what crosses a library: globals, functions that can fail, errors, interfaces, closures and generic code.
const Provider = """

    #global public

    struct Refused
    {
    public
    {
    using base: Swag.BaseError
    code: s32
    }
    }

    interface Shape { mtd const area()->s32 }
    struct Square { public side: s32 }
    impl Shape for Square { mtd const impl area()->s32 => .side * .side }

    var Count: s32
    var Place: maybe *s32
    private var hidden = 5_s32

    #[Swag.NoInline,]
    public func bump(by = 1_s32)->s32 where ends Place where never allocates { Count += by
        return Count }
    func secret()->s32 where ends hidden => hidden
    func refuse(code: s32)->s32 fail
    {
    if code == 0 { return 7 }
    fail Refused{"refused", code}
    }
    func areaOf(value: const any)->s32
    {
    if let shape = value is Shape { return shape.area() }
    return -1
    }
    func each!{T}(values: [..] const T, call: func||(T)) { for value in values { call(value) }
        Count += hidden }
    func apply(call: func||(s32)->s32)->s32 => call(20)
    {
    func grouped()->s32 => 3
    }

    #init { Count = 1
        Place = ref Count
        Swag.print("provider starts\\n") }
    #drop { Swag.print("provider stops ", Count, "\\n") }
    #test { Swag.require(false) }

    """

const ProviderSetup = "#run { let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.moduleNamespace = \"Provider\" }\n"

const Consumer = """

    using Provider

    struct Pair { x, y: s32 }
    impl Shape for Pair { mtd const impl area()->s32 => .x * .y }

    #init { Count += 1 }
    func check()->s32
    {
    discard bump(4)
    deref unwrap Place += 10
    var code: s32
    discard catch refuse(3) as error { if let refused = error is Refused { code = refused.code } }
    code = code * 10 + (catch refuse(0) orelse 0)
    var sum: s32
    each([1_s32, 2, 3], func|ref sum|(value: s32) { sum += value })
    Swag.print(Count, " ", code, " ", secret() + grouped(), " ", areaOf(Pair{2, 3}), " ", areaOf(Square{4}), " ", areaOf(5), " ", apply(func|sum|(value: s32)->s32 => value + sum), "\\n")
    return Count
    }

    #main { discard check() }
    #test { Swag.require(check() == 21) }

    """

const Expected = "provider starts\n21 37 8 6 16 -1 26\nprovider stops 21\nexit 0\n"

private func makeWorkspace()->DriverWorkspace
{
    var work: #returntype
    work.add("source/provider/module.swg", ProviderSetup)
    work.add("source/provider/src/provider.swg", Provider)
    work.add("consumer/module.swg", "#import(\"provider\")\n")
    work.add("consumer/src/consumer.swg", Consumer)
    return work
}

// Exports the module as a library with its interface, and returns the directory of both.
private func exportProvider(work: *DriverWorkspace, kind, configuration: string)->String
{
    let place = Format.toString("api/provider/%/%/x86_64", kind, configuration)
    work.require(Format.toString("build --module source/provider -ak % -bc % -od % --export-api-dir % -s", kind, configuration, place, place), "exit 0\n")
    return place
}

// A program uses a module through its library, without its sources, and shares its variables.
#test
{
    var work = makeWorkspace()
    for configuration in ["devmode", "release"]
    {
        for kind in ["shared-library", "static-library"]
        {
            let place = exportProvider(ref work, kind, configuration)
            let api   = work.text(Path.combine(place, "src/provider.swg"))
            Swag.require(Utf8.contains(cast([..] const u8, api), "func bump(by = 1_s32)->s32 where ends Place where never allocates\n"), api.toString())
            let options = Format.toString("--module consumer -bc % -od out --import-api-dir api -s", configuration)
            work.require(Format.toString("run %", options), Expected)
            let tested = work.run(Format.toString("test %", options))
            Swag.require(Utf8.contains(cast([..] const u8, tested), "executed=1 failed=0\n"), tested.toString())

            // The library comes with the program.
            let library = Path.combine(work.directory, "out/provider.so")
            Swag.require(File.exists(library) == (kind == "shared-library"))
            if kind == "shared-library"
            {
                expect File.delete(library)
                expect Directory.delete(Path.combine(work.directory, "api", "provider", kind), recurse: true)
            }
        }
    }
}

// A clause of the interface can name a group: a strict program believes each clause of it.
#test
{
    const Strict = """
        #global #[Swag.StrictSafety]
        func held(node: *Provider.Node)->u32
        {
            let value = ref node.value
            Provider.pump()
            return deref value
        }

        #main { Provider.pump() }
        """

    var work: DriverWorkspace
    work.add("source/provider/module.swg", ProviderSetup)
    work.add("source/provider/src/a.swg", "#global public\nstruct Node { public value: u32 }\n#[Swag.EndsGroup]\nfunc released()\n    where ends any Node\n{}\nfunc pump()\n    where ends released\n{}\n")
    work.add("consumer/module.swg", "#import(\"provider\")\n")
    work.add("consumer/src/a.swg", Strict)
    discard exportProvider(ref work, "static-library", "release")
    let result = work.run("sema --module consumer -bc release --import-api-dir api")
    Swag.require(Utf8.contains(cast([..] const u8, result), "a.swg:6:5-11: error[strict_err_ended_view]"), result.toString())
    Swag.require(Utf8.contains(cast([..] const u8, result), "[strict_err_missing_clause]"), result.toString())
}

// The imports of the module make the compiler add sources of its own, which do not move those of the interface.
#test
{
    var work: DriverWorkspace
    work.add("source/base/module.swg", "#run { let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.moduleNamespace = \"Base\" }\n")
    work.add("source/base/src/base.swg", "#global public\nvar Half, Zero: f64\n#init { Half = Swag.sin(Zero) + 0.5 }\n")
    work.add("source/provider/module.swg", String.join("#import(\"base\", location: \"..\")\n", ProviderSetup))
    work.add("source/provider/src/a.swg", "#global public\nfunc first()->s32 => cast(s32, Base.Half * 4)\n")
    work.add("source/provider/src/b.swg", "#global public\nfunc second()->s32\n{\n    let made = 3_s32\n    return made\n}\n")
    let place = exportProvider(ref work, "shared-library", "release")
    Swag.require(work.text(Format.toString("%/src/a.swg", place)) == "#global public\n#[Swag.Foreign(\"provider\", \"Provider.first\")] func first()->s32\n")
    Swag.require(work.text(Format.toString("%/src/b.swg", place)) == "#global public\n#[Swag.Foreign(\"provider\", \"Provider.second\")] func second()->s32\n")

    work.add("consumer/module.swg", "#import(\"provider\")\n")
    work.add("consumer/src/consumer.swg", "#main { Swag.print(Provider.first(), Provider.second(), \"\\n\") }\n")
    work.require("run --module consumer -bc release -od out --import-api-dir api -s", "23\nexit 0\n")
}

// The interface has no code of a function that the library gives, nor what runs by itself.
#test
{
    var work  = makeWorkspace()
    let place = exportProvider(ref work, "shared-library", "release")
    let text  = expect File.readAllText(Path.combine(work.directory, place, "src/provider.swg"))
    for gone in ["Count += by", "#init", "#drop", "#test"]
    {
        Swag.require(not Utf8.contains(cast([..] const u8, text), gone), gone)
    }

    for kept in ["#[Swag.NoInline, Swag.Foreign(\"provider\", \"Provider.bump\")]\npublic func bump(by = 1_s32)->s32 where ends Place where never allocates\n", "Count += hidden", "private var hidden"]
    {
        Swag.require(Utf8.contains(cast([..] const u8, text), kept), kept)
    }
}

// Declarations that an interface has to write again without a change of meaning: values that look like a body, functions
// that share their name, a parameter that makes two functions, and files.
const Declarations = """

    #global public
    struct Box { public size: s32 = 3 }

    func sizeOf(box: Box = {}, more: func()->s32 = func()->s32 { return 4 })->s32 { return box.size + more() }
    func shortSizeOf(box: Box = {})->s32 => box.size
    var Kept: s32
    func keep(box: Box = {}) { Kept += box.size }
    func bothOf(box: Box = {})->struct {first, second: s32} { return {box.size, box.size + 1} }
    func pass(box: #fwd Box)->s32 => box.size

    namespace First { func same()->s32 => 1 }
    namespace Second
    {
    func same()->s32 => 2
    func same(more: s32)->s32 => 20 + more
    func same(text: string)->s32 => 30 + cast(s32, text.count)
    }

    const Near = #include("near.txt")
    const Far  = #include("../far.txt")

    """

const DeclarationsUse = """

    using Provider
    #main
    {
    var box: Box
    keep()
    Swag.print(sizeOf(), " ", shortSizeOf(), " ", bothOf().second, " ", pass(box) + pass(Box{5}), " ", Kept, "\\n")
    Swag.print(First.same(), " ", Second.same(), " ", Second.same(3), " ", Second.same("four"), "\\n")
    Swag.print(cast(string, cast([..] const u8, Near)), " ", cast(string, cast([..] const u8, Far)), "\\n")
    }

    """

private func makeDeclarations()->DriverWorkspace
{
    var work: #returntype
    work.add("source/provider/module.swg", ProviderSetup)
    work.add("source/provider/src/inside/provider.swg", Declarations)
    work.add("source/provider/src/inside/near.txt", "near")
    work.add("source/provider/src/far.txt", "far")
    work.add("consumer/module.swg", "#import(\"provider\")\n")
    work.add("consumer/src/consumer.swg", DeclarationsUse)
    return work
}

// What an interface writes again means the same, and each function keeps a symbol of its own.
#test
{
    for kind in ["shared-library", "static-library"]
    {
        var work = makeDeclarations()
        discard exportProvider(ref work, kind, "release")
        work.require("run --module consumer -bc release -od out --import-api-dir api -s", "7 3 4 8 3\n1 2 23 34\nnear far\nexit 0\n")
    }
}

// A file that is not beside the sources of the module comes with the interface too.
#test
{
    for kind in ["shared-library", "export"]
    {
        var work = makeDeclarations()
        work.add("source/provider/src/inside/provider.swg", "#global public\nconst Far = #include(\"../../../far.txt\")\n")
        work.add("source/far.txt", "away")
        work.add("consumer/src/consumer.swg", "#main { Swag.print(cast(string, cast([..] const u8, Provider.Far)), \"\\n\") }\n")
        discard exportProvider(ref work, kind, "release")
        expect Directory.delete(Path.combine(work.directory, "source"), recurse: true)
        work.require("run --module consumer -bc release -od out --import-api-dir api -s", "away\nexit 0\n")
    }
}

// A library for Windows has the symbols that its interface names, and its import library those that it exports.
#test
{
    var work  = makeDeclarations()
    let place = "api/provider/shared-library/release/x86_64"
    work.require(Format.toString("build --module source/provider --os windows -ak shared-library -bc release -od % --export-api-dir % -s", place, place), "exit 0\n")
    let text    = expect File.readAllText(Path.combine(work.directory, place, "src/inside/provider.swg"))
    let library = expect File.readAllBytes(Path.combine(work.directory, place, "provider.dll"))
    let imports = expect File.readAllBytes(Path.combine(work.directory, place, "provider.lib"))
    for symbol in ["Provider.sizeOf", "Provider.First.same", "Provider.Second.same", "Provider.Second.same#2", "Provider.Second.same#3"]
    {
        let named = Format.toString("#[Swag.Foreign(\"provider\", \"%\")]", symbol)
        Swag.require(Utf8.contains(cast([..] const u8, text), named.toString()), named.toString())
        Swag.require(Utf8.contains(library.toSlice(), Format.toString("%\0", symbol).toString()), symbol)
    }

    Swag.require(Utf8.contains(imports.toSlice(), "__imp_sizeOf\0"))
    Swag.require(Utf8.contains(library.toSlice(), "\0sizeOf\0"))
    work.require("build --module consumer --os windows -bc release -od out --import-api-dir api -s", "exit 0\n")

    // Without an interface, a function whose short name is taken is exported by its whole name.
    work.require("build --module source/provider --os windows -ak shared-library -bc release -od alone -s", "exit 0\n")
    let named = expect File.readAllBytes(Path.combine(work.directory, "alone/provider.lib"))
    Swag.require(Utf8.contains(named.toSlice(), "__imp_same\0"))
    Swag.require(Utf8.contains(named.toSlice(), "__imp_Provider.Second.same\0"))
}

// Sources that are no module take the interface by its files.
#test
{
    var work  = makeWorkspace()
    let place = exportProvider(ref work, "shared-library", "release")
    work.require(Format.toString("run -f consumer/src/consumer.swg -bc release -od out --import-api-file %/src/provider.swg -s", place), Expected)
    work.add("folder.swg", "const A = #run Provider.bump()\n#main {}\n")
    let folded = work.run(Format.toString("build -f folder.swg -bc release -od out --import-api-file %/src/provider.swg", place))
    Swag.require(Utf8.contains(cast([..] const u8, folded), "only the library 'provider' holds the code of 'Provider.bump'"), folded.toString())
}

// What names no interface is refused.
#test
{
    var work = makeWorkspace()
    const Cases: [..] const struct {options, message: string} = [
        {options: "--module consumer --import-api-dir none",                                  message: "cannot import module 'provider'"},
        {options: "-f consumer/src/consumer.swg --import-api-file consumer/src/consumer.swg", message: "it belongs to no interface"},
        {options: "-f source/provider/src/provider.swg --import-api-file none.swg",           message: "it belongs to no interface"},
        {options: "-w source --export-api-dir api",                                           message: "argument '--workspace' cannot be combined with '--export-api-dir'"}]
    for ref it in Cases
    {
        let actual = work.run(Format.toString("build %", it.options))
        Swag.require(Utf8.contains(cast([..] const u8, actual), it.message), actual.toString())
    }
}

// A foreign function follows the convention of Swag unless it names another one. Both agree on simple values.
#test
{
    var work: DriverWorkspace
    work.add("use.swg", "#[Swag.Foreign(\"libc.so.6\")]\nfunc abs(value: s32)->s32\n#main { Swag.print(abs(-3), \"\\n\") }\n")
    for engine in ["jit", "native"]
    {
        work.require(Format.toString("run -f use.swg -e % -od out -s", engine), "3\nexit 0\n")
    }
}
