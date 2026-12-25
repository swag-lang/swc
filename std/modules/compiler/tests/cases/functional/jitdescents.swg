#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

// Loops on arrays that vectors can walk in both directions, when nothing they write is where they still have to read.

private const Bytes = 1024_u32     // Of the variable that holds all the arrays

private struct WalkWriter
{
    b:         IrWriter
    dice:      IrDice
    lane:      IrType
    memory:    u32      // Address of the variable
    index:     u32      // The counter, in 64 bits
    isDown:    bool     // The counter goes down
    isBack:    bool     // The arrays are walked from the last element
    isUnknown: bool     // The places come from the parameters
}

impl WalkWriter
{
    // Returns the address of an array that can overlap the other ones.
    mtd array()->u32
    {
        let place = .dice.chance(50) ? .dice.below(4) * 256 : .dice.below(40) * .size()
        let start = .b.integer(.I64, 128 + place % 640)
        if not .isUnknown
        {
            return .b.op(.Add, .I64, .memory, start)
        }

        let moved = .b.op(.Mul, .I64, .b.op(.And, .I64, .dice.below(4), .b.integer(.I64, 3)), .b.integer(.I64, .size()))
        return .b.op(.Add, .I64, .b.op(.Add, .I64, .memory, start), moved)
    }

    mtd size()->u32 => cast(u32, sizeOf(.lane))

    // Returns the address of the element of this turn. One array in ten goes the other way.
    mtd element(array: u32)->u32
    {
        let isBack = .isBack != .dice.chance(10)
        let offset = .b.op(.Mul, .I64, .index, .b.integer(.I64, .size()))
        return isBack == .isDown ? .b.op(.Add, .I64, array, offset) : .b.op(.Sub, .I64, array, offset)
    }
}

// Writes `for ... { into[i] = from[i] op other[i] op one[0] }`, and returns a sum of all the memory.
private func buildWalk(seed: u64, isDown: *bool)->IrModule
{
    const Lanes: [4] IrType = [.I8, .I16, .I32, .I64]

    var module: IrModule
    var w = WalkWriter{b: IrWriter.start(ref module, "walk", .I64, [.I64, .I64, .I64, .I64]), dice: IrDice{seed}}
    w.lane      = w.dice.pick(Lanes)
    w.isDown    = w.dice.chance(60)
    w.isBack    = w.dice.chance(50)
    w.isUnknown = w.dice.chance(50)
    let b = ref w.b
    deref isDown = w.isDown
    w.memory     = b.op(.SlotAddress, .I64, b.slot(Bytes))
    let fill = b.value(.I64)
    b.copy(fill, b.integer(.I64, 0))
    let filling = b.addBlock()
    let ready   = b.addBlock()
    b.jump(filling)
    b.begin(filling)
    let mix = b.op(.Mul, .I64, b.op(.Add, .I64, fill, 0), b.integer(.I64, 0x1E37_79B9_7F4A_7C15))
    b.store(.I64, b.op(.Add, .I64, w.memory, fill), mix)
    b.copy(fill, b.op(.Add, .I64, fill, b.integer(.I64, 8)))
    b.branch(b.op(.LtU, .I64, fill, b.integer(.I64, Bytes)), filling, ready)
    b.begin(ready)

    // A counter that starts at zero, or that ends there. The arrays keep 128 bytes on each side.
    let type    = w.dice.chance(30) ? IrType.I32 : .I64
    let most    = 128 / w.size()
    let few     = most < 40 ? most : 40
    let turns   = w.dice.chance(50) ? few & ~7_u32 : 1 + w.dice.below(few)
    let some    = b.op(.And, type, type == .I64 ? 3_u32 : b.op(.Truncate, .I32, 3), b.integer(type, turns - 1))
    let count   = w.dice.chance(40) ? b.integer(type, turns) : b.op(.Add, type, some, b.integer(type, 1))
    let into    = w.array()
    let from    = w.array()
    let other   = w.array()
    let single  = w.array()
    let counter = b.value(type)
    b.copy(counter, w.isDown ? count : b.integer(type, 0))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let one = b.integer(type, 1)

    // The counter moves at the start of the turn, or at the end.
    let isEarly = w.dice.chance(50)
    if isEarly
    {
        b.copy(counter, b.op(w.isDown ? .Sub : .Add, type, counter, one))
    }

    w.index = type == .I64 ? counter : b.op(.ExtendS, .I64, counter)
    const Ops: [4] IrOp = [.Add, .Sub, .Xor, .And]
    var value = b.op(.Load, w.lane, w.element(from))
    if w.dice.chance(40)
    {
        value = b.op(w.dice.pick(Ops), w.lane, value, b.op(.Load, w.lane, w.element(other)))
    }

    // An element that stays the same, unless the loop writes it.
    if w.dice.chance(40)
    {
        value = b.op(w.dice.pick(Ops), w.lane, value, b.op(.Load, w.lane, single))
    }

    b.store(w.lane, w.element(into), value)
    if w.dice.chance(20)
    {
        b.store(w.lane, w.element(other), b.op(.Xor, w.lane, value, b.op(.Load, w.lane, w.element(from))))
    }

    if not isEarly
    {
        b.copy(counter, b.op(w.isDown ? .Sub : .Add, type, counter, one))
    }

    // `>`, `!=`, or `>=` with a limit that is one more.
    let end = w.isDown ? b.integer(type, 0) : count
    switch w.dice.below(3)
    {
    case 0:  b.branch(b.op(.Ne, type, counter, end), loop, done)
    case 1:  b.branch(w.isDown ? b.op(.LtS, type, end, counter) : b.op(.LtS, type, counter, end), loop, done)
    default: b.branch(w.isDown ? b.op(.LeS, type, one, counter) : b.op(.LeS, type, b.op(.Add, type, counter, one), end), loop, done)
    }

    b.begin(done)
    let at    = b.value(.I64)
    let total = b.value(.I64)
    b.copy(at, b.integer(.I64, 0))
    b.copy(total, type == .I64 ? counter : b.op(.ExtendS, .I64, counter))
    let adding = b.addBlock()
    let added  = b.addBlock()
    b.jump(adding)
    b.begin(adding)
    let word = b.op(.Load, .I64, b.op(.Add, .I64, w.memory, at))
    b.copy(total, b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 31)), word))
    b.copy(at, b.op(.Add, .I64, at, b.integer(.I64, 8)))
    b.branch(b.op(.LtU, .I64, at, b.integer(.I64, Bytes)), adding, added)
    b.begin(added)
    b.ret(total)
    return module
}

#test
{
    let seeds = seedCount(600)
    var up, down, spreads: u64
    for seed in seeds
    {
        var isDown: bool
        let source = buildWalk(seed, ref isDown)
        let place  = Format.toString("seed %", seed)
        let check  = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        var module = source
        optimizeModule(ref module, .Full)
        var body: X64.Body
        body.build(ref module, 0)
        if body.vectorLoops.count
        {
            up   += isDown ? 0 : 1
            down += isDown ? 1 : 0
        }

        for ref op in body.vectorOps where op.shape == .Spread
        {
            spreads += 1
            break
        }

        Swag.require(checkModule(ref module, ref source), place.toString())
    }

    let counts = Format.toString("% up, % down, % spreads", up, down, spreads)
    Swag.require(up > seeds / 20 and down > seeds / 20 and spreads > seeds / 20, counts.toString())
}
