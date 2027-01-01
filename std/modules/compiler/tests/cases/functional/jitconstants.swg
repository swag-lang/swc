#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results
#global #[Swag.StrictSafety]

using Core

#[Swag.CallingConvention(.C)]
private alias Loop = func(*const void, *void, u64)

private const Terms = 13_u32

// Returns the operation of term `k`, whose constant is the left operand when `k` is odd.
private func termOf(k: u32)->IrOp
{
    switch k % 6
    {
    case 0:  return .Mul
    case 1:  return .Sub
    case 2:  return .Xor
    case 3:  return .And
    case 4:  return .Add
    default: return .LtS
    }
}

private func numberOf(k: u32)->u32 => (k + 3) * 0x01234567

// Writes `loop(from, into, count)`: more constants than there are registers, on 32 bits.
private func buildTerms(module: *IrModule)
{
    var b     = IrWriter.start(module, "loop", .Void, [.I64, .I64, .I64])
    let {index, loop, done} = b.beginTurns()
    let offset = b.op(.Mul, .I64, index, b.integer(.I64, 4))
    let x      = b.op(.Load, .I32, b.op(.Add, .I64, 0, offset))
    var total  = x
    for k in Terms * 2
    {
        let op     = termOf(k)
        let number = b.integer(.I32, numberOf(k))
        let left   = k & 1 ? number : total
        let right  = k & 1 ? total : number
        if op == .LtS
        {
            // Either operand of the choice can be a constant.
            let other = b.integer(.I32, numberOf(k) ^ 0x5555)
            total = b.op(.Select, .I32, k & 2 ? other : total, k & 2 ? total : other, b.op(.LtS, .I32, left, right))
        }
        else
        {
            total = b.op(op, .I32, left, right)
        }

        total = b.op(.Add, .I32, total, x)
    }

    b.store(.I32, b.op(.Add, .I64, 1, offset), total)
    b.nextTurn(index, 2, loop, done)
    b.ret(NoValue)
}

private func termsOf(x: u32)->u32
{
    var total = x
    for k in Terms * 2
    {
        let number = numberOf(k)
        let left   = k & 1 ? number : total
        let right  = k & 1 ? total : number
        switch termOf(k)
        {
        case .Mul:
            total = left * #wrap right

        case .Sub:
            total = left - #wrap right

        case .Xor:
            total = left ^ right

        case .And:
            total = left & right

        case .Add:
            total = left + #wrap right

        default:
            let other  = number ^ 0x5555
            let isLess = cast #bit(s32, left) < cast #bit(s32, right)
            total = isLess ? (k & 2 ? other : total) : (k & 2 ? total : other)
        }

        total += #wrap x
    }

    return total
}

// A loop with more constants than registers reads them from memory.
#test
{
    var module: IrModule
    buildTerms(ref module)
    let body = bodyOf(ref module)
    Swag.require(body.vectorLoops.count == 1)

    var numPooled = 0
    for ref op in body.vectorOps where op.isPooled
    {
        Swag.require(op.shape == .Constant)
        numPooled += 1
    }

    Swag.require(numPooled > 0)
    let program = expect JitProgram.compile(ref module)
    var run: Loop
    #[Swag.Trusted("IrWriter emits loop with the Loop signature and C calling convention")]
    {
        run = cast(Loop, program.address(0))
    }
    var from: [100] u32
    for ref x, i in from
    {
        deref x = cast #wrap(u32, i * 0x9E3779B1)
    }

    for count in 1_u64 until 100
    {
        var into: [100] u32
        run(ref from, ref into, count)
        for i in cast(u32, into.count)
        {
            let wanted = i < count ? termsOf(from[i]) : 0_u32
            let name   = Format.toString("count % index % gives % not %", count, i, into[i], wanted)
            Swag.require(into[i] == wanted, name.toString())
        }
    }
}

// More invariant vectors than registers stay in the frame, for a single step as for a loop.
#test
{
    for count in [8_u64, 32_u64]
    {
        var module:  IrModule
        var b = IrWriter.start(ref module, "products", .Void, [.I64, .I64, .I64])
        var factors: [24] u32
        for ref factor, k in factors
        {
            deref factor = b.op(.Load, .I32, 0, imm: k * 4)
        }

        let {index, loop, done} = b.beginTurns()
        let offset = b.op(.Mul, .I64, index, b.integer(.I64, 4))
        let x      = b.op(.Load, .I32, b.op(.Add, .I64, 0, offset))
        var total  = x
        for factor in factors
        {
            total = b.op(.Add, .I32, total, b.op(.Mul, .I32, x, factor))
        }

        b.store(.I32, b.op(.Add, .I64, 1, offset), total)
        b.nextTurnBelow(index, count, loop, done)
        b.ret(NoValue)
        let body = bodyOf(ref module)
        Swag.require(body.vectorLoops.count == 1)
        Swag.require(body.vectorLoops[0].homes > 1)
        let program = expect JitProgram.compile(ref module)
        var run: Loop
        #[Swag.Trusted("IrWriter emits loop with the Loop signature and C calling convention")]
        {
            run = cast(Loop, program.address(0))
        }
        var from, into: [32] u32
        for ref value, i in from
        {
            deref value = cast #wrap(u32, (i + 1) * 0x9E3779B1)
        }

        run(ref from, ref into, count)
        for i in cast(u32, into.count)
        {
            var wanted = i < count ? from[i] : 0_u32
            for k in factors.count where i < count
            {
                wanted += #wrap from[i] * #wrap from[k]
            }

            Swag.require(into[i] == wanted)
        }
    }
}
