#global if #os == Swag.TargetOs.Linux
#global private

using Core

// The first call keeps the proof that the pointer is not null, so that the processor finds it out.
private const Source = """

    struct Box { place: maybe *s32 }

    #[Swag.NoInline]
    func load(p: *s32)->s32 => deref p

    #[Swag.NoInline]
    func store(p: *s32) { deref p = 3 }

    #[Swag.NoInline]
    func clear(b: *Box) { b.place = null }

    #[Swag.NoInline]
    func read(b: *Box)->s32
    {
    if b.place != null
    {
    clear(b)
    return load(cast(*s32, b.place))
    }

    return 7
    }

    #test
    {
    var value = 5
    var box   = Box{ref value}
    let first = Swag.catchPanic(func|ref box|() { Swag.print("read ", read(ref box), "\\n") })
    Swag.print(first.raised, " ", first.message(), " ", first.loc.lineStart, ":", first.loc.colStart, "\\n")
    let second = Swag.catchPanic(func||() { store(cast(*s32, 0x7000_0000_0000_u64)) })
    Swag.print(second.raised, " ", second.message(), " ", second.loc.lineStart, "\\n")
    box.place = ref value
    let third = Swag.catchPanic(func|ref box|() { discard read(ref box) })
    Swag.print(third.raised, " ", value, "\\n")
    box.place = ref value
    discard read(ref box)
    }

    #test { Swag.print("next\\n") }

    """

// A bad address stops the test like a check that fails, at its place, and `catchPanic` sees it.
#test
{
    var work: DriverWorkspace
    work.add("f.swg", Source)
    for engine in ["jit", "native"]
    {
        for configuration in ["devmode", "release"]
        {
            let actual = work.run(Format.toString("test -f f.swg -od out --engine % -bc %", engine, configuration))
            let bytes  = cast([..] const u8, actual)
            Swag.require(Utf8.contains(bytes, "true value is null 5:28\ntrue memory access violation 8\ntrue 5\n"), actual.toString())
            Swag.require(Utf8.contains(bytes, engine == "jit" ? "f.swg:5:28-33: error[safety_err_runtime]: value is null" : "f.swg:5:28: error: value is null"), actual.toString())
            Swag.require(Utf8.contains(bytes, "next\n") == (engine == "jit"), actual.toString())
        }
    }
}

// Without its argument, a file of tests is an ordinary program, which such a fault ends by a signal.
#test
{
    var work: DriverWorkspace
    work.add("f.swg", """

        #premain { Swag.print(deref cast(*u32, 0x7000_0000_0000_u64)) }
        #test { Swag.print("tests\\n") }

        """)
    let built = work.run("build -f f.swg -ak test -od out")
    Swag.require(Utf8.contains(cast([..] const u8, built), "exit 0\n"), built.toString())
    let path  = Path.combine(work.directory, "out/f.test")
    let alone = expect Env.runProcess(path)
    Swag.require(alone.exitCode() == 139)     // Linux SIGSEGV uses signal number 11.
    let asked = expect Env.runProcess(Env.StartInfo{fileName: path, arguments: ["swag.test"], standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(asked.exitCode() == 102)
    Swag.require(Utf8.contains(cast([..] const u8, String.from(asked.standardError())), "f.swg:2:23: error: memory access violation"), String.from(asked.standardError()).toString())
}
