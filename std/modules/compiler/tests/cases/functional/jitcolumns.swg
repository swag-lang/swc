#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

const Vectors = 48_u32     // The loops change some of them
const Size    = 2048_u32

enum PartKind
{
    Shared     // A float that the four lanes read
    Row        // One float of a vector
    Column     // One float of a matrix that the loop does not change
    Work
}

// Holds a part of what each lane computes.
struct Part
{
    kind: PartKind
    op:   IrOp
    a:    u32
    b:    u32
    c:    u32
    at:   u32     // Place of the numbers
    step: u32     // Distance between the ones of two lanes
}

// Writes functions with a loop that computes the four floats of each vector.
struct ColumnWriter
{
    b:      IrBuilder
    dice:   IrDice
    parts:  Array!{Part}
    early:  Array!{u32}     // Floats loaded before the first store
    matrix: u32
    vector: u32
}

impl ColumnWriter
{
    // Chooses what the lanes compute, and returns its index.
    mtd choose(depth: u32)->u32
    {
        const Ops: [6] IrOp = [.AddF, .MulF, .AddF, .MulF, .SubF, .MulAddF]
        var part: Part
        let isWork = depth < 2 or (depth < 5 and .dice.below(2))
        if isWork
        {
            part.kind = .Work
            part.op   = Ops[.dice.below(6)]
            part.a    = .choose(depth + 1)
            part.b    = .choose(depth + 1)
            part.c    = part.op == .MulAddF ? .choose(depth + 1) : 0
        }
        else
        {
            const Kinds: [4] PartKind = [.Shared, .Row, .Column, .Column]
            part.kind = Kinds[.dice.below(4)]
            part.at   = .dice.below(4) * 4
            part.step = part.kind == .Row or .dice.below(4) == 0 ? 4 : 16
        }

        .parts.add(part)
        return cast(u32, .parts.count - 1)
    }

    // Computes part `index` of lane `lane`.
    mtd compute(index, lane: u32)->u32
    {
        let part = .parts[index]
        switch part.kind
        {
        case .Shared:
            return .early[part.at / 4]

        case .Row:
            return .early[lane]

        case .Column:
            return .b.load(.F32, .matrix, part.at + lane * part.step)

        case .Work:
            let a = .compute(part.a, lane)
            let b = .compute(part.b, lane)
            if part.op == .MulAddF
            {
                let c = .compute(part.c, lane)
                return .b.emit(.MulAddF, .F32, .F32, a, b, c)
            }

            return .b.binary(part.op, .F32, a, b)
        }
    }

    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        discard .b.begin("columns", .I64, [.I64, .I64, .I64, .I64])
        let slot = .b.slot(Size)
        let base = .b.emit(.SlotAddress, .I64, .I64, slot, NoValue, 0)
        let fill = .b.value(.I64)
        .b.copy(fill, .b.constant(.I64, 0))
        let filling = .b.newBlock()
        let filled  = .b.newBlock()
        .b.jump(filling)
        .b.enter(filling)

        // Small numbers that are not zero never give infinities.
        let mixed = .b.binary(.And, .I64, .b.binary(.Xor, .I64, fill, 0), .b.constant(.I64, 31))
        let value = .b.unary(.IntToFloatS, .F32, .b.binary(.Or, .I64, mixed, .b.constant(.I64, 1)))
        .b.store(.F32, .b.binary(.Add, .I64, base, fill), value)
        .b.copy(fill, .b.binary(.Add, .I64, fill, .b.constant(.I64, 4)))
        .b.branch(.b.compare(.LtU, .I64, fill, .b.constant(.I64, Size)), filling, filled)
        .b.enter(filled)

        // The matrix can be before the vectors, among them or after them.
        const Places: [6] u32 = [0, 0, 60, 96, 1200, 1500]
        .matrix = .b.binary(.Add, .I64, base, .b.constant(.I64, Places[.dice.below(6)]))
        .vector = .b.binary(.Add, .I64, base, .b.constant(.I64, 80 + cast(u64, .dice.below(3)) * 4))
        let slots = 4 + .dice.below(Vectors)
        let index = .b.value(.I64)
        let start = .dice.below(3)
        let last  = .b.binary(.Sub, .I64, .b.constant(.I64, slots), .b.constant(.I64, .dice.below(2)))
        .b.copy(index, .b.constant(.I64, start))
        let loop = .b.newBlock()
        let done = .b.newBlock()
        .b.jump(loop)
        .b.enter(loop)
        let isWide = .dice.below(4) == 0
        let place  = .b.binary(.Add, .I64, .vector, .b.binary(.Shl, .I64, index, .b.constant(.I64, isWide ? 5 : 4)))
        for i in 4
        {
            .early.add(.b.load(.F32, place, i * 4))
        }

        // Several vectors at each turn.
        for group in isWide ? 2_u32 : 1
        {
            let root = .choose(0)
            for lane in 4
            {
                .b.store(.F32, place, .compute(root, lane), group * 16 + lane * 4)
            }
        }

        .b.copy(index, .b.binary(.Add, .I64, index, .b.constant(.I64, 1)))
        .b.branch(.b.compare(.dice.below(2) ? .LtU : .LtS, .I64, index, last), loop, done)
        .b.enter(done)
        let at  = .b.value(.I64)
        let sum = .b.value(.I64)
        .b.copy(at, .b.constant(.I64, 0))
        .b.copy(sum, index)
        let adding = .b.newBlock()
        let end    = .b.newBlock()
        .b.jump(adding)
        .b.enter(adding)
        let word = .b.load(.I64, .b.binary(.Add, .I64, base, at))
        .b.copy(sum, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, sum, .b.constant(.I64, 31)), word))
        .b.copy(at, .b.binary(.Add, .I64, at, .b.constant(.I64, 8)))
        .b.branch(.b.compare(.LtU, .I64, at, .b.constant(.I64, Size)), adding, end)
        .b.enter(end)
        .b.ret(.I64, sum)
    }
}

// Runs the loops as they are written, and once optimized. Many of them get vectors.
#test
{
    var vectors = 0_u32
    for seed in seedCount(300)
    {
        var writer: ColumnWriter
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
