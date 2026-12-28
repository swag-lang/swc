#global private
#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

using Core

// Blocks that mix the columns of a table, then its diagonals, as ciphers do.

private const Lanes   = 4
private const MaxRows = 5

private struct MixWriter
{
    b:       IrWriter
    dice:    IrDice
    fixed:   [3] u32      // Numbers that do not change in the block
    counts:  [32] u32     // Constant numbers of bits
    words:   [MaxRows][Lanes] u32
    rows:    u32
    trouble: u32     // What prevents the vectors, or zero
}

impl MixWriter
{
    mtd turnBits(value, bits: u32)->u32
    {
        let left  = .b.op(.Shl, .I32, value, .counts[bits])
        let right = .b.op(.ShrU, .I32, value, .counts[32 - bits])
        return .dice.chance(50) ? .b.op(.Or, .I32, left, right) : .b.op(.Or, .I32, right, left)
    }

    // Changes a row with another one, whose lanes come `turn` further.
    mtd mix(target, source, turn: u32)
    {
        let kind    = .dice.below(12)
        let bits    = .dice.pick([1_u32, 7, 8, 12, 16, 24, 31])
        let shorter = .dice.chance(50) ? bits : .dice.pick([1_u32, 7, 8, 16, 24])
        let from    = .dice.below(3)       // Where the low bits come from
        let isBoth  = .dice.chance(20)     // Both shifts go left
        let fixed   = .fixed[.dice.below(3)]
        let odd     = .trouble == 1 and .dice.chance(20) ? .dice.below(Lanes) : Lanes
        let first   = .dice.below(Lanes)
        let olds    = .words[target]
        let others  = .words[source]
        for i in Lanes
        {
            // The lanes come in any order.
            let lane  = (first + i) % Lanes
            let a     = olds[lane]
            let other = others[(lane + turn) % Lanes]
            let low   = from == 0 ? other : from == 1 ? a : others[(lane + turn + 1) % Lanes]
            var next: u32
            switch kind
            {
            case 0, 1:
                next = .dice.chance(50) ? .b.op(.Add, .I32, a, other) : .b.op(.Add, .I32, other, a)

            case 2:
                next = .b.op(.Xor, .I32, a, other)

            case 3:
                next = .b.op(.Sub, .I32, a, other)

            case 4:
                next = .turnBits(.b.op(.Xor, .I32, a, other), bits)

            case 5:
                next = .turnBits(other, bits)

            case 6:
                next = .b.op(.Add, .I32, a, .b.op(.And, .I32, other, fixed))

            case 7:
                next = .b.op(.Sub, .I32, fixed, .b.op(.Or, .I32, a, other))

            case 8:
                next = .b.op(.Xor, .I32, .b.op(.ShrS, .I32, a, .counts[bits]), other)

            case 9:
                next = .b.op(.Or, .I32, .b.op(.Shl, .I32, other, .counts[bits]), .b.op(isBoth ? .Shl : .ShrU, .I32, low, .counts[32 - shorter]))

            case 10:

                // The same shift is in the turn and next to it.
                let left = .b.op(.Shl, .I32, other, .counts[bits])
                next = .b.op(.Add, .I32, .b.op(.Or, .I32, left, .b.op(.ShrU, .I32, other, .counts[32 - bits])), left)

            default:
                next = .b.op(.Add, .I32, .b.op(.Mul, .I32, a, fixed), .b.op(.Shl, .I32, other, .counts[bits]))
            }

            if lane == odd
            {
                next = .b.op(.Xor, .I32, next, .fixed[1])
            }

            .words[target][lane] = next
        }
    }
}

private struct MixedModule
{
    module:  IrModule
    trouble: u32
}

private func buildMix(seed: u64)->MixedModule
{
    const Turns = 5

    var module: IrModule
    var w = MixWriter{b: IrWriter.start(ref module, "mix", .I64, [.I64, .I64, .I64, .I64]), dice: IrDice{seed}}
    let b = ref w.b
    w.rows    = 2 + w.dice.below(MaxRows - 1)
    w.trouble = w.dice.chance(40) ? 1 + w.dice.below(9) : 0
    let isLoop = w.dice.chance(70)
    let count  = w.rows * Lanes
    let table  = b.op(.SlotAddress, .I64, b.slot(count * 4 + 96, 16))
    for i in count + 24
    {
        let mixed = b.op(.Mul, .I64, b.op(.Add, .I64, i % 4, b.integer(.I64, i + 1)), b.integer(.I64, 0x1E37_79B9_7F4A_7C15))
        b.store(.I32, table, b.op(.Truncate, .I32, b.op(.ShrU, .I64, mixed, b.integer(.I64, i % 30))), i * 4)
    }

    for i in 3
    {
        w.fixed[i] = i == 2 ? b.integer(.I32, 0x5BD1_E995) : b.op(.Truncate, .I32, i)
    }

    for i in 1_u32 until 32
    {
        w.counts[i] = b.integer(.I32, i)
    }

    if w.trouble == 2
    {
        w.counts[7] = b.op(.And, .I32, w.fixed[0], b.integer(.I32, 31))
    }

    let index = b.value(.I64)
    let extra = b.value(.I32)
    b.copy(index, b.integer(.I64, 0))
    b.copy(extra, w.fixed[1])
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let start = w.dice.below(4) * 4_u64
    if w.trouble == 3
    {
        // One lane reads what the previous turn computed.
        w.fixed[0] = extra
    }
    else if w.trouble == 9
    {
        w.fixed[0] = b.op(.Mul, .I32, extra, w.fixed[1])
    }

    for i in count
    {
        w.words[i / Lanes][i % Lanes] = b.op(.Load, .I32, table, imm: start + i * 4)
    }

    if w.trouble == 4
    {
        // Four words are read again, at places that are not between two of them.
        let isMixed = w.dice.chance(50)
        for lane in cast(u64, Lanes)
        {
            let value = b.op(.Load, .I32, table, imm: start + lane * 4 + 6)
            if isMixed
            {
                w.words[0][lane] = value
            }
            else
            {
                b.copy(extra, b.op(.Add, .I32, extra, value))
            }
        }
    }

    for _ in 14 + w.dice.below(20)
    {
        let target = w.dice.below(w.rows)
        w.mix(target, (target + 1 + w.dice.below(w.rows - 1)) % w.rows, w.dice.chance(40) ? w.dice.below(Lanes) : 0)
    }

    for row in w.rows
    {
        let turn = w.dice.chance(30) ? w.dice.below(Lanes) : 0
        let into = w.trouble == 5 ? w.dice.below(Lanes) : 0
        for lane in Lanes
        {
            b.store(.I32, table, w.words[row][(lane + turn) % Lanes], start + row * 16 + cast(u64, (lane ^ into) % Lanes) * 4)
        }

        if w.trouble == 6 and row == 0
        {
            // A place that only the row before has written, or a part of it.
            let part = w.dice.pick([0_u64, 0, 4, 6])
            for lane in cast(u64, Lanes)
            {
                b.store(.I32, table, w.words[0][lane], start + count * 4 + lane * 4)
            }

            for lane in cast(u64, Lanes)
            {
                w.words[1][lane] = b.op(.Load, .I32, table, imm: start + count * 4 + part + lane * 4)
            }
        }
    }

    if w.trouble == 7
    {
        // The same row, twice.
        for lane in cast(u64, Lanes)
        {
            b.store(.I32, table, w.words[1][lane], start + lane * 4)
        }
    }

    b.copy(extra, w.trouble == 8 ? w.words[0][3] : b.op(.Add, .I32, extra, w.fixed[2]))
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    if isLoop
    {
        b.branch(b.op(.LtU, .I64, index, b.integer(.I64, Turns)), loop, done)
    }
    else
    {
        b.jump(done)
    }

    // Another loop reads the first rows that have just been written, on wider vectors.
    b.begin(done)
    let copies = b.op(.SlotAddress, .I64, b.slot(64, 16))
    let last   = b.addBlock()
    let next   = b.addBlock()
    let place  = b.value(.I64)
    b.copy(place, b.integer(.I64, 0))
    b.jump(next)
    b.begin(next)
    let offset = b.op(.Mul, .I64, place, b.integer(.I64, 4))
    let word   = b.op(.Load, .I32, b.op(.Add, .I64, table, offset), imm: start)
    b.store(.I32, b.op(.Add, .I64, copies, offset), b.op(.Add, .I32, word, w.fixed[1]))
    b.copy(place, b.op(.Add, .I64, place, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, place, b.integer(.I64, 16)), next, last)
    b.begin(last)
    var hash = b.op(.ExtendU, .I64, extra)
    for i in count + 24
    {
        hash = b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.ExtendU, .I64, b.op(.Load, .I32, i < 16 ? copies : table, imm: i * 4)))
    }

    b.ret(hash)
    return MixedModule{module, w.trouble}
}

private func packRows(module: *IrModule)->bool
{
    var graph: FlowGraph
    graph.build(ref module.functions[0])
    graph.findLoops()
    var packer: RowPacker
    return packer.run(ref module.functions[0], ref graph)
}

#test
{
    let seeds = seedCount(600)
    var good, packed, hard, hardPacked: u64
    for seed in seeds
    {
        let mix    = buildMix(seed)
        let source = ref mix.module
        let place  = Format.toString("seed %, trouble %", seed, mix.trouble)
        let check  = verifyModule(source)
        Swag.require(check.isValid(), check.message.toString())
        var module   = deref source
        let isPacked = packRows(ref module)
        if isPacked
        {
            let other = verifyModule(ref module)
            Swag.require(other.isValid(), Format.toString("% %", seed, other.message).toString())
            Swag.require(checkModule(ref module, source), place.toString())
        }

        if mix.trouble
        {
            hard       += 1
            hardPacked += isPacked ? 1 : 0
        }
        else
        {
            good   += 1
            packed += isPacked ? 1 : 0
        }

        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, source), place.toString())
    }

    Swag.require(packed > good / 2 and hardPacked < hard / 2, Format.toString("% of %, % of %", packed, good, hardPacked, hard).toString())
}
