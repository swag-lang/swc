#global if #os == Swag.TargetOs.Linux
#global private

using Core

// The comparison panics in the middle of the sort, whose frame never ends.
private const Source = """

    #[Swag.Foreign(module: "libc.so.6", callconv: .C)]
    func qsort(base: *void, count, size: u64, compare: *const void)

    #[Swag.CallingConvention(.C)]
    func compare(a, b: *const s32)->s32
    {
    if deref a == 3 or deref b == 3
    {
    Swag.panic("three", #curlocation)
    }

    return deref a - deref b
    }

    func sort()
    {
    var values: [4] s32 = [4, 3, 2, 1]
    qsort(ref values[0], values.count, #sizeof(s32), cast(*const void, ref compare))
    }

    #[Swag.NoInline]
    func same(n: s32)->s32 => n

    #[Swag.NoInline]
    func depthOf(n: s32)->s32 => n == 0 ? 0 : same(depthOf(n - 1)) + 1

    #main
    {
    for _ in 2
    {
    let caught = Swag.catchPanic(func() { sort() })
    Swag.print(caught.raised, " ", caught.message(), "\\n")
    }

    Swag.print("depth ", depthOf(1000), "\\n")
    #static if HasStop
    {
    Swag.panic("last", #curlocation)
    }
    }

    """

// A panic that `catchPanic` takes back over a function of the system leaves nothing for the end of the program, whether it
// returns or stops.
#test
{
    var work: DriverWorkspace
    for hasStop in [false, true]
    {
        let name = hasStop ? "stop.swg" : "end.swg"
        work.add(name, String.join(Source, hasStop ? "const HasStop = true\n" : "const HasStop = false\n"))
        for engine in ["jit", "native"]
        {
            for configuration in ["devmode", "release"]
            {
                let actual = work.run(Format.toString("run -f % -od out --engine % -bc %", name, engine, configuration))
                let bytes  = cast([..] const u8, actual)
                Swag.require(Utf8.contains(bytes, "true three\ntrue three\ndepth 1000\n"), actual.toString())
                Swag.require(Utf8.contains(bytes, "panic: last") == hasStop, actual.toString())
                Swag.require(Utf8.contains(bytes, "exit 0\n") != hasStop, actual.toString())
            }
        }
    }
}
