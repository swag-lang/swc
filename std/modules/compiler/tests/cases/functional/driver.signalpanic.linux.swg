#global if #os == Swag.TargetOs.Linux
#global private

using Core

private const Head = """

    #[Swag.Foreign(module: "libc.so.6", callconv: .C)]
    {
    func sigaction(signal: s32, action: *const Action, previous: maybe *Action)->s32
    func sigaltstack(stack: *const Stack, previous: maybe *Stack)->s32
    func strlen(text: u64)->u64
    func pthread_create(thread: *u64, attributes: maybe *void, entry: *const void, value: maybe *void)->s32
    func pthread_join(thread: u64, result: maybe *void)->s32
    }

    struct Stack
    {
    address: maybe *void
    flags:   s32
    padding: u32
    size:    u64
    }

    struct Action
    {
    handler:  maybe *const void
    mask:     [16] u64
    flags:    s32
    padding:  u32
    restorer: maybe *const void
    }

    const Nowhere      = 0x7000_0000_0000_u64
    const OnOtherStack = 0x0800_0000_s32

    var g_Memory: [0x1_0000] u8

    #[Swag.CallingConvention(.C)]
    func onFault(_: s32) { Swag.panic("in the handler", #curlocation) }

    #[Swag.NoInline]
    func load(p: *s32)->s32 => deref p

    func handle(flags = 0_s32)
    {
    const Fault = 11_s32     // SIGSEGV
    let action = Action{handler: cast(*const void, ref onFault), flags: flags}
    discard sigaction(Fault, ref action, null)
    }

    func fault() { Swag.print(load(cast(*s32, Nowhere))) }

    """

private func outputOf(work: *DriverWorkspace, body, command, engine, configuration: string)->String
{
    work.add("h.swg", String.join(Head, body))
    return work.run(Format.toString("% -f h.swg -od out --engine % -bc %", command, engine, configuration))
}

private func countOf(text: *const String, part: string)->u32
{
    var result = 0_u32
    var rest   = cast([..] const u8, deref text)
    while true
    {
        let place = Utf8.indexOf(rest, part)
        if place == Swag.U64.Max
        {
            return result
        }

        result += 1
        rest   = rest[place + part.count to]
    }
}

// A program whose own handler of a fault panics ends with this panic: from its code, from a function of the system, on a
// stack of the handler, and on another thread.
#test
{
    const Bodies: [?] const string = [
        "#main { handle()\n    fault()\n    Swag.print(\"after\") }",
        "#main { handle()\n    Swag.print(strlen(Nowhere), \"after\") }",
        """

            #main
            {
             let stack = Stack{address: ref g_Memory[0], size: #sizeof(g_Memory)}
             discard sigaltstack(ref stack, null)
             handle(OnOtherStack)
             fault()
             Swag.print("after")
            }

            """,
        """

            #[Swag.CallingConvention(.C)]
            func entry(_: maybe *void)->maybe *void
            {
             fault()
             return null
            }

            #main
            {
             var thread: u64
             handle()
             discard pthread_create(ref thread, null, cast(*const void, ref entry), null)
             discard pthread_join(thread, null)
             Swag.print("after")
            }

            """]
    var work: DriverWorkspace
    for body in Bodies
    {
        for engine in ["jit", "native"]
        {
            for configuration in ["devmode", "release"]
            {
                let actual = outputOf(ref work, body, "run", engine, configuration)
                let bytes  = cast([..] const u8, actual)
                Swag.require(Utf8.contains(bytes, "panic: in the handler"), actual.toString())
                Swag.require(not Utf8.contains(bytes, "after") and not Utf8.contains(bytes, "exit 0\n"), actual.toString())
            }
        }
    }
}

// The next tests run, and `#run` reports the panic.
#test
{
    var work: DriverWorkspace
    let tests = outputOf(ref work, "#test { handle()\n    fault() }\n#test { Swag.print(\"next\") }\n#test { handle()\n    fault() }\n", "test", "jit", "devmode")
    Swag.require(countOf(ref tests, "panic: in the handler") == 2, tests.toString())
    Swag.require(countOf(ref tests, "event=pass") == 1 and countOf(ref tests, "event=fail") == 2, tests.toString())
    let run = outputOf(ref work, "#run { handle()\n    fault() }\n#main {}\n", "run", "jit", "devmode")
    Swag.require(countOf(ref run, "panic: in the handler") == 1, run.toString())
}

// `catchPanic` takes back the panic of the handler as often as it comes, then the program ends.
#test
{
    const Body = """

        #main
        {
        handle()
        for 3
        {
        let caught = Swag.catchPanic(func() { fault() })
        Swag.print(caught.raised, " ", caught.message(), "\\n")
        }
        }

        """
    var work: DriverWorkspace
    for engine in ["jit", "native"]
    {
        let actual = outputOf(ref work, Body, "run", engine, "release")
        Swag.require(countOf(ref actual, "true in the handler\n") == 3 and countOf(ref actual, "exit 0\n") == 1, actual.toString())
    }
}
