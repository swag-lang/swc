#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Lanes that start as consecutive integers and end in consecutive places.

private const Bytes = 160_u64

private const NumberTypes: [4] IrType = [.I8, .I16, .I32, .F32]

// The steps are not the same, so that two of them do not look like two lanes.
private const Sums: [5] IrOp = [.AddF, .SubF, .AddF, .AddF, .DivF]

// Reads two or four numbers, does the same work on each and writes them.
private func buildEnds(seed: u64)->IrModule
{
    var module: IrModule
    var b    = IrWriter.start(ref module, "ends", .I64, [.I64, .I64, .I64, .I64])
    var dice = IrDice{seed}
    var areas:  [3] u32
    for ref area, i in areas
    {
        let start = b.op(.SlotAddress, .I64, b.slot(Bytes, 16))
        deref area = start
        for k in Bytes / 8
        {
            let mixed = b.op(.Mul, .I64, b.op(.Add, .I64, cast(u32, k % 4), b.integer(.I64, cast(s64, i * 91 + k + 1))), b.integer(.I64, 0x1E37_79B9_7F4A_7C15))
            b.store(.I64, start, b.op(.Xor, .I64, mixed, b.op(.ShrU, .I64, mixed, b.integer(.I64, 31))), k * 8)
        }
    }

    // The same memory is read and written at times, or something else changes it in between.
    let from     = areas[0]
    let into     = areas[dice.chance(75) ? 1_u32 : 0]
    let width    = dice.chance(50) ? 4_u32 : 2
    let input    = dice.pick(NumberTypes)
    let output   = dice.pick(NumberTypes)
    let isSigned = dice.chance(50)
    let isApart  = dice.chance(50)     // Each lane writes its result before the next one starts
    let isDirect = dice.chance(30)     // The conversion extends the integer itself
    let isForced = dice.chance(15)     // A signed integer becomes a float as if it had no sign
    let odd      = dice.chance(25) ? dice.below(width) : 9     // This lane reads elsewhere, or with the other sign
    let isShift  = dice.chance(50)
    let trouble  = dice.chance(40) ? dice.below(width) : 9
    let scale    = dice.pick([0.25_f32, 3, 100000, 1e9])
    var factors, terms: [5] u32
    for i in 5
    {
        factors[i] = b.float32(i == 2 ? scale : 0.5)
        terms[i]   = b.float32(cast(f32, i) - 1.5)
    }

    let index  = b.value(.I64)
    let moving = dice.chance(20) ? dice.below(width) : 9     // The index changes after this lane

    // An address that comes from the memory makes the block worth a look.
    let kept = b.op(.SlotAddress, .I64, b.slot(8))
    b.store(.I64, kept, b.op(.And, .I64, 0, b.integer(.I64, 3)))
    b.copy(index, b.op(.And, .I64, b.op(.Load, .I64, kept), b.integer(.I64, 3)))
    let work = b.addBlock()
    b.jump(work)
    b.begin(work)
    let again = b.op(.Load, .I64, kept)
    b.store(.I8, b.op(.Add, .I64, areas[2], again), b.op(.Load, .I8, b.op(.Add, .I64, areas[2], again), imm: 9), 3)

    var results: [4] u32
    var waiting: [4] u32
    var starts:  [2] u32 = [from, into]
    for lane in width
    {
        // The place of a lane is written in several ways.
        var places: [2] u32
        for ref place, i in places
        {
            let type  = i ? output : input
            let size  = cast(s64, sizeOf(type))
            let first = b.op(.Mul, .I64, index, b.integer(.I64, cast(s64, width)))
            deref place = dice.chance(50) ? b.op(.Mul, .I64, b.op(.Add, .I64, first, b.integer(.I64, cast(s64, lane))), b.integer(.I64, size))
                          : b.op(.Add, .I64, b.op(.Mul, .I64, first, b.integer(.I64, size)), b.integer(.I64, size * lane))
            deref place = b.op(.Add, .I64, starts[i], deref place)
        }

        let isOdd   = lane == odd
        let hasSign = isSigned != (isOdd and not isShift)
        var x       = b.op(.Load, input, places[0], imm: isOdd and isShift ? 16_u32 : 0)
        if input != .F32
        {
            let isWhole = isDirect or input == .I32
            let whole   = isWhole ? x : b.op(hasSign ? IrOp.ExtendS : .ExtendU, .I32, x)
            x = b.op((hasSign or not isWhole or input == .I32) and not isForced ? IrOp.IntToFloatS : .IntToFloatU, .F32, whole)
        }
        else
        {
            // Any bits can be there.
            x = b.op(.IntToFloatS, .F32, b.op(.And, .I32, b.op(.BitCast, .I32, x), b.integer(.I32, 0xFFFF)))
        }

        for i in 5
        {
            x = b.op(Sums[i], .F32, b.op(.MulF, .F32, x, factors[i]), i == 3 ? x : terms[i])
        }

        if lane == trouble
        {
            let place = b.op(.Add, .I64, areas[dice.below(3)], b.op(.Mul, .I64, index, b.integer(.I64, dice.below(9))))
            if dice.chance(50)
            {
                b.store(.I8, place, b.integer(.I8, 77), dice.below(16))
            }
            else
            {
                b.store(.I32, areas[2], b.op(.Load, .I32, place, imm: dice.below(16)), dice.below(4) * 4)
            }
        }

        if lane == moving
        {
            b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
        }

        results[lane] = x
        if isApart or dice.chance(5)
        {
            write(ref b, output, x, places[1], dice.chance(50))
            results[lane] = NoValue
        }
        else
        {
            waiting[lane] = places[1]
        }
    }

    let turn = dice.below(width)
    for i in width
    {
        let lane = (i + turn) % width
        if results[lane] != NoValue
        {
            write(ref b, output, results[lane], waiting[lane], dice.chance(50))
        }
    }

    var hash = b.integer(.I64, 7)
    for area in areas
    {
        for k in Bytes / 8
        {
            hash = b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.Load, .I64, area, imm: k * 8))
        }
    }

    b.ret(hash)
    return module
}

// Writes number `x` as a `type`, through an integer of 32 bits or not.
private func write(b: *IrWriter, type: IrType, x, place: u32, isDirect: bool)
{
    if type == .F32
    {
        b.store(.F32, place, x)
    }
    else if isDirect
    {
        b.store(type, place, b.op(.FloatToIntS, type, x))
    }
    else
    {
        let whole = b.op(.FloatToIntS, .I32, x)
        b.store(type, place, type == .I32 ? whole : b.op(.Truncate, type, whole))
    }
}

// Tells whether a store writes four lanes: a whole vector, or 8 bytes of one.
private func hasWideStore(module: *const IrModule)->bool
{
    for ref inst in module.functions[0].code
    {
        if inst.op == .Store and inst.type == .V128 or inst.op == .Packed and inst.type == .I64 and vectorOpOf(inst.detail) == .Extract
        {
            return true
        }
    }

    return false
}

private func countVectors(module: *const IrModule, op: IrVector)->u64
{
    var count = 0_u64
    for ref inst in module.functions[0].code where inst.op == .Packed and vectorOpOf(inst.detail) == op
    {
        count += 1
    }

    return count
}

#test
{
    let seeds = seedCount(1500)
    var read, written, wide, alone: u64
    for seed in seeds
    {
        let source = buildEnds(seed)
        let place  = Format.toString("seed %", seed)
        let check  = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        var module   = source
        let function = ref module.functions[0]
        var graph: FlowGraph
        graph.build(function)
        graph.findLoops()
        var packer: LanePacker
        var storer: LaneStorer
        let isPacked = packer.run(function, [], ref graph)
        let isStored = storer.run(function, [])
        if isPacked or isStored
        {
            let other = verifyModule(ref module)
            Swag.require(other.isValid(), Format.toString("% %", seed, other.message).toString())
            Swag.require(checkModule(ref module, ref source), place.toString())
        }

        read    += countVectors(ref module, .IntToFloat) ? 1 : 0
        written += isStored ? 1 : 0
        wide    += isStored and hasWideStore(ref module) ? 1 : 0
        alone   += isPacked and not isStored ? 1 : 0
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), place.toString())
    }

    let place = Format.toString("% read, % written, % wide, % not, of %", read, written, wide, alone, seeds)
    Swag.require(read > seeds / 5 and written > seeds / 8 and wide > seeds / 30 and alone > seeds / 20, place.toString())
}
