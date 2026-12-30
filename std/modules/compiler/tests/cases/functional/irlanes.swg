#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Four numbers that the same operations compute, and the signs that a bit chooses.

private const Lanes = 4

private struct TreeWriter
{
    b:       IrWriter
    dice:    IrDice
    memory:  u32             // Address of the floats
    bytes:   u32             // Address of the integers
    numbers: [6] u32         // Floats that every lane can read
    bits:    [6] u32         // Integers of 8 bits
    plan:    Array!{u32}     // What the tree of each lane does
    step:    u64
    lane:    u32
    shared:  [4] u32 = NoValue     // Results of this lane that several trees read
    isOdd:   bool     // This lane does one thing differently
}

impl TreeWriter
{
    // Returns the next number of the plan, which is the same for each lane.
    mtd choose(limit: u32)->u32
    {
        if .step == .plan.count
        {
            .plan.add(.dice.below(1000))
        }

        let choice = .plan[.step]
        .step += 1
        return (choice + (.isOdd and .dice.chance(5) ? 1_u32 : 0)) % limit
    }

    // Returns a leaf, which often depends on the lane.
    mtd leaf()->u32
    {
        let place = .choose(6)
        if .shared[0] != NoValue and .choose(4) != 0
        {
            return .shared[place % 4]
        }

        switch .choose(6)
        {
        case 0:  return .numbers[place]
        case 1:  return .numbers[(place + (.lane & 1)) % 6]
        case 2:  return .numbers[(place + (.lane >> 1)) % 6]
        case 3:  return .b.op(.Load, .F32, .memory, imm: .lane * 4)
        case 4:  return .b.op(.Load, .F32, .memory, imm: (.lane * 3 + place) % 12 * 4)
        default: return .b.float32(cast(f32, cast(s32, place)) - 2)
        }
    }

    mtd byte()->u32 => .bits[(.choose(6) + (.choose(3) != 0 ? .lane : 0)) % 6]

    mtd condition()->u32
    {
        if .choose(3) == 0
        {
            const Tests: [2] IrOp = [.LtF, .LeF]
            let op = Tests[.choose(2)]
            let a  = .leaf()
            return .b.op(op, .F32, a, .leaf())
        }

        const Tests: [6] IrOp = [.LtU, .LeU, .Eq, .Ne, .LtS, .LeS]
        let op   = Tests[.choose(6)]
        let mask = .b.integer(.I8, .choose(2) != 0 ? 7 : 200)
        let part = .b.op(.And, .I8, .byte(), mask)
        if op == .LtS or op == .LeS
        {
            return .b.op(op, .I32, .b.op(.ExtendU, .I32, part), .b.integer(.I32, 3))
        }

        return .b.op(op, .I8, part, .b.integer(.I8, 4))
    }

    mtd tree(depth: u32)->u32
    {
        if depth == 0
        {
            return .leaf()
        }

        const Works: [10] IrOp = [.AddF, .SubF, .MulF, .MulAddF, .NegF, .FloorF, .Select, .BitCast, .AddF, .MulF]
        let op = Works[.choose(10)]
        let a  = .tree(depth - 1)
        switch op
        {
        case .NegF, .FloorF:
            return .b.op(op, .F32, a)

        case .MulAddF:
            let other = .tree(depth - 1)
            return .b.op(op, .F32, a, other, .leaf())

        case .Select:
            let other = .leaf()
            if .choose(3) != 0
            {
                // The smaller number or the greater one.
                let isLess = .choose(2) == 0
                let op     = .choose(5) == 0 ? IrOp.LeF : .LtF
                return .b.op(.Select, .F32, a, other, .b.op(op, .F32, isLess ? a : other, isLess ? other : a))
            }

            return .b.op(.Select, .F32, a, other, .condition())

        case .BitCast:

            // The sign that a bit of a byte tells.
            let place = .choose(8)
            let bit   = .b.op(.And, .I32, .b.op(.ExtendU, .I32, .byte()), .b.integer(.I32, 1_s64 << place))
            let sign  = .b.op(.Shl, .I32, bit, .b.integer(.I32, 31 - place))
            return .b.op(.BitCast, .F32, .b.op(.Xor, .I32, .b.op(.BitCast, .I32, a), sign))

        default:
            let other    = .tree(depth > 1 and .choose(2) != 0 ? 1 : 0)
            let isTurned = .isOdd and (op == .AddF or op == .MulF)
            return .b.op(op, .F32, isTurned ? other : a, isTurned ? a : other)
        }
    }
}

// Runs the packer alone.
private func packLanes(module: *IrModule)->bool
{
    var graph: FlowGraph
    graph.build(ref module.functions[0])
    graph.findLoops()
    var packer: LanePacker
    return packer.run(ref module.functions[0], [], ref graph)
}

// Writes the four trees, with some code that reads a result before the next tree or that writes the memory.
private func buildLanes(seed: u64)->IrModule
{
    var module: IrModule
    var w = TreeWriter{b: IrWriter.start(ref module, "lanes", .I64, [.I64, .I64, .I64, .I64]), dice: IrDice{seed}}
    let b = ref w.b
    w.memory = b.op(.SlotAddress, .I64, b.slot(64, 16))
    w.bytes  = b.op(.SlotAddress, .I64, b.slot(8))
    for i in 12_u32
    {
        let mixed = b.op(.ShrU, .I64, b.op(.Mul, .I64, i % 4, b.integer(.I64, 0x1E37_79B9_7F4A_7C15)), b.integer(.I64, i * 4))
        let small = b.op(.And, .I32, b.op(.Truncate, .I32, mixed), b.integer(.I32, 31))
        let value = b.op(.IntToFloatS, .F32, b.op(.Sub, .I32, small, b.integer(.I32, 13)))
        b.store(.F32, w.memory, b.op(.MulF, .F32, value, b.float32(0.25)), i * 4)
    }

    b.store(.I64, w.bytes, b.op(.Mul, .I64, 1, b.integer(.I64, 0x1E37_79B9_7F4A_7C15)))
    for i in 6
    {
        w.numbers[i] = b.op(.Load, .F32, w.memory, imm: i * 4 + 16)
        w.bits[i]    = b.op(.Load, .I8, w.bytes, imm: i)
    }

    let total = b.value(.F32)
    b.copy(total, b.float32(1))
    let depth = 2 + w.dice.below(6)
    let odd   = w.dice.chance(30) ? w.dice.below(4) : 9
    var results: [Lanes] u32
    for i in Lanes
    {
        w.step     = 0
        w.lane     = cast(u32, i)
        w.isOdd    = i == odd
        results[i] = w.tree(depth)
        switch w.dice.below(16)
        {
        case 0:
            b.copy(total, b.op(.AddF, .F32, total, results[i]))

        case 1:
            b.store(.F32, w.memory, results[i], w.dice.below(3) * 4)

        case 2:
            b.store(.F32, w.memory, total, w.dice.below(3) * 4)

        case 3:
            results[i] = b.op(.SubF, .F32, results[i], results[w.dice.below(i + 1)])

        case 4:
            w.numbers[w.dice.below(6)] = results[i]

        case 5:
            results[i] = b.op(.AddF, .F32, results[i], total)

        case 6:
            b.copy(total, b.op(.MulF, .F32, total, b.float32(0.5)))

        case 7:
            let place = b.op(.And, .I32, b.op(.BitCast, .I32, results[i]), b.integer(.I32, 0x0080_0000))
            let from  = b.op(.Add, .I64, w.memory, b.op(.ExtendU, .I64, b.op(.ShrU, .I32, place, b.integer(.I32, 21))))
            results[i] = b.op(.AddF, .F32, results[i], b.op(.Load, .F32, from))

        default:
            break
        }
    }

    for i in Lanes
    {
        b.copy(total, b.op(.AddF, .F32, b.op(.MulF, .F32, total, b.float32(0.5)), results[i]))
    }

    var hash = b.op(.ExtendU, .I64, b.op(.BitCast, .I32, b.op(.AddF, .F32, total, b.float32(0))))
    for i in 6_u64
    {
        hash = b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.Load, .I64, w.memory, imm: i * 8))
    }

    b.ret(hash)
    return module
}

// Writes one or two results for each of two lanes, which can read the same values and be variables.
private func buildPairs(seed: u64)->IrModule
{
    var module: IrModule
    var w = TreeWriter{b: IrWriter.start(ref module, "pairs", .I64, [.I64, .I64, .I64, .I64]), dice: IrDice{seed + 70_000}}
    let b = ref w.b
    w.memory = b.op(.SlotAddress, .I64, b.slot(64, 16))
    w.bytes  = b.op(.SlotAddress, .I64, b.slot(8))
    for i in 12_u32
    {
        let mixed = b.op(.ShrU, .I64, b.op(.Mul, .I64, i % 4, b.integer(.I64, 0x1E37_79B9_7F4A_7C15)), b.integer(.I64, i * 4))
        let small = b.op(.And, .I32, b.op(.Truncate, .I32, mixed), b.integer(.I32, 31))
        b.store(.F32, w.memory, b.op(.IntToFloatS, .F32, b.op(.Sub, .I32, small, b.integer(.I32, 13))), i * 4)
    }

    b.store(.I64, w.bytes, b.op(.Mul, .I64, 1, b.integer(.I64, 0x1E37_79B9_7F4A_7C15)))
    for i in 6
    {
        w.numbers[i] = b.op(.Load, .F32, w.memory, imm: i * 4 + 16)
        w.bits[i]    = b.op(.Load, .I8, w.bytes, imm: i)
    }

    let total = b.value(.F32)
    b.copy(total, b.float32(1))
    let isBoth     = w.dice.chance(70)
    let isVariable = w.dice.chance(50)
    let trouble    = w.dice.below(5)
    let depth      = 2 + w.dice.below(4)
    var results: [2] u32
    for i in 2
    {
        w.step = 0
        w.lane = cast(u32, i)
        var parts: [4] u32
        w.shared[0] = NoValue
        for k in 4
        {
            parts[k] = w.tree(1)
        }

        w.shared = parts

        let near = w.tree(depth)
        let far  = isBoth ? w.tree(depth) : near
        let kept = b.op(.Select, .F32, near, isBoth ? far : total, b.op(.LeF, .F32, near, far))
        results[i] = isVariable ? b.value(.F32) : kept
        if isVariable
        {
            b.copy(results[i], kept)
        }

        switch trouble
        {
        case 0:  b.store(.F32, w.memory, w.dice.chance(50) ? kept : total, w.dice.below(8) * 4)
        case 1:  b.copy(results[i], b.op(.AddF, .F32, results[i], total))
        case 2:  b.copy(total, b.op(.MulF, .F32, total, b.float32(0.5)))
        case 3:  w.numbers[w.dice.below(6)] = w.dice.chance(50) ? near : far
        default: break
        }
    }

    // An exchange, as when the nearest box is first.
    let yes  = b.addBlock()
    let done = b.addBlock()
    b.branch(b.op(.LtF, .F32, results[1], results[0]), yes, done)
    b.begin(yes)
    if isVariable
    {
        let old = b.value(.F32)
        b.copy(old, results[0])
        b.copy(results[0], results[1])
        b.copy(results[1], old)
    }

    b.copy(total, b.op(.AddF, .F32, total, b.float32(2)))
    b.jump(done)
    b.begin(done)
    for value in results
    {
        b.copy(total, b.op(.AddF, .F32, b.op(.MulF, .F32, total, b.float32(0.5)), value))
    }

    var hash = b.op(.ExtendU, .I64, b.op(.BitCast, .I32, b.op(.AddF, .F32, total, b.float32(0))))
    for i in 6_u64
    {
        hash = b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.Load, .I64, w.memory, imm: i * 8))
    }

    b.ret(hash)
    return module
}

#test
{
    let seeds = seedCount(1500)
    var packed: [2] u64
    for seed in seeds * 2
    {
        let source = seed % 2 ? buildPairs(seed / 2) : buildLanes(seed / 2)
        let place  = Format.toString("seed %", seed)
        let check  = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        var module = source
        if packLanes(ref module)
        {
            packed[seed % 2] += 1
            let other = verifyModule(ref module)
            Swag.require(other.isValid(), Format.toString("% %", seed, other.message).toString())
            Swag.require(checkModule(ref module, ref source), place.toString())
        }

        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), place.toString())
    }

    Swag.require(packed[0] > seeds / 20 and packed[1] > seeds / 20, Format.toString("% %", packed[0], packed[1]).toString())
}

// Writes `if bits & 1 << place { x = one } else { x = other }`, in the ways a source can.
private func buildSign(dice: *IrDice, isChanged: *bool)->IrModule
{
    const Bytes: [4] IrType = [.I8, .I16, .I32, .I64]
    let type  = dice.chance(50) ? IrType.F32 : .F64
    let from  = dice.pick(Bytes)
    var module: IrModule
    var b     = IrWriter.start(ref module, "sign", .I64, [.I64, .I64, .I64, .I64])
    let small = b.op(.And, .I32, b.op(.Truncate, .I32, 0), b.integer(.I32, 1023))
    let y     = b.op(.IntToFloatS, type, b.op(.Sub, .I32, small, b.integer(.I32, 500)))
    let bits  = from == .I64 ? 1_u32 : b.op(.Truncate, from, 1)
    let place = dice.below(cast(u64, sizeOf(from)) * 8)
    let part  = b.op(.And, from, bits, b.integer(from, 1_s64 << place))
    let test  = dice.chance(60) ? b.op(.Ne, from, part, b.integer(from, 0)) : b.op(.Eq, from, part, b.integer(from, 0))
    let x     = b.value(type)

    // The number is `y`, twice `y` or another product, and one side gives its opposite.
    let kind  = dice.below(4)
    let isBad = dice.chance(20)
    let isOne = kind == 3
    let yes   = b.addBlock()
    let no    = isOne ? NoValue : b.addBlock()
    let done  = b.addBlock()
    if isOne
    {
        b.copy(x, y)
    }

    let isTurned = dice.chance(50)
    b.branch(test, isOne or not isTurned ? yes : no, isOne ? done : isTurned ? yes : no)
    b.begin(yes)
    switch kind
    {
    case 0:  b.emit({op: .NegF, type: type, dst: x, a: y})
    case 3:  b.emit({op: .NegF, type: type, dst: x, a: x})
    default: b.emit({op: .MulF, type: type, dst: x, a: y, b: type == .F64 ? b.float(isBad ? -3 : -2) : b.float32(isBad ? -3 : -2)})
    }

    b.jump(done)
    if not isOne
    {
        b.begin(no)
        switch kind
        {
        case 0:  b.copy(x, y)
        case 1:  b.emit({op: .AddF, type: type, dst: x, a: y, b: y})
        default: b.emit({op: .MulF, type: type, dst: x, a: y, b: type == .F64 ? b.float(2) : b.float32(2)})
        }

        b.jump(done)
    }

    b.begin(done)
    let same = type == .F64 ? b.op(.BitCast, .I64, x) : b.op(.ExtendU, .I64, b.op(.BitCast, .I32, x))
    b.ret(b.op(.Add, .I64, same, 2))
    deref isChanged = place < sizeOf(type) * 8 and not (isBad and (kind == 1 or kind == 2))
    return module
}

#test
{
    var dice = IrDice{5}
    for seed in seedCount(400)
    {
        var isChanged: bool
        let source = buildSign(ref dice, ref isChanged)
        let place  = Format.toString("seed %", seed)
        let check  = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        var module = source
        var graph: FlowGraph
        graph.build(ref module.functions[0])
        var flipper: SignFlipper
        Swag.require(flipper.run(ref module.functions[0], ref graph) == isChanged, place.toString())
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), place.toString())
        Swag.require(not isChanged or module.functions[0].blocks.count == 1, place.toString())
    }
}

// Writes `for i in 40 { x[i] = bits[i] & mask != 0 ? -x[i] : x[i] }`.
private func buildSigns(place: u32)->IrModule
{
    var module: IrModule
    var b       = IrWriter.start(ref module, "signs", .I64, [.I64, .I64, .I64, .I64])
    let numbers = b.op(.SlotAddress, .I64, b.slot(320))
    let bits    = b.op(.SlotAddress, .I64, b.slot(320))
    let index   = b.value(.I64)
    let total   = b.value(.I64)
    let one     = b.integer(.I64, 1)
    b.copy(index, b.integer(.I64, 0))
    b.copy(total, b.integer(.I64, 0))
    let fill  = b.addBlock()
    let ready = b.addBlock()
    let loop  = b.addBlock()
    let yes   = b.addBlock()
    let next  = b.addBlock()
    let sums  = b.addBlock()
    let add   = b.addBlock()
    let done  = b.addBlock()
    b.jump(fill)
    b.begin(fill)
    let far = b.op(.Mul, .I64, index, b.integer(.I64, 8))
    let mix = b.op(.Mul, .I64, b.op(.Add, .I64, index, 0), b.integer(.I64, 0x1E37_79B9_7F4A_7C15))
    b.store(.I64, b.op(.Add, .I64, numbers, far), b.op(.And, .I64, mix, b.integer(.I64, 0x3FFF_FFFF_3FFF_FFFF)))
    b.store(.I64, b.op(.Add, .I64, bits, far), b.op(.Xor, .I64, mix, 1))
    b.copy(index, b.op(.Add, .I64, index, one))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 40)), fill, ready)

    b.begin(ready)
    b.copy(index, b.integer(.I64, 0))
    b.jump(loop)
    b.begin(loop)
    let step = b.op(.Mul, .I64, index, b.integer(.I64, 4))
    let from = b.op(.Add, .I64, numbers, step)
    let x    = b.value(.F32)
    b.copy(x, b.op(.AddF, .F32, b.op(.Load, .F32, from), b.float32(1)))
    let part = b.op(.And, .I32, b.op(.Load, .I32, b.op(.Add, .I64, bits, step)), b.integer(.I32, 1_s64 << place))
    b.branch(b.op(.Ne, .I32, part, b.integer(.I32, 0)), yes, next)
    b.begin(yes)
    b.emit({op: .NegF, type: .F32, dst: x, a: x})
    b.jump(next)
    b.begin(next)
    b.store(.F32, from, b.op(.AddF, .F32, x, b.float32(3)))
    b.copy(index, b.op(.Add, .I64, index, one))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 80)), loop, sums)

    b.begin(sums)
    b.copy(index, b.integer(.I64, 0))
    b.jump(add)
    b.begin(add)
    let word = b.op(.Load, .I64, b.op(.Add, .I64, numbers, b.op(.Mul, .I64, index, b.integer(.I64, 8))))
    b.copy(total, b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 31)), word))
    b.copy(index, b.op(.Add, .I64, index, one))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 40)), add, done)
    b.begin(done)
    b.ret(total)
    return module
}

// Vectors change the signs of a loop.
#test
{
    for place in [0_u32, 5, 31]
    {
        let source = buildSigns(place)
        let check  = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        var module = source
        optimizeModule(ref module, .Full)
        var body: X64.Body
        body.build(ref module, 0)
        var hasFloats = false
        for ref op in body.vectorOps
        {
            hasFloats = hasFloats or op.type == .F32
        }

        Swag.require(hasFloats, Format.toString("%", place).toString())
        Swag.require(checkModule(ref module, ref source), Format.toString("%", place).toString())
    }
}

// Writes where a ray enters each of two boxes, or a far number when it misses it, and returns the nearest place.
private func buildBoxes()->IrModule
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "boxes", .I64, [.I64, .I64, .I64, .I64])
    let boxes = b.op(.SlotAddress, .I64, b.slot(64, 16))
    for i in 12_u32
    {
        let small = b.op(.And, .I32, b.op(.Truncate, .I32, b.op(.ShrU, .I64, i % 4, b.integer(.I64, i * 3))), b.integer(.I32, 15))
        b.store(.F32, boxes, b.op(.IntToFloatS, .F32, small), i * 4)
    }

    var starts, factors: [3] u32
    for i in 3_u32
    {
        starts[i]  = b.op(.IntToFloatS, .F32, b.op(.Truncate, .I32, b.op(.And, .I64, i, b.integer(.I64, 7))))
        factors[i] = b.op(.AddF, .F32, starts[i], b.float32(0.5))
    }

    let limit = b.op(.MulF, .F32, starts[0], b.float32(40))
    let zero  = b.float32(0)
    let miss  = b.float32(1e30)
    var places: [2] u32
    for box in 2_u32
    {
        var near, far: [3] u32
        for axis in 3_u32
        {
            var sides: [2] u32
            for side in 2_u32
            {
                let from = b.op(.Load, .F32, boxes, imm: (box * 6 + side * 3 + axis) * 4)
                sides[side] = b.op(.MulF, .F32, b.op(.SubF, .F32, from, starts[axis]), factors[axis])
            }

            near[axis] = b.op(.Select, .F32, sides[0], sides[1], b.op(.LtF, .F32, sides[0], sides[1]))
            far[axis]  = b.op(.Select, .F32, sides[0], sides[1], b.op(.LtF, .F32, sides[1], sides[0]))
        }

        let nearXy = b.op(.Select, .F32, near[0], near[1], b.op(.LtF, .F32, near[1], near[0]))
        let nearZ  = b.op(.Select, .F32, near[2], zero, b.op(.LtF, .F32, zero, near[2]))
        let first  = b.op(.Select, .F32, nearXy, nearZ, b.op(.LtF, .F32, nearZ, nearXy))
        let farXy  = b.op(.Select, .F32, far[0], far[1], b.op(.LtF, .F32, far[0], far[1]))
        let farZ   = b.op(.Select, .F32, far[2], limit, b.op(.LtF, .F32, far[2], limit))
        let last   = b.op(.Select, .F32, farXy, farZ, b.op(.LtF, .F32, farXy, farZ))
        places[box] = b.op(.Select, .F32, first, miss, b.op(.LeF, .F32, first, last))
    }

    let best = b.op(.Select, .F32, places[1], places[0], b.op(.LtF, .F32, places[1], places[0]))
    b.ret(b.op(.ExtendU, .I64, b.op(.BitCast, .I32, best)))
    return module
}

// The vectors go up to the choices that end the longest tree that a program has: nothing is taken out of them before.
#test
{
    let source = buildBoxes()
    Swag.require(verifyModule(ref source).isValid(), verifyModule(ref source).message)
    var module = source
    Swag.require(packLanes(ref module))
    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
    var choices = 0_u32
    for ref inst in module.functions[0].code where inst.op == .Packed
    {
        choices += vectorOpOf(inst.detail) == .Select ? 1 : 0
    }

    Swag.require(choices == 1)
    Swag.require(checkModule(ref module, ref source))
    optimizeModule(ref module, .Full)
    Swag.require(checkModule(ref module, ref source))
}

// The first product belongs with its other lanes after the bounds test.
// A store between the first read and that test must keep the original order.
#test
{
    for writes in [false, true]
    {
        var source: IrModule
        var b     = IrWriter.start(ref source, "checked", .I64, [.I64, .I64, .I64, .I64])
        let data  = b.op(.SlotAddress, .I64, b.slot(16, 16))
        let scale = b.float32(0.5)
        for i in Lanes
        {
            b.store(.F32, data, b.float32(cast(f32, i + 1)), i * 4)
        }

        let first = b.addBlock()
        let rest  = b.addBlock()
        let stop  = b.addBlock()
        b.jump(first)
        b.begin(first)
        var products: [Lanes] u32
        for i in Lanes
        {
            var value = b.op(.Load, .F32, data, imm: i * 4)
            const ops: [5] IrOp = [.MulF, .AddF, .MulF, .AddF, .SubF]
            for op in ops
            {
                value = b.op(op, .F32, value, scale)
            }

            products[i] = value
            if i == 0
            {
                if writes
                {
                    b.store(.F32, data, scale)
                }

                b.branch(b.op(.LtU, .I64, 0, b.integer(.I64, 4)), rest, stop)
                b.begin(rest)
            }
        }

        var total = products[0]
        for i in 1 until Lanes
        {
            total = b.op(.AddF, .F32, total, products[i])
        }

        b.ret(b.op(.ExtendU, .I64, b.op(.BitCast, .I32, total)))
        b.begin(stop)
        b.emit(IrInst{op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Bounds)})
        Swag.require(verifyModule(ref source).isValid())
        var module = source
        discard packLanes(ref module)
        Swag.require(verifyModule(ref module).isValid())
        let function = ref module.functions[0]
        let block    = function.blocks[first]
        var hasProduct: bool
        for at in block.first until block.first + block.count
        {
            hasProduct = hasProduct or function.code[at].op == .MulF
        }

        Swag.require(hasProduct == writes)
        Swag.require(writes or countOf(ref module, 0, .Packed) != 0)
        Swag.require(checkModule(ref module, ref source))
    }
}

// A guard may precede the second read only if its last byte
// belongs to the array, even when the first guard fails.
private func packChannels(size: u64, start: s64)->bool
{
    var module: IrModule
    var b       = IrWriter.start(ref module, "channels", .I64, [.I64, .I64, .I64, .I64])
    let data    = b.op(.GlobalAddress, .I64, imm: 64)
    let counter = b.value(.I64)
    let one     = b.integer(.I64, 1)
    let limit   = b.integer(.I64, 32)
    let scale   = b.integer(.I64, 8)
    let gain    = b.float32(0.5)
    let zero    = b.float32(0)
    var states: [2] u32
    for i in 2
    {
        states[i] = b.value(.F32)
        b.copy(states[i], zero)
    }

    b.copy(counter, b.integer(.I64, start))
    let loop  = b.addBlock()
    let right = b.addBlock()
    let next  = b.addBlock()
    let done  = b.addBlock()
    let stop  = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let address = b.op(.Add, .I64, data, b.op(.Mul, .I64, counter, scale))
    for i in 2
    {
        if i
        {
            b.begin(right)
        }

        let sample = b.op(.Load, .F32, address, imm: i * 4)
        var x      = states[i]
        for _ in 12
        {
            x = b.op(.MulAddF, .F32, x, gain, sample)
        }

        b.copy(states[i], x)
        b.branch(b.op(.LtF, .F32, x, zero), stop, i ? next : right)
    }

    b.begin(next)
    let increment = b.op(.Add, .I64, counter, one)
    b.copy(counter, increment)
    b.branch(b.op(.LtS, .I64, increment, limit), loop, done)
    b.begin(done)
    b.ret(counter)
    b.begin(stop)
    b.trap(.Overflow)
    var graph: FlowGraph
    graph.build(ref module.functions[0])
    graph.findLoops()
    var packer: LanePacker
    let places = [KeptPlace{64, size}]
    return packer.run(ref module.functions[0], places, ref graph)
}

#test
{
    Swag.require(packChannels(256, 0))
    Swag.require(not packChannels(255, 0))
    Swag.require(not packChannels(256, -1))
}
