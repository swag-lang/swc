#global internal
#global #[Swag.StrictSafety]

using Core

#[Swag.CallingConvention(.C)]
private alias Main = func(u64, u64)->u64

private struct Bounds { first, last: u64 }

private enum Inclusion
{
    Plain        // `for i in first to last { sum = sum * 31 + i }`
    Less         // The test goes on when `i < last`
    Direct       // The step is one instruction
    Early        // The next number is computed before the test, and the loop reads it
    Skipping     // Some turns skip a part of the loop
    After        // The counter is read after the loop
    Changed      // The loop changes the counter
    Moving       // The loop changes the limit
    Two          // The step is two
    Again        // The loop runs three times, and goes on from the number it left
    Anew         // The same, but it starts from its first number
}

// Writes a loop from the first argument to the second one, whose test comes before the step.
private func buildInclusive(module: *IrModule, type: IrType, isSigned: bool, shape: Inclusion)
{
    var b     = IrWriter.start(module, "main", .I64, [.I64, .I64])
    let first = type == .I64 ? 0_u32 : b.op(.Truncate, type, 0)
    let limit = type == .I64 ? 1_u32 : b.op(.Truncate, type, 1)
    let last  = b.value(type)
    let sum   = b.value(.I64)
    let index = b.value(type)
    b.copy(sum, b.integer(.I64, 1))
    b.copy(index, first)
    b.copy(last, limit)
    let one   = b.integer(type, shape == .Two ? 2 : 1)
    let start = b.addBlock()
    let loop  = b.addBlock()
    let side  = b.addBlock()
    let test  = b.addBlock()
    let step  = b.addBlock()
    let end   = b.addBlock()
    let done  = b.addBlock()
    let times = b.value(.I64)
    b.copy(times, b.integer(.I64, 0))
    b.jump(start)
    b.begin(start)
    if shape == .Anew
    {
        b.copy(index, first)
    }

    b.jump(loop)
    b.begin(loop)
    let wide = type == .I64 ? index : b.op(.ExtendU, .I64, index)
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), wide))
    let isOdd = b.op(.Ne, .I64, b.op(.And, .I64, sum, b.integer(.I64, 1)), b.integer(.I64, 0))
    b.branch(shape == .Skipping ? isOdd : b.integer(.I8, 0), side, test)
    b.begin(side)
    b.copy(sum, b.op(.DivU, .I64, sum, b.op(.Or, .I64, wide, b.integer(.I64, 1))))
    b.jump(test)
    b.begin(test)
    if shape == .Changed
    {
        b.copy(index, b.op(.Or, type, index, one))
    }
    else if shape == .Moving
    {
        b.copy(last, b.op(.And, type, last, b.integer(type, -2)))
    }

    let next   = shape == .Early ? b.op(.Add, type, index, one) : 0_u32
    let limits = shape == .Moving ? last : limit
    if shape == .Early
    {
        b.copy(sum, b.op(.Xor, .I64, sum, type == .I64 ? next : b.op(.ExtendU, .I64, next)))
    }

    if shape == .Less
    {
        b.branch(b.op(isSigned ? .LtS : .LtU, type, index, limits), step, end)
    }
    else
    {
        b.branch(b.op(isSigned ? .LeS : .LeU, type, limits, index), end, step)
    }

    b.begin(step)
    if shape == .Direct
    {
        b.emit({op: .Add, type: type, dst: index, a: index, b: one})
    }
    else
    {
        b.copy(index, shape == .Early ? next : b.op(.Add, type, index, one))
    }

    b.jump(loop)
    b.begin(end)
    if shape == .Again or shape == .Anew
    {
        b.copy(times, b.op(.Add, .I64, times, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, times, b.integer(.I64, 3)), start, done)
    }
    else
    {
        b.jump(done)
    }

    b.begin(done)
    b.ret(shape == .After ? b.op(.Xor, .I64, sum, type == .I64 ? index : b.op(.ExtendU, .I64, index)) : sum)
}

// The test goes after the step when only the loop needs its counter, and each loop makes the same turns, up to
// the greatest number and when it starts after its end.
#test
{
    let bounds = [
        Bounds{0, 0},
        Bounds{0, 9},
        Bounds{3, 40},
        Bounds{9, 3},
        Bounds{1, 0},
        Bounds{Swag.U64.Max - 9, Swag.U64.Max},
        Bounds{Swag.U64.Max, Swag.U64.Max},
        Bounds{Swag.U64.Max, 0},
        Bounds{Swag.U64.Max - 4, 5},
        Bounds{0x7FFF_FFF0, 0x7FFF_FFFF},
        Bounds{0xFFFF_FFF0, 0xFFFF_FFFF},
        Bounds{0x7FFF_FFFF_FFFF_FFF1, 0x7FFF_FFFF_FFFF_FFFF}]
    for type in [IrType.I32, .I64]
    {
        for isSigned in [false, true]
        {
            for shape in Inclusion
            {
                let name = Format.toString("% % %", type, isSigned, shape)
                var module: IrModule
                buildInclusive(ref module, type, isSigned, shape)
                let plain    = expect JitProgram.compile(ref module)
                let function = ref module.functions[0]
                var graph = loopsOf(function)
                var closer: LoopCloser
                let isClosed = closer.run(function, ref graph)
                Swag.require(isClosed == (shape <= .Skipping or shape == .Anew), name.toString())
                let closed = expect JitProgram.compile(ref module)
                optimizeModule(ref module)
                let program = expect JitProgram.compile(ref module)
                for it in bounds
                {
                    // A limit that moves, or a step of two, could never end.
                    if shape == .Two and it.last >= 0x7FFF_FFF0
                    {
                        continue
                    }

                    var wanted: u64
                    #[Swag.Trusted("IrWriter emits main with the Main signature and C calling convention")]
                    {
                        wanted = cast(Main, plain.address(0))(it.first, it.last)
                    }
                    var afterClose: u64
                    #[Swag.Trusted("IrWriter emits main with the Main signature and C calling convention")]
                    {
                        afterClose = cast(Main, closed.address(0))(it.first, it.last)
                    }
                    var afterOptimize: u64
                    #[Swag.Trusted("IrWriter emits main with the Main signature and C calling convention")]
                    {
                        afterOptimize = cast(Main, program.address(0))(it.first, it.last)
                    }
                    Swag.require(afterClose == wanted and afterOptimize == wanted, name.toString())
                }
            }
        }
    }
}
