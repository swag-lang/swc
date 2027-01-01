#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

#[Swag.CallingConvention(.C)]
{
    alias Unary64 = func(s64)->s64
}

// fib(n) = n < 2 ? n : fib(n - 1) + fib(n - 2)
func buildFib(b: *IrBuilder)->u32
{
    let fib   = b.begin("fib", .I64, [IrType.I64])
    let two   = b.constant(.I64, 2)
    let small = b.newBlock()
    let large = b.newBlock()
    b.branch(b.compare(.LtS, .I64, 0, two), small, large)
    b.enter(small)
    b.ret(.I64, 0)
    b.enter(large)
    let x = b.call(.Call, .I64, fib, [b.binary(.Sub, .I64, 0, b.constant(.I64, 1))])
    let y = b.call(.Call, .I64, fib, [b.binary(.Sub, .I64, 0, b.constant(.I64, 2))])
    b.ret(.I64, b.binary(.Add, .I64, x, y))
    return fib
}

#test
{
    var b: IrBuilder
    let fib     = buildFib(ref b)
    let program = expect JitProgram.compile(ref b.module)
    var run: Unary64
    #[Swag.Trusted("IrBuilder emits fib with the Unary64 signature and C calling convention")]
    {
        run = cast(Unary64, program.address(fib))
    }
    Swag.require(run(1) == 1)
    Swag.require(run(20) == 6765)
    Swag.require(program.trap().reason == .None)
}
