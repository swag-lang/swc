#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

using Core

#[Swag.CallingConvention(.C)]
private alias Loop = func(*const void, *void, u64)->u64

private const Count = 70_u64

// Writes `loop(from, into, count)`, which stores the low bits of 32-bit integers kept between `low` and `high`. The
// two comparisons read the integer itself, and `isHighFirst` tells which one applies to the other's result.
private func buildSaturation(module: *IrModule, type: IrType, low, high: s64, isHighFirst: bool)
{
    var b     = IrWriter.start(module, "loop", .I64, [.I64, .I64, .I64])
    let index = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let from    = b.op(.Add, .I64, 0, b.op(.Mul, .I64, index, b.integer(.I64, 4)))
    let into    = b.op(.Add, .I64, 1, b.op(.Mul, .I64, index, b.integer(.I64, type == .I8 ? 1 : 2)))
    let value   = b.op(.Load, .I32, from)
    let isBelow = b.op(.LtS, .I32, value, b.integer(.I32, low))
    let isAbove = b.op(.LtS, .I32, b.integer(.I32, high), value)
    var result  = b.op(.Truncate, type, value)
    if isHighFirst
    {
        result = b.op(.Select, type, b.integer(type, high), result, isAbove)
        result = b.op(.Select, type, b.integer(type, low), result, isBelow)
    }
    else
    {
        result = b.op(.Select, type, b.integer(type, low), result, isBelow)
        result = b.op(.Select, type, b.integer(type, high), result, isAbove)
    }

    b.store(type, into, result)
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, 2), loop, done)
    b.begin(done)
    b.ret(index)
}

private func checkSaturation!{T}(type: IrType, low, high: s64)
{
    // The integers around the limits, then any others.
    var from: [Count] s32
    for i in Count
    {
        let near = cast #wrap (s32, i % 2 ? low : high) + #wrap (cast(s32, i / 2) - 6)
        from[i] = i < 24 ? near : cast #wrap (s32, i * 0x9E37_79B9)
    }

    from[24] = Swag.S32.Max
    from[25] = Swag.S32.Min
    from[26] = -1
    from[27] = 0
    for isHighFirst in [false, true]
    {
        let name = Format.toString("% % % %", type, low, high, isHighFirst)
        var module: IrModule
        buildSaturation(ref module, type, low, high, isHighFirst)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        var body: X64.Body
        body.build(ref module, 0)
        Swag.require(body.vectorLoops.count == 1, name.toString())
        let program = expect JitProgram.compile(ref module)
        var into: [Count] T
        Swag.require(cast(Loop, program.address(0))(ref from[0], ref into[0], Count) == Count)
        for value, i in from
        {
            // Limits in the wrong order give the one that applies last.
            let first  = value > high ? high : value
            let last   = value < low ? low : value
            let wanted = isHighFirst ? (value < low ? low : first) : value > high ? high : last
            Swag.require(into[i] == cast #wrap (T, wanted), Format.toString("% at %", name, i).toString())
        }
    }
}

// Integers kept between two limits, then stored in 8 or 16 bits.
#test
{
    checkSaturation!{u8}(.I8, 0, 255)
    checkSaturation!{u8}(.I8, 0, 100)
    checkSaturation!{u8}(.I8, 16, 235)
    checkSaturation!{u8}(.I8, -128, 127)
    checkSaturation!{u8}(.I8, -7, -3)
    checkSaturation!{u8}(.I8, -300, 1000)
    checkSaturation!{u8}(.I8, 200, 10)
    checkSaturation!{u16}(.I16, 0, 65535)
    checkSaturation!{u16}(.I16, -32768, 32767)
    checkSaturation!{u16}(.I16, -1, 1)
    checkSaturation!{u16}(.I16, 5, -5)
}
