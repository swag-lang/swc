#global if #os == Swag.TargetOs.Linux
#global private

using Core

// What a program says when the system ends it. The first argument is what it does, the second one where.
private const Program = """
    #[Swag.CallingConvention(.C)]
    alias Entry   = func(maybe *void)->maybe *void
    #[Swag.CallingConvention(.C)]
    alias Handler = func(s32)

    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    {
        func pthread_create(thread: *u64, attributes: maybe *const void, entry: Entry, parameter: maybe *void)->s32
        func pthread_join(thread: u64, result: maybe *maybe *void)->s32
        func raise(signal: s32)->s32
        func signal(number: s32, handler: Handler)->maybe *void
        func _exit(code: s32)
    }

    #[Swag.NoInline]
    func sink(numbers: [*] u64)->u64 => numbers[numbers[0] % 7]

    // One frame larger than the stack.
    #[Swag.NoInline]
    func wide()->u64
    {
        var numbers: [2_000_000] u64
        return sink(ref numbers[0])
    }

    #[Swag.NoInline]
    func deep(count: u64)->u64
    {
        var numbers: [64] u64
        numbers[count & 63] = count
        return deep(count + 1) + numbers[(count + 1) & 63]
    }

    #[Swag.NoInline]
    func read(place: u64)->u64 => deref cast(*const u64, place)

    #[Swag.CallingConvention(.C)]
    func leaves(_: s32) { _exit(7) }

    func act(kind: string)
    {
        switch kind
        {
        case "deep":  discard deep(1)
        case "wide":  discard wide()
        case "null":  discard read(16)
        case "wrong": discard read(0x50_0000_0000)
        case "sent":  discard raise(11)
        case "own":
            discard signal(11, ref leaves)
            discard read(16)

        default: Swag.print("nothing\\n")
        }
    }

    var g_Kind = ""

    #[Swag.CallingConvention(.C)]
    func known(_: maybe *void)->maybe *void
    {
        Swag.enterFaultStack()
        act(g_Kind)
        Swag.leaveFaultStack()
        return null
    }

    #[Swag.CallingConvention(.C)]
    func other(_: maybe *void)->maybe *void
    {
        act(g_Kind)
        return null
    }

    #main
    {
        let arguments = Swag.args()
        let place     = arguments[2]
        g_Kind = arguments[1]
        if place == "main"
        {
            act(g_Kind)
            return
        }

        // The second thread takes the stack of the first one.
        var thread: u64
        let kind = g_Kind
        g_Kind = "nothing"
        discard pthread_create(ref thread, null, ref known, null)
        discard pthread_join(thread, null)
        g_Kind = kind
        discard pthread_create(ref thread, null, place == "known" ? ref known : ref other, null)
        discard pthread_join(thread, null)
    }
    """

private struct Ending
{
    kind, place: string
    message:     string        // What it writes on the error output
    code:        s32 = 139     // The one of a process that SIGSEGV ends
}

#test
{
    const TooMuch = "error: the program uses too much stack\n"
    const Null    = "error: value is null\n"
    const Wrong   = "error: memory access violation\n"
    const Endings: [..] const Ending = [
        {"deep", "main", TooMuch},
        {"wide", "main", TooMuch},
        {"null", "main", Null},
        {"wrong", "main", Wrong},
        {"deep", "known", TooMuch},
        {"wide", "known", TooMuch},
        {"wrong", "known", Wrong},

        // A thread of another language, a signal that a process sends, and what the program handles.
        {"wrong", "other", ""},
        {"sent", "main", ""},
        {"own", "main", "", 7},
        {"nothing", "known", "", 0}]
    var work: DriverWorkspace
    work.add("a.swg", Program)
    for config in ["devmode", "release"]
    {
        let built = work.run(Format.toString("build -f a.swg -od % -bc % -s", config, config))
        Swag.require(built == "exit 0\n", built.toString())
        for ref it in Endings
        {
            let process = expect Env.runProcess(Path.combine(work.directory, config, "a"), [it.kind, it.place])
            let shown   = Format.toString("% % %: % %", config, it.kind, it.place, process.exitCode(), process.standardError())
            Swag.require(process.standardError() == it.message, shown.toString())
            Swag.require(process.exitCode() == cast #bit(u32, it.code), shown.toString())
        }
    }
}

// A program without a library of the system has the same message. Nothing is left of its start in one that stops.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "#[Swag.NoInline]\nfunc deep(n: u64)->u64 => deep(n + 1) * 3 + n\n#main { Swag.print(deep(1), \"\\n\") }\n")
    discard work.run("build -f a.swg -od out -bc release -s")
    let process = expect Env.runProcess(Path.combine(work.directory, "out/a"))
    Swag.require(process.exitCode() == 139)
    Swag.require(process.standardError() == "error: the program uses too much stack\n", process.standardError())
}

// The test that uses too much stack is the one that fails, and the place is told.
#test
{
    const Source = "#[Swag.NoInline]\nfunc deep(n: u64)->u64 => deep(n + 1) * 3 + n\n#test {}\n#test { Swag.require(deep(1) != 0) }\n"
    var work: DriverWorkspace
    work.add("a.swg", Source)
    for config in ["devmode", "release"]
    {
        let actual = work.run(Format.toString("test -f a.swg -od out -bc % --no-test-jit", config))
        let bytes  = cast([..] const u8, actual)
        Swag.require(Utf8.contains(bytes, "event=fail executed=2 failed=1 name=a.swg:4\n"), actual.toString())
        Swag.require(Utf8.contains(bytes, "a.swg:2:"), actual.toString())
        Swag.require(Utf8.contains(bytes, "error: the program uses too much stack\n"), actual.toString())
        Swag.require(Utf8.contains(bytes, "result: 1 did not pass"), actual.toString())
    }
}
