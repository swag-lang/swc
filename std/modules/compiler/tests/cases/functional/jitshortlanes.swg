#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

// Loops that write about eight elements: one vector holds them, whatever the size of the elements in memory.

const Area = 832_u32     // Bytes that a function works on

struct LaneWriter
{
    b:     IrWriter
    dice:  *IrDice
    area:  u32
    index: u32
    near:  bool     // The loop can read what it writes
}

impl LaneWriter
{
    // Reads an element that changes at each turn, or not, extended to 32 bits.
    mtd read(isFixed: bool)->u32
    {
        const Lanes: [4] IrType = [.I8, .I16, .I32, .I32]

        let b     = ref .b
        let lane  = .dice.pick(Lanes)
        let size  = sizeOf(lane)
        let step  = .dice.chance(95) ? size : size * 2
        let place = .near ? .dice.below(96) : 128 + .dice.below(48) * 4
        let from  = isFixed ? .area : b.op(.Add, .I64, .area, b.op(.Mul, .I64, .index, b.integer(.I64, step)))
        let bits  = b.op(.Load, lane, from, imm: place)
        return lane == .I32 ? bits : b.op(.dice.chance(50) ? .ExtendU : .ExtendS, .I32, bits)
    }

    mtd write()
    {
        const Stored: [4] IrType = [.I8, .I8, .I16, .I32]

        let b = ref .b
        for i in Area / 8
        {
            let mix = b.op(.Mul, .I64, b.op(.Add, .I64, i % 4, b.integer(.I64, i)), b.integer(.I64, 0x1E37_79B9_7F4A_7C15))
            b.store(.I64, .area, mix, i * 8)
        }

        b.copy(.index, b.integer(.I64, 0))
        let loop  = b.addBlock()
        let turn  = b.addBlock()
        let next  = b.addBlock()
        let sums  = b.addBlock()
        let done  = b.addBlock()
        let sum   = b.value(.I32)
        let small = .dice.chance(50) ? IrType.I8 : .I32
        let total = b.value(small)
        b.copy(total, b.op(.Truncate, small, 1))
        let turns = .dice.chance(70) ? 8_u32 : 6 + .dice.below(58)
        b.jump(loop)
        b.begin(loop)
        b.copy(sum, .dice.chance(50) ? b.integer(.I32, .dice.below(9999)) : .read(false))
        if .dice.chance(40)
        {
            // A loop inside, whose turns are constant.
            let inner = b.value(.I64)
            b.copy(inner, b.integer(.I64, 0))
            b.jump(turn)
            b.begin(turn)
            let far   = b.op(.Add, .I64, .area, b.op(.Mul, .I64, inner, b.integer(.I64, 32)))
            let table = b.op(.Load, .I32, b.op(.Add, .I64, far, b.op(.Mul, .I64, .index, b.integer(.I64, 4))), imm: 128)
            let fixed = b.op(.Load, .I32, b.op(.Add, .I64, .area, b.op(.Mul, .I64, inner, b.integer(.I64, 4))), imm: 448)
            b.copy(sum, b.op(.Add, .I32, sum, b.op(.Mul, .I32, table, fixed)))
            b.copy(inner, b.op(.Add, .I64, inner, b.integer(.I64, 1)))
            b.branch(b.op(.LtU, .I64, inner, b.integer(.I64, 2 + .dice.below(7))), turn, next)
        }
        else
        {
            b.jump(next)
            b.begin(turn)
            b.jump(next)
        }

        b.begin(next)
        for _ in 1 + .dice.below(4)
        {
            let right = .dice.chance(75) ? .read(.dice.chance(40)) : b.integer(.I32, 1 + .dice.below(300))
            let left  = .read(false)
            let part  = b.op(.Mul, .I32, left, right)
            b.copy(sum, b.op(.dice.pick([IrOp.Add, .Sub, .Xor]), .I32, sum, part))
        }

        if .dice.chance(20)
        {
            let part  = .read(.dice.chance(60))
            let grown = b.op(.Add, small, total, small == .I32 ? part : b.op(.Truncate, small, part))
            if .dice.chance(50)
            {
                // The condition can be on elements of another size.
                let from = b.op(.Load, .I8, b.op(.Add, .I64, .area, .index), imm: 160 + .dice.below(64))
                let test = .dice.chance(50) ? b.op(.LtS, .I32, .read(false), .read(true)) : b.op(.Ne, .I8, from, b.integer(.I8, .dice.below(3)))
                b.copy(total, b.op(.Select, small, grown, total, test))
            }
            else
            {
                b.copy(total, grown)
            }
        }

        let lane = .dice.pick(Stored)
        if .dice.chance(60)
        {
            // Keeps the number in the range of the elements.
            b.copy(sum, b.op(.ShrS, .I32, sum, b.integer(.I32, .dice.below(20))))
            let most = b.integer(.I32, lane == .I8 ? 255 : 9999)
            let zero = b.integer(.I32, 0)
            b.copy(sum, b.op(.Select, .I32, zero, sum, b.op(.LtS, .I32, sum, zero)))
            b.copy(sum, b.op(.Select, .I32, most, sum, b.op(.LtS, .I32, most, sum)))
        }

        let into = b.op(.Add, .I64, .area, b.op(.Mul, .I64, .index, b.integer(.I64, sizeOf(lane))))
        b.store(lane, into, lane == .I32 ? sum : b.op(.Truncate, lane, sum), 32 + .dice.below(24))
        b.copy(.index, b.op(.Add, .I64, .index, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, .index, b.integer(.I64, turns)), loop, sums)
        b.begin(sums)
        var all = b.op(.ExtendU, .I64, total)
        for i in 20_u32
        {
            all = b.op(.Add, .I64, b.op(.Mul, .I64, all, b.integer(.I64, 31)), b.op(.Load, .I64, .area, imm: i * 8))
        }

        b.jump(done)
        b.begin(done)
        b.ret(all)
    }
}

private func buildLanes(dice: *IrDice)->IrModule
{
    var module: IrModule
    var b      = IrWriter.start(ref module, "lanes", .I64, [.I64, .I64, .I64, .I64])
    let area   = b.op(.SlotAddress, .I64, b.slot(Area))
    let index  = b.value(.I64)
    var writer = LaneWriter{b, dice, area, index, dice.chance(25)}
    writer.write()
    return module
}

#test
{
    var vectors: u32
    let seeds = seedCount(800)
    for seed in seeds
    {
        var dice   = IrDice{seed + 2400}
        let source = buildLanes(ref dice)
        let place  = Format.toString("seed %", seed)
        let check  = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        var module = source
        optimizeModule(ref module, .Full)
        var body: X64.Body
        body.build(ref module, 0)
        vectors += body.vectorLoops.count != 0 ? 1_u32 : 0
        Swag.require(checkModule(ref module, ref source), place.toString())
    }

    Swag.require(vectors > seeds * 2 / 5, Format.toString("% of %", vectors, seeds).toString())
}
