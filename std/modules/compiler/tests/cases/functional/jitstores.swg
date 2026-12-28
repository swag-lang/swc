#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

const FieldBytes = 96_u32

// Writes integers next to each other in memory, that one store can write, or almost.
struct FieldWriter
{
    dice:   IrDice
    b:      IrBuilder
    memory: u32
    base:   u32     // What the addresses of the current group come from
    noise:  u32
    type:   IrType
    size:   u32
    count:  u32
}

// Tells how a group computes what it writes.
struct FieldPlan
{
    kind:  u32
    op:    IrOp
    from:  u32     // Offset of what it reads
    other: u32
    value: u32
    bits:  u64
}

impl FieldWriter
{
    mtd write(seed: u64)
    {
        .dice  = IrDice{seed}
        .noise = .dice.pick([0_u32, 0, 2, 8])
        discard .b.begin("fields", .I64, [.I64, .I64, .I64, .I64])
        .memory = .b.emit(.SlotAddress, .I64, .I64, .b.slot(FieldBytes), NoValue)
        for i in FieldBytes / 8
        {
            let mixed = .b.binary(.Mul, .I64, .b.binary(.Add, .I64, i & 3, .b.constant(.I64, i + 1)), .b.constant(.I64, 0x9E37_79B9_7F4A_7C15))
            .b.store(.I64, .memory, mixed, i * 8)
        }

        let isLoop = .dice.chance(50)
        let index  = .b.value(.I64)
        let body   = .b.newBlock()
        let done   = .b.newBlock()
        .b.copy(index, .b.constant(.I64, 0))
        .b.jump(body)
        .b.enter(body)
        .base = .b.binary(.Add, .I64, .memory, index)
        for _ in 1 + .dice.below(3)
        {
            .group()
        }

        .b.copy(index, .b.binary(.Add, .I64, index, .b.constant(.I64, .dice.pick([4_u64, 8, 8, 16]))))
        .b.branch(isLoop ? .b.compare(.LtU, .I64, index, .b.constant(.I64, 48)) : .b.constant(.I8, 0), body, done)
        .b.enter(done)

        var hash = .b.binary(.Add, .I64, 3, index)
        for i in FieldBytes / 8
        {
            hash = .b.binary(.Mul, .I64, .b.binary(.Xor, .I64, hash, .b.load(.I64, .memory, i * 8)), .b.constant(.I64, 0x100_0000_01B3))
        }

        .b.ret(.I64, hash)
    }

    mtd group()
    {
        .type  = .dice.pick([IrType.I8, .I8, .I8, .I16, .I32])
        .size  = cast(u32, widthOf(.type))
        .count = .dice.pick([2_u32, 4, 4, 8]) / (.size == 4 ? 2 : 1)
        let from: IrType = .dice.chance(50) ? .I64 : .I32
        let source       = .dice.below(4)
        let plan         = FieldPlan{
            kind: .dice.below(6),
            op: .dice.pick([IrOp.And, .Or, .Xor]),
            from: .dice.below(40),
            other: .dice.below(40),
            value: from == .I64 ? source : .b.emit(.Truncate, .I32, .I32, source),
            bits: .dice.next()}

        // All the reads can come first, or each one just before its store.
        let start     = .dice.below(40)
        let isEarly   = .dice.chance(40)
        let isSwapped = .dice.chance(30)
        let isDown    = .dice.chance(20)
        var values: [8] u32
        for i in .count
        {
            let k = isDown ? .count - 1 - i : i
            values[k] = .field(plan, k, from, isSwapped)
            if not isEarly
            {
                .put(start + k * .size, values[k])
            }
        }

        for i in .count where isEarly
        {
            .put(start + i * .size, values[i])
        }
    }

    mtd put(offset, value: u32)
    {
        .b.store(.type, .base, value, offset + (.dice.chance(.noise) ? 1_u32 : 0))
        if .dice.chance(.noise)
        {
            .b.store(.I8, .memory, .type == .I8 ? value : .b.emit(.Truncate, .I8, .I8, value), .dice.below(FieldBytes))
        }
    }

    // Returns what part `k` of a group holds.
    mtd field(plan: FieldPlan, k: u32, from: IrType, isSwapped: bool)->u32
    {
        let place = (.dice.chance(.noise) ? k ^ 1 : k) * .size
        let bits  = .size * 8
        switch plan.kind
        {
        case 0:
            return .b.constant(.type, plan.bits >> (place * 8) & Swag.U64.Max >> (64 - bits))

        case 1, 2:
            let last  = .count * .size - .size
            let shift = (isSwapped ? last - Math.min(place, last) : place) * 8 % (widthOf(from) * 8)
            let moved = shift ? .b.binary(.ShrU, from, plan.value, .b.constant(from, shift)) : plan.value
            return from == .type ? moved : .b.emit(.Truncate, .type, .type, moved)

        case 3:
            return .b.load(.type, .base, plan.from + place)

        default:
            let first  = .b.load(.type, .base, plan.from + place)
            let second = plan.kind == 4 ? .b.load(.type, .memory, plan.other + place) : .field(FieldPlan{kind: plan.other & 1, value: plan.value, bits: plan.bits}, k, from, false)
            return .b.binary(plan.op, .type, first, second)
        }
    }
}

// Returns how many stores of `type` the first function of `module` has.
func countStores(module: *const IrModule, type: IrType, isSwap = false)->u32
{
    var body:  X64.Body
    var count: u32
    body.build(module, 0)
    for ref inst in body.insts where inst.op == .Store and inst.type == type and (inst.form == .SwapBytes) == isSwap
    {
        count += 1
    }

    return count
}

func countWritten(module: *const IrModule)->u32 => countOf(module, 0, .Store)

func countStores(module: *const IrModule)->u32
{
    return countStores(module, .I8) + countStores(module, .I16) + countStores(module, .I32) + countStores(module, .I64) +
           countStores(module, .I32, true) + countStores(module, .I64, true) + countStores(module, .I16, true)
}

#test
{
    let seeds = seedCount(1500)
    var joined, swapped: u32
    for seed in seeds
    {
        var writer: FieldWriter
        writer.write(seed)
        let source = ref writer.b.module
        Swag.require(verifyModule(source).isValid(), verifyModule(source).message)
        var module = deref source
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(source) and checkModule(ref module, source), Format.toString("seed %", seed).toString())
        joined  += countStores(source) < countWritten(source) ? 1 : 0
        swapped += countStores(source, .I16, true) + countStores(source, .I32, true) + countStores(source, .I64, true) ? 1 : 0
    }

    Swag.require(joined > seeds / 2 and swapped > seeds / 20, Format.toString("% %", joined, swapped).toString())
}

// Starts a function that gets two addresses and two integers.
func startFields()->IrBuilder
{
    var b: IrBuilder
    discard b.begin("fields", .I64, [.I64, .I64, .I64, .I64])
    return b
}

// The bytes of an integer, in both orders.
#test
{
    for isSwap in [false, true]
    {
        var b = startFields()
        for i in 8_u64
        {
            let shift = (isSwap ? 7 - i : i) * 8
            let moved = shift ? b.binary(.ShrU, .I64, 2, b.constant(.I64, shift)) : 2
            b.store(.I8, 0, b.emit(.Truncate, .I8, .I8, moved), i)
        }

        b.ret(.I64, 2)
        Swag.require(countStores(ref b.module, .I64, isSwap) == 1 and countStores(ref b.module) == 1)
    }
}

// Constants, a copy, and an operation on bytes in memory.
#test
{
    var b = startFields()
    for i in 4_u64
    {
        b.store(.I8, 0, b.constant(.I8, i + 1), i)
        b.store(.I8, 0, b.load(.I8, 0, i + 16), i + 8)
        b.store(.I8, 0, b.binary(.Xor, .I8, b.load(.I8, 0, i + 24), b.load(.I8, 0, i + 32)), i + 24)
    }

    b.ret(.I64, 2)
    Swag.require(countStores(ref b.module, .I32) == 3 and countStores(ref b.module) == 3)
}

// What the first store writes can be what the second one reads.
#test
{
    var b = startFields()
    for i in 4_u64
    {
        b.store(.I8, 0, b.load(.I8, 1, i), i)
    }

    b.ret(.I64, 2)
    Swag.require(countStores(ref b.module, .I8) == 4)
}
