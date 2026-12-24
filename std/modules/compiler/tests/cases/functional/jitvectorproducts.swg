#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

using Core

#[Swag.CallingConvention(.C)]
private alias Loop = func(*const void, *void, u64)->u64

private const Count = 70_u64

// Writes `loop(from, into, count)`, which multiplies integers by a constant.
private func buildProducts(module: *IrModule, type: IrType, factor: s64)
{
    var b     = IrWriter.start(module, "loop", .I64, [.I64, .I64, .I64])
    let index = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let offset = b.op(.Mul, .I64, index, b.integer(.I64, type == .I32 ? 4 : 8))
    let value  = b.op(.Load, type, b.op(.Add, .I64, 0, offset))
    b.store(type, b.op(.Add, .I64, 1, offset), b.op(.Mul, type, value, b.integer(type, factor)))
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, 2), loop, done)
    b.begin(done)
    b.ret(index)
}

// Runs the loop on integers of a type and checks each product.
private func checkProducts!{T}(type: IrType, factor: s64, isVector: bool)
{
    var module: IrModule
    buildProducts(ref module, type, factor)
    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
    var body: X64.Body
    body.build(ref module, 0)
    Swag.require((body.vectorLoops.count == 1) == isVector, Format.toString("% %", type, factor).toString())

    var from, into: [Count] T
    for i in Count
    {
        from[i] = cast #wrap (T, i * 0x9E37_79B9_7F4A_7C15 + (i << 61))
    }

    from[3] = cast #wrap (T, Swag.U64.Max)
    let program = expect JitProgram.compile(ref module)
    let run     = cast(Loop, program.address(0))
    Swag.require(run(ref from[0], ref into[0], Count) == Count)
    for i in Count
    {
        Swag.require(into[i] == from[i] * cast #wrap (T, factor), Format.toString("% % %", type, factor, i).toString())
    }
}

// A product by the sum or the difference of two powers of two is a shift and a sum. No instruction multiplies 64 bits.
#test
{
    for factor in [2_s64, 3, 4, 5, 7, 9, 15, 17, 1024, 0x3FFF_FFFF, 0x4000_0000, 0x4000_0001]
    {
        checkProducts!{u32}(.I32, factor, true)
        checkProducts!{u64}(.I64, factor, true)
    }

    for factor in [0_s64, 1, 11, -1, -3, 1000003, -0x8000_0000]
    {
        checkProducts!{u32}(.I32, factor, true)
    }

    checkProducts!{u64}(.I64, 11, false)
}
