#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

const Floats = 64_u32     // Numbers that the loops read and write

// Writes functions whose loop adds to several totals.
struct TotalWriter
{
    b:       IrBuilder
    dice:    IrDice
    type:    IrType
    place:   u32
    counter: u32
    totals:  Array!{u32}
    shared:  Array!{u32}     // Floats computed at each turn or before the loop
}

impl TotalWriter
{
    // Returns a number of lane `lane`. The lanes that get the same `seed` do the same operations.
    mtd compute(lane, depth: u32, seed: u64)->u32
    {
        const Ops: [8] IrOp = [.DivF, .DivF, .MulF, .AddF, .SubF, .SqrtF, .MulAddF, .DivF]
        var dice = IrDice{seed}
        if depth == 0 or (depth < 3 and dice.below(2))
        {
            let op = Ops[dice.below(8)]
            let a  = .compute(lane, depth + 1, seed * 3 + 1)
            if op == .SqrtF
            {
                return .b.unary(.SqrtF, .type, a)
            }

            let b = .compute(lane, depth + 1, seed * 5 + 2)
            if op == .MulAddF
            {
                return .b.emit(.MulAddF, .type, .type, a, b, .compute(lane, depth + 1, seed * 7 + 3))
            }

            return .b.binary(op, .type, a, b)
        }

        switch dice.below(4)
        {
        case 0:
            return .shared[dice.below(cast(u32, .shared.count))]

        case 1:
            let sum = .b.binary(.Add, .I64, .b.binary(.Mul, .I64, .counter, .b.constant(.I64, lane + 1)), .b.constant(.I64, dice.below(9) + 1))
            return .b.unary(.IntToFloatS, .type, sum)

        default:
            let index = .b.binary(.And, .I64, .b.binary(.Add, .I64, .counter, .b.constant(.I64, lane * (dice.below(3) + 1))), .b.constant(.I64, Floats - 1))
            return .b.load(.type, .b.binary(.Add, .I64, .place, .b.binary(.Shl, .I64, index, .b.constant(.I64, X64.sizeLog2(.type)))), 0)
        }
    }

    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        .type = .dice.below(2) ? .F64 : .F32
        discard .b.begin("totals", .I64, [.I64, .I64, .I64, .I64])
        let size = cast(u32, 1) << X64.sizeLog2(.type)
        .place = .b.emit(.SlotAddress, .I64, .I64, .b.slot(Floats * 8), NoValue, 0)
        let fill = .b.value(.I64)
        .b.copy(fill, .b.constant(.I64, 0))
        let filling = .b.newBlock()
        let filled  = .b.newBlock()
        .b.jump(filling)
        .b.enter(filling)
        let mixed = .b.binary(.And, .I64, .b.binary(.Xor, .I64, fill, 0), .b.constant(.I64, 62))
        let value = .b.unary(.IntToFloatS, .type, .b.binary(.Or, .I64, mixed, .b.constant(.I64, 1)))
        .b.store(.type, .b.binary(.Add, .I64, .place, .b.binary(.Mul, .I64, fill, .b.constant(.I64, size))), value)
        .b.copy(fill, .b.binary(.Add, .I64, fill, .b.constant(.I64, 1)))
        .b.branch(.b.compare(.LtU, .I64, fill, .b.constant(.I64, Floats)), filling, filled)
        .b.enter(filled)

        let count = 2 + .dice.below(8)
        for i in count
        {
            .totals.add(.b.value(.type))
            .b.copy(.totals[i], .b.load(.type, .place, .dice.below(2) ? 0_u64 : i * size))
        }

        .shared.add(.b.load(.type, .place, 8))
        .shared.add(.b.load(.type, .place, 24))
        .counter = .b.value(.I64)
        .b.copy(.counter, .b.constant(.I64, .dice.below(3)))
        let loop = .b.newBlock()
        let done = .b.newBlock()
        .b.jump(loop)
        .b.enter(loop)
        let turn = .b.binary(.And, .I64, .counter, .b.constant(.I64, 7))
        .shared.add(.b.load(.type, .b.binary(.Add, .I64, .place, .b.binary(.Mul, .I64, turn, .b.constant(.I64, size))), 0))

        // Most lanes do the same work, and some do another one, read another total or write to memory.
        const Adds: [6] IrOp = [.AddF, .AddF, .AddF, .SubF, .AddF, .MulAddF]
        let work   = .dice.next()
        let add    = Adds[.dice.below(6)]
        let isLeft = .dice.below(2) != 0
        let isEven = .dice.below(3) != 0
        for i in count
        {
            let total = .totals[i]
            let x     = .compute(i, 0, isEven or .dice.below(5) ? work : work + 1)
            if add == .MulAddF
            {
                .b.copy(total, .b.emit(.MulAddF, .type, .type, x, .shared[2], total))
            }
            else
            {
                .b.copy(total, add == .AddF and isLeft ? .b.binary(add, .type, x, total) : .b.binary(add, .type, total, x))
            }

            if not isEven and .dice.below(8) == 0
            {
                .b.copy(total, .b.binary(.MulF, .type, total, .totals[.dice.below(count)]))
            }

            if .dice.below(12) == 0
            {
                let at = .b.binary(.Mul, .I64, turn, .b.constant(.I64, size))
                .b.store(.type, .b.binary(.Add, .I64, .place, at), .dice.below(2) ? x : .shared[2], size * .dice.below(4))
            }
        }

        .b.copy(.counter, .b.binary(.Add, .I64, .counter, .b.constant(.I64, 1)))
        .b.branch(.b.compare(.LtU, .I64, .counter, .b.constant(.I64, 5 + .dice.below(30))), loop, done)
        .b.enter(done)
        for total, i in .totals
        {
            .b.store(.type, .place, total, i * size)
        }

        // Every number counts in the result.
        let at  = .b.value(.I64)
        let sum = .b.value(.I64)
        .b.copy(at, .b.constant(.I64, 0))
        .b.copy(sum, .counter)
        let adding = .b.newBlock()
        let end    = .b.newBlock()
        .b.jump(adding)
        .b.enter(adding)
        let word = .b.load(.I64, .b.binary(.Add, .I64, .place, at), 0)
        .b.copy(sum, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, sum, .b.constant(.I64, 31)), word))
        .b.copy(at, .b.binary(.Add, .I64, at, .b.constant(.I64, 8)))
        .b.branch(.b.compare(.LtU, .I64, at, .b.constant(.I64, cast(u64, Floats) * size)), adding, end)
        .b.enter(end)
        .b.ret(.I64, sum)
    }
}

// Runs the loops as they are written, and once optimized. Many of them get vectors.
#test
{
    var vectors = 0_u32
    for seed in seedCount(400)
    {
        var writer: TotalWriter
        writer.write(seed)
        let source = ref writer.b.module
        let check  = verifyModule(source)
        if not check.isValid()
        {
            Console.println(check.message)
            Swag.require(false)
        }

        var module = deref source
        optimizeModule(ref module, .Full)
        for ref inst in module.functions[0].code where inst.op == .Packed and vectorOpOf(inst.detail) == .Div
        {
            vectors += 1
        }

        if not checkModule(ref module, source)
        {
            Console.println("seed ", seed)
            Swag.require(false)
        }
    }

    Swag.require(vectors > 100)
}

// Writes `for j { total = 0; for k { total += 1 / (j * 32 + k + 1) }; c[j] = total }`, with a product when it does not divide.
func buildInverses(b: *IrBuilder, divides: bool)
{
    const Row = 32_u64
    discard b.begin("inverses", .I64, [.I64, .I64, .I64, .I64])
    let sums  = b.emit(.SlotAddress, .I64, .I64, b.slot(8 * Row), NoValue, 0)
    let j     = b.value(.I64)
    let k     = b.value(.I64)
    let total = b.value(.F64)
    let next  = b.newBlock()
    let loop  = b.newBlock()
    let after = b.newBlock()
    let done  = b.newBlock()
    b.copy(j, b.constant(.I64, 0))
    b.jump(next)
    b.enter(next)
    b.copy(total, b.float64(0))
    b.copy(k, b.constant(.I64, 0))
    let row = b.binary(.Mul, .I64, j, b.constant(.I64, Row))
    b.jump(loop)
    b.enter(loop)
    let number = b.unary(.IntToFloatS, .F64, b.binary(.Add, .I64, b.binary(.Add, .I64, row, k), b.constant(.I64, 1)))
    b.copy(total, b.binary(.AddF, .F64, total, b.binary(divides ? .DivF : .MulF, .F64, b.float64(1.5), number)))
    b.copy(k, b.binary(.Add, .I64, k, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, k, b.constant(.I64, Row)), loop, after)
    b.enter(after)
    b.store(.F64, b.binary(.Add, .I64, sums, b.binary(.Shl, .I64, j, b.constant(.I64, 3))), total)
    b.copy(j, b.binary(.Add, .I64, j, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, j, b.constant(.I64, Row)), next, done)
    b.enter(done)
    b.ret(.I64, b.load(.I64, sums, 8 * 7))
}

// The four turns that run at once divide two numbers at a time. Without a division, the vectors are not worth it.
#test
{
    for divides in [false, true]
    {
        var b: IrBuilder
        buildInverses(ref b, divides)
        var module = b.module
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref b.module))
        var alone   = 0_u32
        var vectors = 0_u32
        for ref inst in module.functions[0].code
        {
            alone   += inst.op == .DivF ? 1 : 0
            vectors += inst.op == .Packed and vectorOpOf(inst.detail) == .Div ? 1 : 0
        }

        Swag.require(alone == 0 and vectors == (divides ? 2_u32 : 0))
    }
}
