#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

const RowBytes = 1024_u32

// Describes a loop that reads elements of a row and writes one of them at each turn.
struct RecurrenceShape
{
    type:          IrType = .I32     // Of the elements
    counter:       IrType = .I64
    step:          u32    = 1
    reads:         u32    = 0     // Distance from the counter to the element to read
    writes:        u32    = 1
    turns:         u32    = 40
    start:         u32    = 0
    isSigned:      bool
    isConditional: bool     // The store does not run at each turn
    writesFirst:   bool     // The load comes after the store
    isOther:       bool     // Something else is written, at a place that the third parameter gives
    stepsFirst:    bool     // The counter changes before the load
    isFixed:       bool     // The elements are the same ones at each turn
    divides:       bool     // A division that can stop the program comes before the load
    isBranched:    bool     // A part of the turn is behind a branch, so that the loop has several blocks
}

// Returns the address of the element at `distance` from the counter.
func elementOf(b: *IrBuilder, shape: *const RecurrenceShape, row, index, distance: u32)->u32
{
    let far  = b.constant(shape.counter, distance)
    let near = shape.isFixed ? far : b.binary(.Add, shape.counter, index, far)
    let wide = shape.counter == .I64 ? near : b.emit(shape.isSigned ? .ExtendS : .ExtendU, .I64, .I64, near)
    return b.binary(.Add, .I64, row, b.binary(.Shl, .I64, wide, b.constant(.I64, X64.sizeLog2(shape.type))))
}

// Writes `for i { x ^= row[i + reads]; row[i + writes] = x * 3 + i }`.
func buildRecurrence(b: *IrBuilder, shape: *const RecurrenceShape)
{
    discard b.begin("row", .I64, [.I64, .I64, .I64, .I64])
    let row = b.emit(.SlotAddress, .I64, .I64, b.slot(RowBytes), NoValue)
    b.raw(.MemZero, .Void, NoValue, row, NoValue, RowBytes)
    for i in 4_u32
    {
        b.store(.I64, row, i, i * 8)
    }

    let index = b.value(shape.counter)
    let total = b.value(shape.type)
    let extra = b.value(.I64)
    b.copy(extra, 3)
    let rest = b.value(.I64)
    b.copy(rest, 1)
    b.copy(index, b.constant(shape.counter, shape.start))
    b.copy(total, b.constant(shape.type, 5))
    let loop = b.newBlock()
    let done = b.newBlock()
    let end  = b.newBlock()
    b.jump(loop)
    b.enter(loop)
    if shape.stepsFirst
    {
        b.copy(index, b.binary(.Add, shape.counter, index, b.constant(shape.counter, shape.step)))
    }

    if shape.isOther
    {
        let at = b.binary(.And, .I64, 2, b.constant(.I64, 0xFF))
        b.store(shape.type, b.binary(.Add, .I64, row, at), total)
    }

    if shape.writesFirst
    {
        b.store(shape.type, elementOf(b, shape, row, index, shape.writes), total)
    }

    if shape.divides
    {
        b.copy(rest, b.binary(.Add, .I64, b.binary(.DivU, .I64, shape.counter == .I64 ? index : b.emit(.ExtendU, .I64, .I64, index), 3), rest))
    }

    let old = b.load(shape.type, elementOf(b, shape, row, index, shape.reads))
    b.copy(total, b.binary(.Xor, shape.type, total, old))
    let next = b.binary(.Add, shape.type, b.binary(.Mul, shape.type, total, b.constant(shape.type, 3)), old)
    if shape.isBranched
    {
        // A division stays behind its branch.
        let some = b.newBlock()
        let rest = b.newBlock()
        b.branch(b.compare(.LtU, shape.type, total, b.constant(shape.type, 60)), some, rest)
        b.enter(some)
        b.copy(extra, b.binary(.Add, .I64, b.binary(.DivU, .I64, extra, b.constant(.I64, 10)), 1))
        b.jump(rest)
        b.enter(rest)
    }

    if shape.isConditional
    {
        let write = b.newBlock()
        b.branch(b.compare(.LtU, shape.type, total, b.constant(shape.type, 100)), done, write)
        b.enter(write)
    }

    if not shape.writesFirst
    {
        b.store(shape.type, elementOf(b, shape, row, index, shape.writes), next)
    }

    b.jump(done)
    b.enter(done)
    if not shape.stepsFirst
    {
        b.copy(index, b.binary(.Add, shape.counter, index, b.constant(shape.counter, shape.step)))
    }

    let limit = shape.start + shape.turns * shape.step
    b.branch(b.compare(shape.isSigned ? .LtS : .LtU, shape.counter, index, b.constant(shape.counter, limit)), loop, end)
    b.enter(end)
    var result = b.binary(.And, .I64, b.constant(.I64, 0), 0)
    for i in RowBytes / 32
    {
        let part = b.load(.I64, row, cast(u64, i) * 32)
        result = b.binary(.Add, .I64, b.binary(.Mul, .I64, result, b.constant(.I64, 31)), part)
    }

    let last = shape.type == .I64 ? total : b.emit(.ExtendU, .I64, .I64, total)
    b.ret(.I64, b.binary(.Add, .I64, b.binary(.Xor, .I64, result, last), b.binary(.Add, .I64, extra, rest)))
}

// Returns whether the optimizer keeps the result of `shape`, and how many loads of its loop are left.
func checkRecurrence(shape: RecurrenceShape)->struct {isRight: bool, loads: u32}
{
    var b: IrBuilder
    buildRecurrence(ref b, ref shape)
    let source = b.module
    Swag.require(verifyModule(ref b.module).isValid())
    optimizeModule(ref b.module, .Full)
    Swag.require(verifyModule(ref b.module).isValid())
    var loads = 0_u32
    let code  = ref b.module.functions[0]
    for block, i in code.blocks
    {
        // The loop goes back from its last block.
        let last = code.code[block.first + block.count - 1]
        if last.op != .Branch or (last.a > i and last.b > i)
        {
            continue
        }

        for k in code.blocks[Math.min(last.a, last.b)].first until block.first + block.count
        {
            loads += code.code[k].op == .Load ? 1 : 0
        }
    }

    return {checkModule(ref b.module, ref source), loads}
}

func leavesLoads(shape: RecurrenceShape, count: u32)->bool
{
    let result = checkRecurrence(shape)
    return result.isRight and result.loads == count
}

// The number stored at one turn is not loaded at the next one.
#test
{
    const Types: [4] IrType = [.I8, .I16, .I32, .I64]
    for type in Types
    {
        for counter in [IrType.I32, .I64]
        {
            for i in 4
            {
                let base  = RecurrenceShape{type: type, counter: counter, isSigned: i & 1 != 0, isBranched: i & 2 != 0}
                var shape = base
                Swag.require(leavesLoads(shape, 0))
                shape.step   = 2
                shape.reads  = 1
                shape.writes = 3
                Swag.require(leavesLoads(shape, 0))
                shape.start = 3
                Swag.require(leavesLoads(shape, 0))
            }
        }
    }
}

// Nor when it always is at the same place.
#test
{
    for isBranched in [false, true]
    {
        Swag.require(leavesLoads(RecurrenceShape{isBranched: isBranched, isFixed: true, reads: 1}, 0))
        Swag.require(checkRecurrence(RecurrenceShape{isBranched: isBranched, isFixed: true}).isRight)
    }
}

// The load stays when something else can change the number, or when the store wrote elsewhere.
#test
{
    for isBranched in [false, true]
    {
        let base  = RecurrenceShape{isBranched: isBranched}
        var shape = base
        shape.isOther = true
        Swag.require(leavesLoads(shape, 1))
        shape = base
        shape.isConditional = true
        Swag.require(leavesLoads(shape, 1))
        shape = base
        shape.writesFirst = true
        Swag.require(leavesLoads(shape, 1))
        shape         = base
        shape.divides = true
        Swag.require(leavesLoads(shape, 1))
        shape        = base
        shape.writes = 2
        Swag.require(leavesLoads(shape, 1))
        shape       = base
        shape.reads = 2
        Swag.require(leavesLoads(shape, 1))
        shape      = base
        shape.step = 2
        Swag.require(leavesLoads(shape, 1))
    }
}

// Runs random shapes.
#test
{
    const Types: [4] IrType = [.I8, .I16, .I32, .I64]
    for seed in 600_u64
    {
        var dice  = IrDice{seed}
        let shape = RecurrenceShape{
            type: dice.pick(Types),
            counter: dice.chance(50) ? .I32 : .I64,
            step: 1 + dice.below(3),
            reads: dice.below(4),
            writes: dice.below(4),
            turns: 9 + dice.below(30),
            start: dice.below(3),
            isSigned: dice.chance(50),
            isConditional: dice.chance(15),
            writesFirst: dice.chance(15),
            isOther: dice.chance(15),
            stepsFirst: dice.chance(20),
            isBranched: dice.chance(50),
            isFixed: dice.chance(10),
            divides: dice.chance(10)}
        Swag.require(checkRecurrence(shape).isRight, Format.toString("seed %", seed).toString())
    }
}
