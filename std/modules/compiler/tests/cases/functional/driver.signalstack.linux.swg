#global if #os == Swag.TargetOs.Linux
#global private

using Core

private const Source = """

    #[Swag.Foreign(module: "libc.so.6", callconv: .C)]
    {
    func sigaltstack(stack: *const Stack, previous: maybe *Stack)->s32
    func sigaction(signal: s32, action: *const Action, previous: maybe *Action)->s32
    func raise(signal: s32)->s32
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

    var g_Memory: [0x1_0000] u8
    var g_Sum:    s32

    #[Swag.NoInline]
    func same(n: s32)->s32 => n

    #[Swag.NoInline]
    func depthOf(n: s32)->s32 => n == 0 ? 0 : same(depthOf(n - 1)) + 1

    #[Swag.CallingConvention(.C)]
    func onSignal(_: s32) { g_Sum += depthOf(50) }

    #main
    {
    const UserSignal   = 10_s32
    const OnOtherStack = 0x0800_0000_s32

    let stack = Stack{address: ref g_Memory[0], size: #sizeof(g_Memory)}
    discard sigaltstack(ref stack, null)
    let action = Action{handler: cast(*const void, ref onSignal), flags: OnOtherStack}
    discard sigaction(UserSignal, ref action, null)
    for _ in 3 { discard raise(UserSignal) }
    Swag.print("sum ", g_Sum, " ", depthOf(1000), "\\n")
    Swag.print(depthOf(1_000_000_000))
    }

    """

// The limit of the main stack says nothing about the one of a handler, and holds again once it returns.
#test
{
    var work: DriverWorkspace
    work.add("s.swg", Source)
    for configuration in ["devmode", "release"]
    {
        let actual = work.run(Format.toString("run -f s.swg -od out --engine jit -bc %", configuration))
        let bytes  = cast([..] const u8, actual)
        Swag.require(Utf8.contains(bytes, "sum 150 1000\n"), actual.toString())
        Swag.require(Utf8.contains(bytes, "the program uses too much stack"), actual.toString())
    }
}
