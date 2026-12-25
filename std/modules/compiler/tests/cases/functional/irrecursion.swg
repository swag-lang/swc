#global private

using Core

enum TotalShape: u8
{
    Merged     // Returns the merge of two calls
    Three      // The same, with a call more
    Stored     // Writes the result of a call to memory too
    Mixed      // Merges one of the calls in another way
    Larger     // Returns the larger of two calls
}

// Writes a recursive function on an integer, whose results are merged with `op`.
func addTotal(module: *IrModule, shape: TotalShape, op: IrOp, type: IrType)
{
    var b    = IrWriter.start(module, "walk", type, [.I32, .I64])
    let stop = b.addBlock()
    let next = b.addBlock()
    b.branch(b.op(.LtS, .I32, 0, b.integer(.I32, 2)), stop, next)
    b.begin(stop)
    b.ret(b.op(type == .I64 ? .ExtendS : .Truncate, type, b.op(.Add, .I32, 0, b.integer(.I32, 3))))

    b.begin(next)
    let first = b.call(.Call, type, 0, [b.op(.Sub, .I32, 0, b.integer(.I32, 1)), 1])
    if shape == .Stored
    {
        b.store(type, 1, first)
    }

    var second = b.call(.Call, type, 0, [b.op(.Sub, .I32, 0, b.integer(.I32, 2)), 1])
    switch shape
    {
    case .Three:
        let third = b.call(.Call, type, 0, [b.op(.Sub, .I32, 0, b.integer(.I32, 3)), 1])
        second = b.op(op, type, second, third)

    case .Mixed:
        second = b.op(.Sub, type, second, b.call(.Call, type, 0, [b.op(.Sub, .I32, 0, b.integer(.I32, 4)), 1]))

    default:
        break
    }

    if shape == .Larger
    {
        b.ret(b.op(.Select, type, first, second, imm: b.op(.LtS, type, second, first)))
        return
    }

    b.ret(b.op(op, type, first, second))
}

#test
{
    // Several levels of a recursion in one call give the same result, and share the total they fill.
    const Merges: [5] IrOp = [.Add, .Mul, .And, .Or, .Xor]
    for shape in TotalShape
    {
        for op in Merges
        {
            for type in [IrType.I8, .I64]
            {
                var module: IrModule
                addTotal(ref module, shape, op, type)
                Swag.require(verifyModule(ref module).isValid())
                let original = module
                optimizeModule(ref module)
                Swag.require(verifyModule(ref module).isValid())
                Swag.require(countOf(ref module, 0, .Call) != 0)

                let program = expect JitProgram.compile(ref module)
                #[Swag.CallingConvention(.C)]
                alias Walk = func(u32, *u64)->u64
                for n in 16_u32
                {
                    var wanted: Interpreter
                    var found:  Interpreter
                    var places: [3] u64
                    requireLoaded(ref wanted, ref original)
                    requireLoaded(ref found, ref module)
                    wanted.allowMemory(ref places[0], 8)
                    found.allowMemory(ref places[1], 8)
                    let result = wanted.call(0, [n, cast(u64, ref places[0])])
                    let other  = found.call(0, [n, cast(u64, ref places[1])])
                    let walk   = cast(Walk, program.address(0))
                    let native = walk(n, ref places[2])
                    Swag.require(result.isFinished() and other.isFinished())
                    Swag.require(result.value == other.value)
                    Swag.require(result.value == (native & maskOf(type)))
                    Swag.require(places[0] == places[1] and places[0] == places[2])
                }
            }
        }
    }
}

#test
{
    // The copies stay few when the function is large, or keeps many values during its calls.
    var module: IrModule
    var b    = IrWriter.start(ref module, "wide", .I64, [.I64, .I64, .I64, .I64, .I64])
    let stop = b.addBlock()
    let next = b.addBlock()
    b.branch(b.op(.LtS, .I64, 0, b.integer(.I64, 1)), stop, next)
    b.begin(stop)
    b.ret(1)
    b.begin(next)
    let less  = b.op(.Sub, .I64, 0, b.integer(.I64, 1))
    let left  = b.call(.Call, .I64, 0, [less, 2, 3, 4, 1])
    let right = b.call(.Call, .I64, 0, [less, 4, 1, 2, 3])
    var sum   = b.op(.DivU, .I64, left, b.op(.Or, .I64, right, b.integer(.I64, 1)))
    for i in 1 to 4_u32
    {
        sum = b.op(.Sub, .I64, b.op(.Mul, .I64, sum, i), left)
    }

    b.ret(sum)
    let original = module
    optimizeModule(ref module)
    Swag.require(countOf(ref module, 0, .Call) == 2)
    for n in 8_u64
    {
        Swag.require(runOnce(ref original, 0, [n, 5, 7, 11, 13]).value == runOnce(ref module, 0, [n, 5, 7, 11, 13]).value)
    }
}

// A small function that calls itself twice is copied in its own code, even when each level keeps two values.
#test
{
    var module: IrModule
    discard addFib(ref module)
    let original = module
    optimizeModule(ref module)

    // A level less leaves 43 of them.
    let size = module.functions[0].code.count
    Swag.require(size > 45 and size <= 160, Format.toString("% instructions", size).toString())
    for n in 20_u64
    {
        Swag.require(runOnce(ref original, 0, [n]).value == runOnce(ref module, 0, [n]).value)
    }
}
