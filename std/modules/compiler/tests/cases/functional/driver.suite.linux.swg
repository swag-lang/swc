#global if #os == Swag.TargetOs.Linux
#global private

using Core

private const Callback = """
    #[Swag.Foreign("libc.so.6", callconv: Swag.CallConv.C)]
    func on_exit(what: func(code: s32, value: u64), value: u64)->s32;

    func leave(code: s32, value: u64)
    {
    Swag.require(code == 0 and value == 0)
    }

    #test
    {
    Swag.require(on_exit(ref leave, 0) == 0)
    }

    """

private const Quotients = """
    #[Swag.NoInline]
    func opaque(value: s32)->s32 => value

    #[Swag.Safety(.Math, true)]
    func quotient(value, divisor: s32)->s32
    {
    return value / divisor     // swc-expected-error {{safety_err_runtime}}
    }

    #test
    {
    Swag.require(quotient(opaque(10), opaque(2)) == 5)
    }


    """

private const Stop      = "#test\n{\n    discard quotient(opaque(10), opaque(0))\n}\n"
private const EarlyStop = "#test\n{\n    #run quotient(opaque(10), opaque(0))\n}\n"

private const Names = """
    #global public
    func moduleValue()->s32 => 41
    const Level = #run (unwrap Swag.compiler().getBuildCfg()).backend.optimLevel
    #assert(Level == (#cfg == "devmode" ? Swag.Build.BackendOptimLevel.O1 : Swag.Build.BackendOptimLevel.O2))

    #test
    {
    Swag.require(Tests.moduleValue() == 41)
    }

    """

// Requires what the suite tells of one source, in its last line.
private func requireSuite(source, options, expected: string, loc = #callerlocation)
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.add("tests/one.swg", source)
    let text = work.run(Format.toString("suite -d tests -od % %", Path.combine(work.directory, "out"), options))
    Swag.require(Utf8.contains(cast([..] const u8, text), expected), text.toString(), loc)
}

// What the interpreter cannot do is left to the engine that comes next, if there is one.
#test
{
    requireSuite(Callback, "-bc release -e interpreter -e native", "suite ok: 1 passed, 0 refused, 0 rejected, 0 wrong")
    requireSuite(Callback, "-bc release -e interpreter", "suite error: 0 passed, 0 refused, 0 rejected, 1 wrong")
}

// The program that is written stops where the source expects it, whether another engine ran it before or not.
#test
{
    let source = String.join(Quotients, Stop)
    requireSuite(source, "-bc release -e native", "suite ok: 1 passed")
    requireSuite(source, "-bc release -e interpreter -e jit -e native", "suite ok: 1 passed")
    requireSuite(Quotients, "-bc release -e native", "the program ended instead of stopping where the source expects it")
}

// The tests that an expected error reaches are left out of the program, and the others run.
#test
{
    let source = String.join(Quotients, EarlyStop)
    requireSuite(source, "-bc release -e native", "suite ok: 1 passed")
    requireSuite(source, "-bc release -e interpreter -e jit -e native", "suite ok: 1 passed")
}

// The program that is written has the namespace of the directory, and the settings of its configuration.
#test
{
    requireSuite(Names, "-bc release -e native", "suite ok: 1 passed")
    requireSuite(Names, "-bc devmode -e native", "suite ok: 1 passed")
    requireSuite(Names, "-bc release-safe -e native", "suite ok: 1 passed")
    requireSuite(Names, "-bc release-safe -e jit", "suite ok: 1 passed")
}
