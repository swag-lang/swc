#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

using Core

const Base = """

    #global public
    struct Noisy { public id: s32 }
    impl Noisy { mtd opDrop() { Swag.print("drop ", .id, " ") } }
    var Both = Noisy{1}
    var Alone = Noisy{2}
    func useBoth() { Both.id += 10 }
    func useAlone() { Alone.id += 10 }

    """

const Provider = """

    #global public
    #global using Base
    var Kept = Noisy{3}
    func useKept() { Kept.id += 10
        useBoth()
        useAlone() }
    #drop { Swag.print("-provider ")
        useBoth() }

    """

const Consumer = """

    using Base, Provider
    var Mine = Noisy{4}
    #drop { Swag.print("-consumer ")
        useKept() }
    #main { useKept()
        useBoth()
        Swag.print("main ") }

    """

private func setupOf(name: string)->String => Format.toString("#run { let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.moduleNamespace = \"%\" }\n", name)

// Each variable ends once, in the file that owns it, and after every module that can use it: the program owns the one
// of the third module that it names, and the library the one that only itself names.
#test
{
    var work: DriverWorkspace
    work.add("base/module.swg", setupOf("Base"))
    work.add("base/src/base.swg", Base)
    work.add("provider/module.swg", String.join("#import(\"base\", location: \"..\")\n", setupOf("Provider").toString()))
    work.add("provider/src/provider.swg", Provider)
    work.add("consumer/module.swg", "#import(\"provider\")\n#import(\"base\", location: \"..\")\n")
    work.add("consumer/src/consumer.swg", Consumer)
    for kind in ["shared-library", "static-library"]
    {
        let place = Format.toString("api/provider/%/release/x86_64", kind)
        work.require(Format.toString("build --module provider -ak % -bc release -od % --export-api-dir % -s", kind, place, place), "exit 0\n")
        work.require("run --module consumer -bc release -od out --import-api-dir api -s", "main -consumer drop 4 -provider drop 23 drop 22 drop 41 exit 0\n")
        expect Directory.delete(Path.combine(work.directory, "api"), recurse: true)
    }
}

const Counted = """

    #global public
    var Starts = 0
    #init { Starts += 1
        Swag.print("+base", Starts, " ") }
    #premain { Swag.print("^base ") }
    #drop { Swag.print("-base", Starts, " ") }
    func use(user: string) { Swag.print(user, Starts, " ") }

    """

const User = """

    #global public
    #global using Base
    #init { use("+NAME") }
    #premain { Swag.print("^NAME ") }
    #drop { use("-NAME") }
    func useNAME() { use("NAME") }

    """

const Program = """

    using Base, First, Second
    #init { use("+program") }
    #premain { Swag.print("^program ") }
    #drop { use("-program") }
    #main { useFirst()
        useSecond()
        use("main") }

    """

// A module that two libraries and the program take from its sources starts once, before all that use it, and ends once,
// after them.
#test
{
    const Import    = "#import(\"base\", location: \"..\")\n"
    const Libraries = "#import(\"First\")\n#import(\"Second\")\n"
    const Order     = "+base1 +First1 ^base ^First +Second1 ^Second +program1 ^program First1 Second1 main1 -program1 -Second1 -First1 -base1 exit 0\n"

    var work: DriverWorkspace
    work.add("base/module.swg", setupOf("Base"))
    work.add("base/src/base.swg", Counted)
    for name in ["First", "Second"]
    {
        var source = String.from(User)
        source.replace("NAME", name)
        work.add(Format.toString("%/module.swg", name), String.join(Import, setupOf(name).toString()))
        work.add(Format.toString("%/src/user.swg", name), source)
    }

    work.add("program/src/program.swg", Program)
    for kind in ["shared-library", "static-library"]
    {
        for name in ["First", "Second"]
        {
            let place = Format.toString("api/%/%/release/x86_64", name, kind)
            work.require(Format.toString("build --module % -ak % -bc release -od % --export-api-dir % -s", name, kind, place, place), "exit 0\n")
        }

        // The place of the imports changes nothing.
        for imports in [String.join(Libraries, Import), String.join(Import, Libraries)]
        {
            work.add("program/module.swg", imports.toString())
            work.require("run --module program -bc release -od out --import-api-dir api -s", Order)
        }

        expect Directory.delete(Path.combine(work.directory, "api"), recurse: true)
    }
}

const Loaded = """

    #global public
    struct M { drops: maybe *s32 }
    impl M { mtd opDrop() { if let drops = .drops { deref drops += 1 } } }
    var Kept: M
    #drop { if let drops = Kept.drops { deref drops += 10 } }
    func count(drops: *s32) { Kept.drops = drops }

    """

const Loader = #raw """

    #[Swag.Foreign(module: "libc.so.6", callconv: .C)]
    {
    func dlopen(path: [*] const u8, flags: s32)->maybe *void
    func dlsym(library: *void, name: [*] const u8)->maybe *void
    func dlclose(library: *void)->s32
    }
    const Library = "@PATH@"
    #main
    {
    var drops: s32
    for _ in 3
    {
    let library = unwrap dlopen(Library.buffer, 2)
    cast(func(*s32), unwrap dlsym(library, "count".buffer))(ref drops)
    Swag.print(drops, " ")
    discard dlclose(library)
    Swag.print(drops, " ")
    }
    }

    """

// The variables of a library end when it is closed, each time that it is.
#test
{
    var work: DriverWorkspace
    work.add("loaded.swg", Loaded)
    for configuration in ["devmode", "release"]
    {
        work.require(Format.toString("build -f loaded.swg -ak shared-library -od lib -bc % -s", configuration), "exit 0\n")
        var source = String.from(Loader)
        source.replace("@PATH@", Path.combine(work.directory, "lib/loaded.so"))
        work.add("loader.swg", source)
        for engine in ["jit", "native"]
        {
            work.require(Format.toString("run -f loader.swg -e % -od out -bc % -s", engine, configuration), "0 11 11 22 22 33 exit 0\n")
        }
    }
}

// A program that chooses its end does not run that of its variables.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", """

        #[Swag.Foreign(module: "libc.so.6", callconv: .C)]
        func exit(code: s32)
        struct M { x: s32 }
        impl M { mtd opDrop() { Swag.print("drop ") } }
        var a = M{1}
        #drop { Swag.print("hook ") }
        #main { a.x = 2
            Swag.print("main ")
            exit(3) }

        """)
    let actual = work.run("run -f a.swg -e native -od out")
    Swag.require(actual.contains("main ") and
                 actual.contains("code 3") and
                 not actual.contains("drop ") and
                 not actual.contains("hook "),
                 actual.toString())
}

// A program that leaves a thread waiting ends too: the system kills after a minute one that does not. The engine of
// `audio` ends its own thread, and an event of the program stops it with a message.
#test
{
    var work: DriverWorkspace
    work.root = rootOfSources()
    work.add("engine.swgs", """

        #import("audio", location: "swag@std")
        #[Swag.Foreign(module: "libc.so.6", callconv: .C)]
        func alarm(seconds: u32)->u32
        #main
        {
        discard alarm(60)
        expect Audio.createNoSoundEngine()
        Swag.print("main ")
        }

        """)
    work.add("event.swgs", """

        #import("core", location: "swag@std")
        using Core
        #[Swag.Foreign(module: "libc.so.6", callconv: .C)]
        func alarm(seconds: u32)->u32
        var Ready, Wake: Sync.Event
        #main
        {
        discard alarm(60)
        Ready.init()
        Wake.init()
        let thread = Memory.new!{Threading.Thread}()
        expect thread.init(func(_) { Ready.signal()
            Wake.wait() })
        expect thread.start()
        Ready.wait()
        Threading.Thread.sleep(500_ms)
        Swag.print("main ")
        }

        """)
    for configuration in ["devmode", "release"]
    {
        work.require(Format.toString("run -f engine.swgs -e native -od out -bc % -s", configuration), "main exit 0\n")
        let actual = work.run(Format.toString("run -f event.swgs -e native -od out -bc % -s", configuration))
        Swag.require(actual.contains("main ") and actual.contains("an event is released while a thread waits for it"), actual.toString())
        Swag.require(not actual.contains("exit 0") and not actual.contains("signal"), actual.toString())
    }
}
