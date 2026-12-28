#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

// Starts `sum = arguments[0]; for i in 0 until 1 + (arguments[1] & 15)`, and returns the counter of the turns.
func startLoop(b: *IrWriter, sum: u32)->struct {turn: u32, count: u32, loop: u32}
{
    let turn  = b.value(.I32)
    let count = b.op(.Add, .I32, b.op(.And, .I32, b.op(.Truncate, .I32, 1), b.integer(.I32, 15)), b.integer(.I32, 1))
    let loop  = b.addBlock()
    b.copy(sum, b.op(.Truncate, .I32, 0))
    b.copy(turn, b.integer(.I32, 0))
    b.jump(loop)
    b.begin(loop)
    return {turn, count, loop}
}

// Ends the turn, which gives `term` to the sum, then returns the sum.
func endLoop(b: *IrWriter, sum, term, turn, count, loop: u32)
{
    let done = b.addBlock()
    b.copy(sum, b.op(.Mul, .I32, b.op(.Xor, .I32, sum, term), b.integer(.I32, 31)))
    b.copy(turn, b.op(.Add, .I32, turn, b.integer(.I32, 1)))
    b.branch(b.op(.LtU, .I32, turn, count), loop, done)
    b.begin(done)
    b.ret(b.op(.ExtendU, .I64, sum))
}

// Optimizes `source`, checks what it computes, and returns how many instructions with one of the operations are in its loops.
func countInLoops(source: *const IrModule, ops: [..] const IrOp, what: string)->u32
{
    var module = deref source
    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
    optimizeModule(ref module, .Full)
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(checkModule(ref module, source), what)

    var graph:  FlowGraph
    var result: u32
    let function = ref module.functions[0]
    graph.build(function)
    graph.findLoops()
    for block, i in function.blocks where graph.loopOf[i] != NoValue
    {
        for ref inst in function.code[block.first until block.first + block.count]
        {
            for op in ops where inst.op == op
            {
                result += 1
            }
        }
    }

    return result
}

// A sum of a number that changes and of two that do not is one operation, whatever their signs and their places.
#test
{
    for outer in [IrOp.Add, .Sub]
    {
        for inner in [IrOp.Add, .Sub]
        {
            for places in 4_u32
            {
                var module: IrModule
                var b     = IrWriter.start(ref module, "sums", .I64, [.I64, .I64, .I64, .I64])
                let one   = b.op(.Truncate, .I32, 2)
                let other = b.op(.Truncate, .I32, 3)
                let sum   = b.value(.I32)

                let {turn, count, loop} = startLoop(ref b, sum)
                let number = b.op(.Xor, .I32, b.op(.Mul, .I32, turn, turn), b.integer(.I32, 5))
                let first  = places & 1 ? b.op(inner, .I32, number, one) : b.op(inner, .I32, one, number)
                let term   = places & 2 ? b.op(outer, .I32, first, other) : b.op(outer, .I32, other, first)
                endLoop(ref b, sum, term, turn, count, loop)

                // The other one counts the turns.
                let what = Format.toString("% % %", outer, inner, places)
                Swag.require(countInLoops(ref module, [.Add, .Sub], what.toString()) == 2, what.toString())
            }
        }
    }
}

// What decides of a choice for the whole loop.
enum MaskShape
{
    ZeroFirst
    ZeroLast
    Other        // The other side is not zero
    Changing     // The condition is another one at each turn
}

// A choice between zero and a number that changes is made before the loop.
#test
{
    for shape in MaskShape
    {
        var module: IrModule
        var b    = IrWriter.start(ref module, "masks", .I64, [.I64, .I64, .I64, .I64])
        let test = b.op(.LtS, .I64, 2, 3)
        let side = b.integer(.I32, shape == .Other ? 3 : 0)
        let sum  = b.value(.I32)

        let {turn, count, loop} = startLoop(ref b, sum)
        let number    = b.op(.Mul, .I32, turn, turn)
        let condition = shape == .Changing ? b.op(.LtS, .I32, sum, number) : test
        let isFirst   = shape == .ZeroFirst
        let term      = b.op(.Select, .I32, isFirst ? side : number, isFirst ? number : side, condition)
        endLoop(ref b, sum, term, turn, count, loop)

        let what = Format.toString("%", shape)
        Swag.require(countInLoops(ref module, [.Select], what.toString()) == (shape == .Other or shape == .Changing ? 1 : 0), what.toString())
    }
}

// What goes through the bits of a number.
enum BitShape
{
    Known       // A turn only starts when there is a bit
    Turned      // The same, and the choice asks whether there is none
    Narrow      // Only a part of the count matters
    Counted     // The turns are counted, and nothing tells that there is a bit
    Lower       // The bit is another one
}

// Writes `while left { bit = left ? 31 - leadingZeros(left) : 0; one = 1 << bit; sum = sum * 31 ^ one; left ^= one }`, for
// nine turns at most.
func buildBits(shape: BitShape, type: IrType)->IrModule
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "bits", .I64, [.I64, .I64, .I64, .I64])
    let width = type == .I64 ? 64_s64 : 32
    let left  = b.value(type)
    let sum   = b.value(type)
    let turn  = b.value(.I64)
    let zero  = b.integer(type, 0)
    let loop  = b.addBlock()
    let next  = b.addBlock()
    let done  = b.addBlock()
    b.copy(left, type == .I64 ? 0 : b.op(.Truncate, type, 0))
    b.copy(sum, b.integer(type, 7))
    b.copy(turn, b.integer(.I64, 0))
    b.branch(shape == .Counted ? b.op(.Eq, type, zero, zero) : b.op(.Ne, type, left, zero), loop, done)

    b.begin(loop)
    let zeros    = b.op(.LeadingZeros, type, left)
    let last     = b.op(.Sub, type, b.integer(type, width - (shape == .Lower ? 2 : 1)), zeros)
    let isTurned = shape == .Turned
    let bit      = b.op(.Select, type, isTurned ? zero : last, isTurned ? last : zero, b.op(isTurned ? .Eq : .Ne, type, left, zero))
    let one      = b.op(.Shl, type, b.integer(type, 1), b.op(.And, type, bit, b.integer(type, shape == .Narrow ? 15 : width - 1)))
    b.copy(sum, b.op(.Xor, type, b.op(.Mul, type, sum, b.integer(type, 0x9E37_79B1)), one))
    b.copy(left, b.op(.Xor, type, left, one))
    b.copy(turn, b.op(.Add, .I64, turn, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, turn, b.integer(.I64, 9)), shape == .Counted ? loop : next, done)

    b.begin(next)
    b.branch(b.op(.Ne, type, left, zero), loop, done)
    b.begin(done)
    b.ret(type == .I64 ? sum : b.op(.ExtendU, .I64, sum))
    return module
}

// The test of a loop tells which side a choice takes, and the last bit goes to its place without a subtraction.
#test
{
    for type in [IrType.I32, .I64]
    {
        for shape in BitShape
        {
            let what   = Format.toString("% %", shape, type)
            var module = buildBits(shape, type)
            Swag.require(countInLoops(ref module, [.Select], what.toString()) == (shape == .Counted ? 1 : 0), what.toString())
            Swag.require(countInLoops(ref module, [.Sub], what.toString()) == (shape == .Known or shape == .Turned ? 0 : 1), what.toString())
        }
    }
}
