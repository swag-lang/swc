#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

const Floats = 48_u32     // Numbers that the code reads and writes

// Writes functions that do the same work on neighbors, with accesses in between that can touch the same bytes.
struct TwinWriter
{
    b:      IrBuilder
    dice:   IrDice
    places: [3] u32     // Addresses of the variable, one that the optimizer does not know, and of another variable
    known:  Array!{u32}
    total:  u32
}

impl TwinWriter
{
    // Returns the number of lane `lane`. Both lanes do the same operations when they get the same `seed`.
    mtd compute(lane, depth: u32, seed: u64)->u32
    {
        const Ops: [10] IrOp = [.MulF, .MulF, .AddF, .SubF, .NegF, .MulAddF, .MulAddF, .DivF, .SqrtF, .MulF]
        var dice = IrDice{seed}
        if depth == 0 or (depth < 4 and dice.below(3))
        {
            let op = Ops[dice.below(10)]
            let a  = .compute(lane, depth + 1, seed * 3 + 1)
            if op == .SqrtF or op == .NegF
            {
                return .b.unary(op, .F64, a)
            }

            let b = .compute(lane, depth + 1, seed * 5 + 2)
            if op == .MulAddF
            {
                return .b.emit(.MulAddF, .F64, .F64, a, b, .compute(lane, depth + 1, seed * 7 + 3))
            }

            let isCrossed = lane == 1 and (op == .AddF or op == .MulF) and dice.below(2) == 1
            return isCrossed ? .b.binary(op, .F64, b, a) : .b.binary(op, .F64, a, b)
        }

        switch dice.below(6)
        {
        case 0:  return .known[dice.below(cast(u32, .known.count))]
        case 1:  return .known[(dice.below(cast(u32, .known.count)) + lane) % cast(u32, .known.count)]
        case 2:  return .b.load(.F64, .places[dice.below(3)], dice.below(20) * 8)
        case 3:  return .total
        default: return .b.load(.F64, .places[dice.below(3)], (dice.below(20) + lane) * 8)
        }
    }

    // Writes the work of a few pairs of neighbors.
    mtd writeWork()
    {
        for _ in 2 + .dice.below(5)
        {
            let work    = .dice.next()
            let place   = .places[.dice.below(3)]
            let offset  = .dice.below(20) * 8
            let isTwin  = .dice.below(6) != 0
            let isMixed = .dice.below(3) == 0
            let first   = .compute(0, 0, work)
            if isMixed
            {
                .b.store(.F64, place, first, offset)
            }

            if .dice.below(5) == 0
            {
                let type = .dice.below(2) ? IrType.F64 : IrType.I64
                .b.store(type, .places[.dice.below(3)], .b.load(type, .places[0], 16), .dice.below(20) * 8)
            }

            let second = .compute(1, 0, isTwin ? work : work + 1)
            if not isMixed
            {
                .b.store(.F64, place, first, offset)
            }

            .b.store(.F64, place, second, offset + 8)
            if .dice.below(3) == 0
            {
                .known.add(second)
            }

            if .dice.below(4) == 0
            {
                .b.copy(.total, .b.binary(.AddF, .F64, .total, .dice.below(2) ? first : second))
            }
        }
    }

    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        discard .b.begin("twins", .I64, [.I64, .I64, .I64, .I64])
        .places[0] = .b.emit(.SlotAddress, .I64, .I64, .b.slot(Floats * 8), NoValue, 0)
        .places[2] = .b.emit(.SlotAddress, .I64, .I64, .b.slot(Floats * 8), NoValue, 0)
        let shift = .b.binary(.Shl, .I64, .b.binary(.And, .I64, 1, .b.constant(.I64, 7)), .b.constant(.I64, 3))
        .places[1] = .b.binary(.Add, .I64, .places[0], shift)
        let fill = .b.value(.I64)
        .b.copy(fill, .b.constant(.I64, 0))
        let filling = .b.newBlock()
        let filled  = .b.newBlock()
        .b.jump(filling)
        .b.enter(filling)
        let mixed = .b.binary(.And, .I64, .b.binary(.Xor, .I64, fill, 0), .b.constant(.I64, 62))
        let value = .b.unary(.IntToFloatS, .F64, .b.binary(.Or, .I64, mixed, .b.constant(.I64, 1)))
        let bytes = .b.binary(.Shl, .I64, fill, .b.constant(.I64, 3))
        .b.store(.F64, .b.binary(.Add, .I64, .places[0], bytes), value)
        .b.store(.F64, .b.binary(.Add, .I64, .places[2], bytes), .b.binary(.MulF, .F64, value, .b.float64(0.375)))
        .b.copy(fill, .b.binary(.Add, .I64, fill, .b.constant(.I64, 1)))
        .b.branch(.b.compare(.LtU, .I64, fill, .b.constant(.I64, Floats)), filling, filled)
        .b.enter(filled)

        .total = .b.value(.F64)
        .b.copy(.total, .b.float64(1.25))
        .known.add(.b.float64(0.5))
        .known.add(.b.load(.F64, .places[0], 40))
        .known.add(.b.unary(.IntToFloatS, .F64, 2))
        if .dice.below(2)
        {
            .writeWork()
        }
        else
        {
            let turn = .b.value(.I64)
            let loop = .b.newBlock()
            let done = .b.newBlock()
            .b.copy(turn, .b.constant(.I64, 0))
            .b.jump(loop)
            .b.enter(loop)
            .writeWork()
            .b.copy(turn, .b.binary(.Add, .I64, turn, .b.constant(.I64, 1)))
            .b.branch(.b.compare(.LtU, .I64, turn, .b.constant(.I64, 12)), loop, done)
            .b.enter(done)
        }

        .b.store(.F64, .places[0], .total, 0)
        .writeSum()
    }

    // Returns a number that depends on every bit of both variables. All that is not a number counts the same.
    mtd writeSum()
    {
        let at  = .b.value(.I64)
        let sum = .b.value(.I64)
        .b.copy(at, .b.constant(.I64, 0))
        .b.copy(sum, .b.constant(.I64, 0))
        let adding = .b.newBlock()
        let end    = .b.newBlock()
        .b.jump(adding)
        .b.enter(adding)
        for i in [0, 2]
        {
            let address = .b.binary(.Add, .I64, .places[i], at)
            let number  = .b.load(.F64, address)
            let word    = .b.emit(.Select, .I64, .I64, .b.unary(.BitCast, .I64, number), .b.constant(.I64, 7), .b.compare(.EqF, .F64, number, number))
            .b.copy(sum, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, sum, .b.constant(.I64, 31)), word))
        }

        .b.copy(at, .b.binary(.Add, .I64, at, .b.constant(.I64, 8)))
        .b.branch(.b.compare(.LtU, .I64, at, .b.constant(.I64, Floats * 8)), adding, end)
        .b.enter(end)
        .b.ret(.I64, sum)
    }
}

// Runs the code as it is written, and once optimized. Many functions get vectors.
#test
{
    var vectors = 0_u32
    for seed in seedCount(600)
    {
        var writer: TwinWriter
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
        for ref inst in module.functions[0].code where inst.op == .Store and inst.type == .V128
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

// Writes the step of two bodies that attract each other: `d` serves both, and a number that the lanes make together.
func buildBodies(b: *IrBuilder, isBlocked, isFused: bool)
{
    discard b.begin("bodies", .I64, [.I64, .I64, .I64, .I64])
    let place = b.emit(.SlotAddress, .I64, .I64, b.slot(10 * 8), NoValue, 0)
    for i in 10_u64
    {
        b.store(.F64, place, b.unary(.IntToFloatS, .F64, b.binary(.And, .I64, cast(u32, i & 3), b.constant(.I64, 255 >> (i / 3)))), i * 8)
    }

    // The numbers of each turn come from memory.
    let turn = b.value(.I64)
    let next = b.newBlock()
    let done = b.newBlock()
    b.copy(turn, b.binary(.And, .I64, 1, b.constant(.I64, 7)))
    b.jump(next)
    b.enter(next)
    var d: [2] u32
    for i in 2_u64
    {
        d[i] = b.binary(.SubF, .F64, b.load(.F64, place, i * 8), b.load(.F64, place, 32 + i * 8))
    }

    let first = b.binary(.MulF, .F64, d[0], d[0])
    let far   = isFused ? b.emit(.MulAddF, .F64, .F64, d[1], d[1], first) :
                b.binary(.AddF, .F64, first, b.binary(.MulF, .F64, d[1], d[1]))
    let near = b.binary(.DivF, .F64, b.float64(0.5), b.binary(.AddF, .F64, far, b.float64(1)))
    for i in 2_u64
    {
        let force = b.unary(.NegF, .F64, b.binary(.MulF, .F64, d[i], near))
        b.store(.F64, place, b.emit(.MulAddF, .F64, .F64, force, near, b.load(.F64, place, 16 + i * 8)), 16 + i * 8)
        b.store(.F64, place, b.emit(.MulAddF, .F64, .F64, b.binary(.MulF, .F64, d[i], near), near, b.load(.F64, place, 48 + i * 8)), 48 + i * 8)
        if isBlocked or i == 1
        {
            // Nothing moves over this one, not even from a turn to the next.
            b.store(.I8, b.binary(.Add, .I64, place, b.binary(.And, .I64, 0, b.constant(.I64, 63))), b.constant(.I8, 1))
        }
    }

    b.copy(turn, b.binary(.Sub, .I64, turn, b.constant(.I64, 1)))
    b.branch(b.compare(.LtS, .I64, b.constant(.I64, 0), turn), next, done)
    b.enter(done)

    // A place that the code does not know keeps the variable in memory.
    var sum = b.load(.I64, b.binary(.Add, .I64, place, b.binary(.And, .I64, 1, b.constant(.I64, 63))), 0)
    for i in 10_u64
    {
        sum = b.binary(.Add, .I64, b.binary(.Mul, .I64, sum, b.constant(.I64, 31)), b.load(.I64, place, i * 8))
    }

    b.ret(.I64, sum)
}

// The speeds are worked on two at a time, unless a store that can touch any of them is in between.
#test
{
    for isBlocked in [false, true]
    {
        var b: IrBuilder
        buildBodies(ref b, isBlocked, true)
        var module = b.module
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref b.module))
        var vectors = 0_u32
        for ref inst in module.functions[0].code where inst.op == .Packed and vectorOpOf(inst.detail) == .MulAdd
        {
            vectors += 1
        }

        Swag.require(vectors == (isBlocked ? 0_u32 : 2))
    }
}

// Both differences serve the speeds and the sum of their squares.
// Square both in one vector before adding the lanes.
#test
{
    var b: IrBuilder
    buildBodies(ref b, false, false)
    var module = b.module
    optimizeModule(ref module, .Full)
    Swag.require(checkModule(ref module, ref b.module))
    var squares = 0_u32
    for ref inst in module.functions[0].code where inst.op == .Packed and vectorOpOf(inst.detail) == .Mul and inst.a == inst.b
    {
        squares += 1
    }

    Swag.require(squares == 1, Format.toString("%", squares).toString())
}

// Each pair has the same two independent calculations. Several pairs fit in one vector loop.
#test
{
    var b: IrBuilder
    discard b.begin("pairs", .I64, [.I64, .I64, .I64, .I64])
    let index = b.value(.I64)
    b.copy(index, b.constant(.I64, 0))
    let loop = b.newBlock()
    let done = b.newBlock()
    b.jump(loop)
    b.enter(loop)
    let offset = b.binary(.Shl, .I64, index, b.constant(.I64, 4))
    let left   = b.binary(.Add, .I64, 0, offset)
    let right  = b.binary(.Add, .I64, 1, offset)
    var x, y: [2] u32
    for i in 2_u64
    {
        x[i] = b.load(.F64, left, i * 8)
        y[i] = b.load(.F64, right, i * 8)
    }

    for i in 2_u64
    {
        b.store(.F64, left, b.binary(.AddF, .F64, x[i], y[i]), i * 8)
    }

    for i in 2_u64
    {
        b.store(.F64, right, b.binary(.SubF, .F64, x[i], y[i]), i * 8)
    }

    b.copy(index, b.binary(.Add, .I64, index, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, index, 2), loop, done)
    b.enter(done)
    b.ret(.I64, index)
    var module = b.module
    optimizeModule(ref module, .Full)
    Swag.require(verifyModule(ref module).isValid())
    var body: X64.Body
    body.build(ref module, 0)
    Swag.require(body.vectorOps.count != 0)

    let program = compileVariant(ref module, 0)
    for count in 1_u64 to 31
    {
        for apart in [0_u64, 1, 2, 5, 64]
        {
            var values, wanted: [128] f64
            for i in values.count
            {
                values[i] = cast(f64, i * i + 3)
            }

            wanted = values
            for i in count
            {
                let at = i * 2
                let a0 = wanted[at]
                let a1 = wanted[at + 1]
                let b0 = wanted[at + apart]
                let b1 = wanted[at + apart + 1]
                wanted[at]             = a0 + b0
                wanted[at + 1]         = a1 + b1
                wanted[at + apart]     = a0 - b0
                wanted[at + apart + 1] = a1 - b1
            }

            Swag.require(program.call(0, cast(u64, ref values[0]), cast(u64, ref values[apart]), count, 0) == count)
            Swag.require(values == wanted)
        }
    }
}
