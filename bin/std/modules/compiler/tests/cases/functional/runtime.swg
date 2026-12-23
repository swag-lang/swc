#global private

using Core

// Checks what a program writes, optimized or not.
func expectText(source, output: string, error = "", exitCode = 0_s32, caller = #callerlocation)
{
    for level in [OptimizationLevel.None, OptimizationLevel.Full]
    {
        let report = interpretProgram(source, level)
        if report.output != output or report.error != error or report.exitCode != exitCode
        {
            Swag.panic(Format.toString("%: printed `%` and `%`, code %", level, report.output, report.error, report.exitCode), caller)
        }
    }
}

// Numbers are written as `Swag.print` of the C++ compiler does. The expected texts come from it.
#test
{
    expectText("""
        #main
        {
            Swag.print(Swag.S8.Min, " ", Swag.S32.Min, " ", Swag.S64.Min, " ", Swag.U64.Max, " ", 0, " ", 'z', "\\n")
            var zero = 0.0
            Swag.print(1 / zero, " ", -1 / zero, " ", zero / zero, " ", -zero, " ", 0.1_f32, " ", -2.5, "\\n")
            Swag.print(0.999999999, " ", -0.999999999, " ", 0.000000004, " ", -0.000000005, "\\n")
            Swag.print(9223372036854775807.0, " ", -1e300, " ", 99999.99999999999, "\\n")
        }
        """, """\
        -128 -2147483648 -9223372036854775808 18446744073709551615 0 122
        inf -inf nan 0.0 0.10000000 -2.50000000
        1.0 -1.0 0.0 -0.0
        9.2233720368547764e+18 -1.0000000000000006e+300 100000.0
        """)
}

// Texts and booleans keep their bytes, and an empty text writes nothing.
#test
{
    expectText("""
        #main
        {
            let empty = ""
            var no: maybe *s32 = null
            Swag.print(empty, "é€", true, false, no, empty)
        }
        """, "é€truefalse0")
}

// The interpreter and the machine round to the same whole numbers, also where one half added to the
// number is not exact, and for the numbers that a loop rounds together.
#test
{
    var module: IrModule
    const Operations: [4] IrOp = [.FloorF, .CeilF, .TruncF, .RoundF]
    for type in [IrType.F64, IrType.F32]
    {
        for op in Operations
        {
            let b = IrWriter.start(ref module, "one", type, [type])
            b.ret(b.op(op, type, 0))
        }
    }

    Swag.require(verifyModule(ref module).isValid())
    optimizeModule(ref module)
    var interpreter: Interpreter
    Swag.require(interpreter.load(ref module).isValid())

    var values: Array!{f64}
    values.add([0.0, -0.0, 0.5, -0.5, 0.49999999999999994, -0.49999999999999994, 1.5, -1.5, 2.5, 0.49999997, -0.49999997])
    values.add([8388607.5, 8388609.0, -8388609.0, 4503599627370495.5, 4503599627370497.0, -4503599627370497.0, 1e300, 5e-324])
    values.add([Swag.F64.Inf, -Swag.F64.Inf])
    var bits = 0x9E37_79B9_7F4A_7C15_u64
    for 500
    {
        bits = bits * #wrap 0x5851_F42D_4C95_7F2D_u64 + #wrap 1
        values.add(cast(f64, cast #bit (s64, bits)) / 1e16)
        let number = cast #bit (f64, bits)
        if number == number
        {
            values.add(number)
        }
    }

    for x in values
    {
        let whole    = Swag.trunc(x)
        let isFar    = Swag.abs(x - whole) >= 0.5
        let nearest  = isFar ? whole + (x < 0 ? -1.0 : 1.0) : whole
        let expected = [Swag.floor(x), Swag.ceil(x), whole, nearest]
        for i in 4
        {
            let found = interpreter.call(cast(u32, i), [cast #bit (u64, x)])
            Swag.require(found.value == cast #bit (u64, expected[i]), nameOf(Operations[i]))
        }

        let short      = cast(f32, x)
        let shortWhole = Swag.trunc(short)
        let shortNear  = Swag.abs(short - shortWhole) >= 0.5 ? shortWhole + (short < 0 ? -1.0_f32 : 1.0_f32) : shortWhole
        let expected32 = [Swag.floor(short), Swag.ceil(short), shortWhole, shortNear]
        for i in 4
        {
            let found = interpreter.call(4 + cast(u32, i), [cast(u64, cast #bit (u32, short))])
            Swag.require(found.value == cast #bit (u32, expected32[i]), nameOf(Operations[i]))
        }
    }
}

// A trap reports its source, its line and its column on the error output.
#test
{
    expectText("#main\n{\n    var x = 2_000_000_000\n    Swag.print(\"before\")\n    x += x\n}\n", "before", "a.swg:5:7: error: integer overflow\n", 102)
    expectText("#main { var x = 0; Swag.print(1 / x) }", "", "a.swg:1:33: error: division by zero\n", 102)
    expectText("#main { let a = [1, 2]; var i = 2; Swag.print(a[i]) }", "", "a.swg:1:49: error: index is outside the collection\n", 102)
    expectText("\r\n\r#main\n{ Swag.assert(false) }", "", "a.swg:4:8: error: assertion does not hold\n", 102)
}

// The place of a trap is in the source that it comes from, when there are several.
#test
{
    let parsed   = ParsedSources.from(["func f(x: s32)->s32\n{\n    return 1 / x\n}\n", "", "func g(x: s32)->s32 => 1 / x", "#main {}"])
    var program  = lowerSources(parsed.sources.toSlice())
    let runtime  = addNativeRuntime(ref program.module, parsed.sources.toSlice())
    let expected = ["a.swg:3:14: error: division by zero\n", "c.swg:1:26: error: division by zero\n"]
    for name, i in ["f", "g"]
    {
        var index = NoValue
        for ref function, k in program.module.functions where function.name == name
        {
            index = cast(u32, k)
        }

        let report = runModule(ref program.module, runtime.trap, index, [0])
        Swag.require(report.exitCode == 102 and report.error == expected[i], report.error.toString())
    }
}

// Only what the program needs is added, and a function of the caller stays an import.
#test
{
    var module: IrModule
    module.data.resize(5)
    module.data.fill(7)
    addHost(ref module, "mine", null, .Void, [])
    addHost(ref module, "Swag.PrintSigned", null, .Void, [.I64, .I64])
    addHost(ref module, "Swag.PrintUnsigned", null, .Void, [.I64, .I64])
    let b = IrWriter.start(ref module, "first", .I64, [.I64, .I64])
    discard b.call(.CallHost, .Void, 1, [0_u32, 1])
    b.ret(0)
    let runtime = addNativeRuntime(ref module)
    Swag.require(module.functions[0].name == "first" and module.functions[0].code[0].op == .Call)
    Swag.require(module.hosts[0].name == "mine" and runtime.imports[0].library == null)
    for i in 5
    {
        Swag.require(module.data[i] == 7)
    }

    var hasUnsigned: bool
    for ref function in module.functions
    {
        hasUnsigned = hasUnsigned or function.name == "Host.PrintUnsigned"
        Swag.require(function.name != "Host.PrintFloat")
    }

    Swag.require(hasUnsigned)
}
