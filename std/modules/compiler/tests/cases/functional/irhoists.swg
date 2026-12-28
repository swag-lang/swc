#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes trees of branches whose sides start by the same work, or almost.
struct SideWriter
{
    dice:  IrDice
    b:     IrWriter
    place: u32     // Address of the first slot
    slots: [2] u32
    state: [5] u32
}

impl SideWriter
{
    // Writes the same instructions for the same `recipe`, but for a few of them.
    mtd writeWork(recipe: u32)
    {
        const Ops: [6] IrOp = [.Add, .Mul, .Xor, .ShrU, .Sub, .Or]
        let b    = ref .b
        var same = IrDice{recipe}
        var recent: Array!{u32}
        recent.add(.state[0])
        for _ in 3 + same.below(9)
        {
            let kind   = same.below(12)
            let into   = same.below(4)
            let from   = same.below(5)
            let offset = cast(u64, same.below(4)) * 8
            let one    = recent[recent.count - 1 - same.below(Math.min(recent.count, 4))]
            let imm    = 1 + same.below(30)
            var slot   = same.below(2)
            if .dice.chance(8)
            {
                // A side that does something else before.
                switch .dice.below(4)
                {
                case 0: b.store(.I64, .place, .state[.dice.below(4)], offset)
                case 1: b.copy(.state[into], b.op(.Add, .I64, .state[from], b.integer(.I64, 1)))
                case 2: continue
                case 3: slot = 1 - slot
                }
            }

            let place = b.op(.SlotAddress, .I64, .slots[slot])
            switch kind
            {
            case 0, 1, 2: recent.add(b.op(.Load, .I64, place, 0, offset))
            case 3:       recent.add(b.op(.ExtendU, .I64, b.op(.Load, .I32, place, 0, offset)))
            case 4:       b.copy(.state[into], one)
            case 5:       b.store(.I64, place, one, offset)
            case 6:       recent.add(.state[from])
            default:      recent.add(b.op(same.pick(Ops), .I64, one, same.chance(50) ? b.integer(.I64, imm) : .state[from]))
            }
        }

        b.copy(.state[same.below(4)], recent.back())
    }

    mtd writeTree(depth, recipe: u32)
    {
        let b = ref .b
        if depth == 0
        {
            if .dice.chance(50)
            {
                b.store(.I64, .place, .state[.dice.below(4)], .dice.below(4) * 8)
            }

            return
        }

        let yes  = b.addBlock()
        let no   = b.addBlock()
        let done = b.addBlock()
        let bit  = b.op(.And, .I64, b.op(.ShrU, .I64, .state[4], b.integer(.I64, .dice.below(5))), b.integer(.I64, 1))
        let test = b.op(.Eq, .I64, bit, b.integer(.I64, 0))
        if .dice.chance(25)
        {
            // A side that the other one goes to as well.
            if .dice.chance(50)
            {
                b.branch(test, yes, done)
            }
            else
            {
                b.branch(test, done, yes)
            }

            b.begin(yes)
            .writeWork(recipe)
            b.jump(done)
            b.begin(no)
            b.jump(done)
            b.begin(done)
            .writeWork(recipe)
            return
        }

        b.branch(test, yes, no)
        for block in [yes, no]
        {
            b.begin(block)
            if depth > 1 and block == no
            {
                .writeTree(depth - 1, recipe)
            }
            else
            {
                .writeWork(recipe)
            }

            .writeTree(0, recipe)
            b.jump(done)
        }

        b.begin(done)
    }

    mtd write()
    {
        let b = ref .b
        .slots = [b.slot(32), b.slot(32)]
        for slot, k in .slots
        {
            .place = b.op(.SlotAddress, .I64, slot)
            for i in 4
            {
                b.store(.I64, .place, k ? 3 - i : i, i * 8)
            }
        }

        for i in .state.count
        {
            .state[i] = b.value(.I64)
            b.copy(.state[i], b.op(.Mul, .I64, i & 3, b.integer(.I64, i * 0x1234_5677 + 3)))
        }

        for _ in 3
        {
            .writeTree(1 + .dice.below(3), .dice.below(1000))
        }

        var sum = b.integer(.I64, 7)
        for value in .state
        {
            sum = b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), value)
        }

        for i in 4
        {
            sum = b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), b.op(.Load, .I64, .place, 0, i * 8))
        }

        b.ret(sum)
    }
}

// The numbers stay the same wherever the work is.
#test
{
    let seeds   = seedCount(400)
    var changed = 0_u32
    for seed in seeds
    {
        var module: IrModule
        var writer = SideWriter{dice: IrDice{seed}, b: IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64]), place: 0, slots: [0, 0], state: [0, 0, 0, 0, 0]}
        writer.write()
        let source = module
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)

        var hoister: BranchHoister
        changed += hoister.run(ref module.functions[0]) ? 1 : 0
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        Swag.require(checkModule(ref module, ref source), Format.toString("seed %", seed).toString())
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), Format.toString("optimized seed %", seed).toString())
    }

    Swag.require(changed > seeds / 2, Format.toString("%", changed).toString())
}

func countLoads(function: *const IrFunction, block: u32)->u32
{
    let range = function.blocks[block]
    var count = 0_u32
    for ref inst in function.code[range.first until range.first + range.count]
    {
        count += inst.op == .Load ? 1 : 0
    }

    return count
}

// The three sides of two branches read one place before the first of them, unless one of them writes before.
#test
{
    for isWritten in [false, true]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "sides", .I64, [.I64, .I64])
        let place = b.op(.SlotAddress, .I64, b.slot(64))
        b.store(.I64, place, 1, 8)
        let sum   = b.value(.I64)
        let sides = [b.addBlock(), b.addBlock(), b.addBlock(), b.addBlock()]
        let done  = b.addBlock()
        b.branch(b.op(.LtU, .I64, 0, b.integer(.I64, 3)), sides[0], sides[1])
        b.begin(sides[1])
        b.branch(b.op(.LtU, .I64, 0, b.integer(.I64, 7)), sides[2], sides[3])
        for side, i in [sides[0], sides[2], sides[3]]
        {
            b.begin(side)
            if isWritten and i == 2
            {
                b.store(.I64, place, 0, 8)
            }

            let index = b.op(.And, .I64, b.op(.ShrU, .I64, 1, b.integer(.I64, 60)), b.integer(.I64, 0))
            let from  = b.op(.Add, .I64, place, index)
            b.copy(sum, b.op(.Add, .I64, b.op(.Load, .I64, from, 0, 8), b.integer(.I64, i)))
            b.jump(done)
        }

        b.begin(done)
        b.ret(sum)

        let source = module
        var hoister: BranchHoister
        Swag.require(hoister.run(ref module.functions[0]))
        Swag.require(checkModule(ref module, ref source))
        let function = ref module.functions[0]
        Swag.require(countLoads(function, 0) == (isWritten ? 0 : 1))
        Swag.require(countLoads(function, sides[0]) == (isWritten ? 1 : 0))
        Swag.require(countLoads(function, sides[3]) == (isWritten ? 1 : 0))
    }
}

// Once the sides read a place together, the numbers tell what it holds: a side that nothing reaches any more goes away.
#test
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "cleared", .I64, [.I64, .I64])
    let place = b.op(.SlotAddress, .I64, b.slot(64))
    b.emit({op: .MemZero, type: .Void, dst: NoValue, a: place, b: NoValue, imm: 64})
    let sum  = b.value(.I64)
    let done = b.addBlock()
    let one  = b.addBlock()
    let two  = b.addBlock()
    b.copy(sum, 1)
    b.branch(b.op(.LtU, .I64, 0, b.integer(.I64, 3)), one, two)
    for side in [one, two]
    {
        let full = b.addBlock()
        let rest = b.addBlock()
        b.begin(side)
        b.branch(b.op(.Ne, .I64, b.op(.Load, .I64, place, 0, 16), b.integer(.I64, 0)), full, rest)
        b.begin(full)
        let index = b.op(.Shl, .I64, b.op(.And, .I64, 1, b.integer(.I64, 7)), b.integer(.I64, 3))
        b.copy(sum, b.op(.Load, .I64, b.op(.Add, .I64, place, index)))
        b.jump(rest)
        b.begin(rest)
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.Load, .I64, place, 0, 24)))
        b.jump(done)
    }

    b.begin(done)
    b.ret(sum)
    let source = module
    optimizeModule(ref module, .Full)
    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
    Swag.require(checkModule(ref module, ref source))
}
