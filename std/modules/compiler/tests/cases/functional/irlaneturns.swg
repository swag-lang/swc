#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Loops whose turns give numbers to each other, on two or four lanes that do the same work.

private const MaxLanes  = 4
private const MaxStates = 3

private struct TurnWriter
{
    b:         IrWriter
    dice:      IrDice
    input:     u32     // Address of the numbers that the turns read
    output:    u32     // Address of those that they write
    index:     u32
    offset:    u32             // Bytes before the ones of this turn
    states:    [MaxLanes][MaxStates] u32     // Variables
    factors:   [6] u32         // Numbers that do not change in the loop
    plan:      Array!{u32}     // What each lane does
    step:      u64
    lane:      u32
    laneCount: u32
    hasFixed:  bool     // Only what one lane does changes the last variable
}

impl TurnWriter
{
    // Returns `x`, or zero when it is not a number: its bits then depend on the order of the operands.
    mtd ordered(x: u32)->u32 => .b.op(.Select, .F32, x, .b.float32(0), .b.op(.LeF, .F32, x, x))

    // Returns the next number of the plan, which is the same for each lane.
    mtd choose(limit: u32)->u32
    {
        if .step == .plan.count
        {
            .plan.add(.dice.below(1000))
        }

        let choice = .plan[.step]
        .step += 1
        return choice % limit
    }

    mtd factor()->u32
    {
        let place = .choose(6)
        return .factors[.choose(4) != 0 ? place : (place + .lane) % 6]
    }

    // Returns a number that depends on those of this lane.
    mtd tree(from: u32, depth: u32)->u32
    {
        if depth == 0
        {
            return from
        }

        let a     = .tree(from, depth - 1)
        let state = .states[.lane][.choose(MaxStates)]
        switch .choose(9)
        {
        case 0:  return .b.op(.AddF, .F32, a, state)
        case 1:  return .b.op(.MulAddF, .F32, .factor(), a, state)
        case 2:  return .b.op(.MulAddF, .F32, .factor(), a, .b.op(.NegF, .F32, .b.op(.MulF, .F32, .factor(), state)))
        case 3:  return .b.op(.MulAddF, .F32, .b.op(.NegF, .F32, a), .factor(), state)
        case 4:  return .b.op(.SubF, .F32, state, .b.op(.MulF, .F32, a, .factor()))
        case 5:  return .b.op(.MulF, .F32, a, .factor())
        case 6:  return .b.op(.Select, .F32, a, state, .b.op(.LtF, .F32, a, state))
        case 7:  return .b.op(.MulAddF, .F32, .factor(), .b.op(.NegF, .F32, a), state)
        default: return .b.op(.SubF, .F32, a, .factor())
        }
    }

    // Does something that only one lane does.
    mtd disturb(result: u32)
    {
        let other = .states[.dice.chance(60) ? .lane : .dice.below(.laneCount)][.hasFixed and .dice.chance(70) ? MaxStates - 1 : .dice.below(MaxStates)]
        let place = .b.op(.Add, .I64, .dice.chance(50) ? .input : .output, .dice.chance(50) ? .offset : .index)
        switch .hasFixed and .dice.chance(70) ? 3 : .dice.below(5)
        {
        case 0:  .b.store(.F32, place, .ordered(result), .dice.below(5) * 4)
        case 1:  .b.store(.F32, place, .ordered(other), .dice.below(5) * 4)
        case 2:  .b.copy(other, .b.op(.MulF, .F32, other, .b.float32(0.5)))
        case 3:  .b.copy(other, .b.op(.Load, .F32, place, imm: .dice.below(5) * 4))
        default: .b.copy(other, .b.op(.AddF, .F32, result, .b.float32(1)))
        }
    }
}

// Writes the loop. Returns the bits of its variables and of what it wrote.
private func buildTurns(seed: u64)->IrModule
{
    const Turns = 7
    const Bytes = Turns * 16 + 32

    var module: IrModule
    var w = TurnWriter{b: IrWriter.start(ref module, "turns", .I64, [.I64, .I64, .I64, .I64]), dice: IrDice{seed}}
    let b = ref w.b
    w.hasFixed  = w.dice.chance(40)
    w.laneCount = w.dice.chance(50) ? 4 : 2
    w.input     = b.op(.SlotAddress, .I64, b.slot(Bytes, 16))
    w.output    = b.op(.SlotAddress, .I64, b.slot(Bytes, 16))
    var values: [Bytes / 4] u32
    for i in Bytes / 4
    {
        let mixed = b.op(.ShrU, .I64, b.op(.Mul, .I64, i % 4, b.integer(.I64, 0x1E37_79B9_7F4A_7C15)), b.integer(.I64, i % 50))
        let small = b.op(.And, .I32, b.op(.Truncate, .I32, mixed), b.integer(.I32, 31))
        values[i] = b.op(.MulF, .F32, b.op(.IntToFloatS, .F32, b.op(.Sub, .I32, small, b.integer(.I32, 13))), b.float32(0.0625))
        b.store(.F32, w.input, values[i], i * 4)
        b.store(.F32, w.output, values[i], i * 4)
    }

    for i in 6
    {
        w.factors[i] = i == 5 ? b.float32(0.75) : values[i + 3]
    }

    for i in w.laneCount
    {
        for k in MaxStates
        {
            w.states[i][k] = b.value(.F32)
            b.copy(w.states[i][k], values[i * MaxStates + k])
        }
    }

    w.index = b.value(.I64)
    b.copy(w.index, b.integer(.I64, 0))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    w.offset = b.op(.Mul, .I64, w.index, b.integer(.I64, w.laneCount * 4))
    let from     = b.op(.Add, .I64, w.input, w.offset)
    let target   = b.op(.Add, .I64, w.dice.chance(80) ? w.output : w.input, w.offset)
    let trouble  = w.dice.chance(60) ? w.dice.below(w.laneCount) : 9
    let depth    = 1 + w.dice.below(4)
    let isWhole  = w.dice.chance(30)
    let isTurned = w.dice.chance(20)     // The lanes write their numbers in another order
    for i in w.laneCount
    {
        w.step = 0
        w.lane = i
        var x = b.op(.Load, .F32, from, imm: i * 4)
        if isWhole
        {
            // The vectors do not know this work.
            x = b.op(.IntToFloatS, .F32, b.op(.FloatToIntS, .I32, x))
        }

        for k in MaxStates
        {
            x = w.tree(x, depth)
            if w.choose(4) != 0 and not (w.hasFixed and k == MaxStates - 1)
            {
                b.copy(w.states[i][k], b.op(.AddF, .F32, b.op(.MulF, .F32, x, w.factor()), w.choose(2) ? w.factor() : x))
            }

            if i == trouble and w.dice.chance(40)
            {
                w.disturb(x)
            }
        }

        b.store(.F32, target, w.ordered(x), (isTurned ? w.laneCount - 1 - i : i) * 4)
    }

    b.copy(w.index, b.op(.Add, .I64, w.index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, w.index, b.integer(.I64, Turns)), loop, done)
    b.begin(done)
    var hash = b.integer(.I64, 17)
    for i in w.laneCount
    {
        for value in w.states[i] where w.dice.chance(70)
        {
            let bits = b.op(.ExtendU, .I64, b.op(.BitCast, .I32, w.ordered(value)))
            hash = b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), bits)
        }
    }

    for i in cast(u64, Bytes / 8)
    {
        for memory in [w.input, w.output]
        {
            hash = b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.Load, .I64, memory, imm: i * 8))
        }
    }

    b.ret(hash)
    return module
}

private func packTurns(module: *IrModule)->bool
{
    var graph: FlowGraph
    graph.build(ref module.functions[0])
    graph.findLoops()
    var packer: LanePacker
    return packer.run(ref module.functions[0], [], ref graph)
}

// Tells whether a vector goes from one turn to the next.
private func hasVectorTurn(module: *const IrModule)->bool
{
    for ref inst in module.functions[0].code where inst.op == .Copy and inst.type == .V128
    {
        return true
    }

    return false
}

#test
{
    let seeds = seedCount(1200)
    var count = 0_u64
    for seed in seeds
    {
        let source = buildTurns(seed)
        let place  = Format.toString("seed %", seed)
        let check  = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        var module = source
        if packTurns(ref module)
        {
            count += hasVectorTurn(ref module) ? 1 : 0
            let other = verifyModule(ref module)
            Swag.require(other.isValid(), Format.toString("% %", seed, other.message).toString())
            Swag.require(checkModule(ref module, ref source), place.toString())
        }

        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), place.toString())
    }

    Swag.require(count > seeds / 15, Format.toString("% of %", count, seeds).toString())
}

// Writes two filters. The second one also changes a number between the two places where it reads it.
private func buildReread(isChanged: bool)->IrModule
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "reread", .I64, [.I64, .I64, .I64, .I64])
    let input = b.op(.SlotAddress, .I64, b.slot(64, 16))
    for i in 16_u64
    {
        b.store(.F32, input, b.float32(cast(f32, i) * 0.125 + 0.5), i * 4)
    }

    var olds, sides: [2] u32
    for i in 2_u32
    {
        olds[i]  = b.value(.F32)
        sides[i] = b.value(.F32)
        b.copy(olds[i], b.float32(0))
        b.copy(sides[i], b.op(.Load, .F32, input, imm: i * 4))
    }

    let index = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let from = b.op(.Add, .I64, input, b.op(.Mul, .I64, index, b.integer(.I64, 8)))
    let half = b.float32(0.5)
    var xs: [2] u32
    for i in 2_u32
    {
        xs[i] = b.op(.Load, .F32, from, imm: i * 4)
    }

    let next = b.op(.Load, .F32, from, imm: 8)
    for i in 2_u32
    {
        let a = b.op(.AddF, .F32, b.op(.MulF, .F32, xs[i], half), olds[i])
        let c = b.op(.SubF, .F32, b.op(.MulF, .F32, a, sides[i]), half)
        if i == 1 and isChanged
        {
            b.copy(sides[i], next)
        }

        var d = b.op(.AddF, .F32, b.op(.MulF, .F32, c, sides[i]), a)
        for _ in 4
        {
            d = b.op(.AddF, .F32, b.op(.MulF, .F32, d, half), c)
        }

        b.copy(olds[i], b.op(.SubF, .F32, b.op(.MulF, .F32, d, half), c))
    }

    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 6)), loop, done)
    b.begin(done)
    let bits = b.op(.ExtendU, .I64, b.op(.BitCast, .I32, olds[1]))
    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, bits, b.integer(.I64, 31)), b.op(.ExtendU, .I64, b.op(.BitCast, .I32, olds[0]))))
    return module
}

// A variable that a turn reads again after it changes it does not stay the same for the vectors.
#test
{
    for isChanged in [false, true]
    {
        let source = buildReread(isChanged)
        Swag.require(verifyModule(ref source).isValid(), verifyModule(ref source).message)
        var module = source
        Swag.require(packTurns(ref module) != isChanged, Format.toString("%", isChanged).toString())
        Swag.require(checkModule(ref module, ref source))
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source))
    }
}
