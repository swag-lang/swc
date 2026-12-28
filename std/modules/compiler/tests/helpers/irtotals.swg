#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes random loops that read arrays and keep totals: sums, counts, extrema, positions of extrema.
//
// The elements, the conditions and the totals have different types, and a condition can apply to part
// of what a total receives. Some loops also store what they compute. The totals come back as a hash.
struct IrTotalWriter
{
    dice:    IrDice
    builder: IrWriter
    hash:    u32
    counter: u32             // The number of the iteration, as an `I64`
    values:  Array!{u32}     // What the iteration computed from the arrays
    tests:   Array!{u32}     // Its conditions
}

private struct Total
{
    value:    u32
    position: u32
    type:     IrType
    isSearch: bool
}

private const ArrayBytes               = 1024_u32
private const MaxCount                 = 110_u32
private const Integers:     [4] IrType = [.I8, .I16, .I32, .I64]
private const Elements:     [8] IrType = [.I8, .I8, .I16, .I16, .I32, .I64, .F32, .F64]
private const MergeOps:     [8] IrOp   = [.Add, .Add, .Add, .Add, .Sub, .And, .Or, .Xor]
private const ValueOps:     [8] IrOp   = [.Add, .Sub, .Sub, .Mul, .And, .Or, .Xor, .ShrU]
private const IntegerTests: [6] IrOp   = [.LtS, .LeS, .LtU, .LeU, .Eq, .Ne]
private const FloatTests:   [4] IrOp   = [.LtF, .LeF, .EqF, .NeF]
private const Numbers:      [9] s64    = [0, 1, 2, 3, -1, 100, 255, -128, 40000]

func buildTotalModule(seed: u64)->IrModule
{
    var module: IrModule
    var writer = IrTotalWriter{dice: IrDice{seed}, builder: IrWriter{ref module, 0, 0}}
    writer.write(ref module)
    return module
}

// Returns whether the loops of `seed` do the same in the interpreter and as machine code, before
// and after the optimizer.
func checkTotals(seed: u64)->bool
{
    var module = buildTotalModule(seed)
    let source = module
    if not verifyModule(ref module).isValid() or not checkModule(ref module)
    {
        return false
    }

    optimizeModule(ref module, .Full)
    return verifyModule(ref module).isValid() and checkModule(ref module, ref source)
}

private impl IrTotalWriter
{
    mtd write(module: *IrModule)
    {
        .builder = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
        let b     = ref .builder
        let slots = [b.slot(ArrayBytes, 16), b.slot(ArrayBytes, 16), b.slot(ArrayBytes, 16)]
        let types = [.dice.pick(Elements), .dice.pick(Elements)]
        .hash = b.value(.I64)
        b.copy(.hash, b.integer(.I64, 7))
        .fill(slots[0], types[0])
        .fill(slots[1], types[1])
        .fill(slots[2], .I64)
        .writeLoop(slots, types)
        .hashArray(slots[2])
        b.ret(.hash)
    }

    mtd beginLoop()->[2] u32
    {
        let b    = ref .builder
        let loop = b.addBlock()
        let done = b.addBlock()
        .counter = b.value(.I64)
        b.copy(.counter, b.integer(.I64, 0))
        b.jump(loop)
        b.begin(loop)
        return [loop, done]
    }

    mtd endLoop(blocks: [2] u32, step, limit: u32)
    {
        let b = ref .builder
        b.copy(.counter, b.op(.Add, .I64, .counter, b.integer(.I64, step)))
        b.branch(b.op(.LtU, .I64, .counter, limit), blocks[0], blocks[1])
        b.begin(blocks[1])
    }

    mtd place(slot: u32, type: IrType)->u32
    {
        let b = ref .builder
        return b.op(.Add, .I64, b.op(.SlotAddress, .I64, slot), b.op(.Mul, .I64, .counter, b.integer(.I64, sizeOf(type))))
    }

    func sizeOf(type: IrType)->u32
    {
        switch type
        {
        case .I8:        return 1
        case .I16:       return 2
        case .I32, .F32: return 4
        default:         return 8
        }
    }

    // Fills an array with any numbers, or with a few distinct ones and the special floats.
    mtd fill(slot: u32, type: IrType)
    {
        let b     = ref .builder
        let state = b.value(.I64)
        let isAny = .dice.chance(40)
        b.copy(state, b.op(.Add, .I64, .dice.below(4), b.integer(.I64, .dice.below(1000))))
        let blocks = .beginLoop()
        let place  = b.op(.Add, .I64, b.op(.SlotAddress, .I64, slot), .counter)
        b.copy(state, b.op(.Add, .I64, b.op(.Mul, .I64, state, b.integer(.I64, 0x5851F42D4C957F2D)), b.integer(.I64, 0x14057B7EF767814F)))
        let bits = b.op(.Xor, .I64, state, b.op(.ShrU, .I64, state, b.integer(.I64, 31)))
        switch isAny ? IrType.I64 : type
        {
        case .F32:
            for k in 2_u32
            {
                let part  = b.op(.Truncate, .I32, b.op(.ShrU, .I64, bits, b.integer(.I64, k * 16)))
                let small = b.op(.Sub, .I32, b.op(.And, .I32, part, b.integer(.I32, 15)), b.integer(.I32, 7))
                let value = b.op(.MulF, .F32, b.op(.IntToFloatS, .F32, small), b.float32(-0.75))
                let isNan = b.op(.Eq, .I32, b.op(.And, .I32, part, b.integer(.I32, 0x3F0)), b.integer(.I32, 0))
                let nan   = b.op(.BitCast, .F32, b.integer(.I32, 0x7FC00000))
                b.store(.F32, place, b.op(.Select, .F32, nan, value, isNan), k * 4)
            }

        case .F64:
            let small = b.op(.Sub, .I64, b.op(.And, .I64, bits, b.integer(.I64, 15)), b.integer(.I64, 7))
            let value = b.op(.MulF, .F64, b.op(.IntToFloatS, .F64, small), b.float(-0.75))
            let isNan = b.op(.Eq, .I64, b.op(.And, .I64, bits, b.integer(.I64, 0x3F0)), b.integer(.I64, 0))
            let nan   = b.op(.BitCast, .F64, b.integer(.I64, 0x7FF8000000000000))
            b.store(.F64, place, b.op(.Select, .F64, nan, value, isNan))

        default:
            let few = b.op(.And, .I64, bits, b.integer(.I64, 0x0303_0303_0303_0303))
            b.store(.I64, place, isAny ? bits : .dice.chance(50) ? few : b.op(.Sub, .I64, few, b.integer(.I64, 0x0001_0001_0001_0001)))
        }

        .endLoop(blocks, 8, b.integer(.I64, ArrayBytes))
    }

    mtd hashArray(slot: u32)
    {
        let b      = ref .builder
        let blocks = .beginLoop()
        .mix(b.op(.Load, .I64, b.op(.Add, .I64, b.op(.SlotAddress, .I64, slot), .counter)))
        .endLoop(blocks, 8, b.integer(.I64, ArrayBytes))
    }

    mtd mix(value: u32)
    {
        let b     = ref .builder
        let type  = b.function().values[value]
        let whole = type == .F32 ? b.op(.BitCast, .I32, value) : value
        let wide  = type == .I64 ? value : type == .F64 ? b.op(.BitCast, .I64, value) : b.op(.ExtendU, .I64, whole)
        let mixed = b.op(.Mul, .I64, b.op(.Xor, .I64, .hash, wide), b.integer(.I64, 0x100000001B3))
        b.copy(.hash, b.op(.Xor, .I64, mixed, b.op(.ShrU, .I64, mixed, b.integer(.I64, 29))))
    }

    // Returns a number that does not change in the loop.
    mtd fixed(type: IrType)->u32
    {
        let b = ref .builder
        switch type
        {
        case .F32: return b.float32(.dice.chance(5) ? Swag.F32.Inf : cast(f32, .dice.below(5)) - 2)
        case .F64: return b.float(.dice.chance(5) ? Swag.F64.Inf : cast(f64, .dice.below(5)) - 2)
        default:   break
        }

        if .dice.chance(80)
        {
            return b.integer(type, .dice.pick(Numbers))
        }

        return type == .I64 ? .dice.below(4) : b.op(.Truncate, type, .dice.below(4))
    }

    // Brings integer `value` to integer type `type`.
    mtd convert(value: u32, type: IrType)->u32
    {
        let b    = ref .builder
        let from = b.function().values[value]
        if from == type
        {
            return value
        }

        return b.op(sizeOf(from) > sizeOf(type) ? .Truncate : .dice.chance(50) ? .ExtendS : .ExtendU, type, value)
    }

    // Returns something the iteration computed, or a fixed number, as an integer of type `type`.
    mtd integer(type: IrType)->u32
    {
        for _ in 4
        {
            let value = .dice.pick(.values.toSlice())
            let from  = .builder.function().values[value]
            if from != .F32 and from != .F64
            {
                return .convert(value, type)
            }
        }

        return .fixed(type)
    }

    // Adds a value or a condition to what the iteration computed.
    mtd addStep()
    {
        let b     = ref .builder
        let value = .dice.pick(.values.toSlice())
        let type  = b.function().values[value]
        if type == .F32 or type == .F64
        {
            .tests.add(b.op(.dice.pick(FloatTests), type, value, .fixed(type)))
            return
        }

        switch .dice.below(8)
        {
        case 0, 1, 2:
            let other   = .dice.chance(60) ? .fixed(type) : .integer(type)
            let isFirst = .dice.chance(70)
            .tests.add(b.op(.dice.pick(IntegerTests), type, isFirst ? value : other, isFirst ? other : value))

        case 3:
            if .tests.count
            {
                let a = .dice.pick(.tests.toSlice())
                let x = .dice.pick(.tests.toSlice())
                switch .dice.below(4)
                {
                case 0:  .tests.add(b.op(.And, .I8, a, x))
                case 1:  .tests.add(b.op(.Or, .I8, a, x))
                case 2:  .tests.add(b.op(.Xor, .I8, a, b.integer(.I8, 1)))
                default: .tests.add(b.op(.Eq, .I8, a, .dice.chance(50) ? x : b.integer(.I8, 0)))
                }
            }

        case 4:

            // A distance between two values.
            let wide  = .dice.pick(Integers)
            let apart = b.op(.Sub, wide, .integer(wide), .integer(wide))
            let zero  = b.integer(wide, 0)
            let test  = b.op(.dice.chance(50) ? .LtS : .LeS, wide, apart, zero)
            .values.add(b.op(.Select, wide, b.op(.Sub, wide, zero, apart), apart, test))

        case 5:
            if .tests.count
            {
                let wide = .dice.pick(Integers)
                .values.add(b.op(.Select, wide, .integer(wide), .dice.chance(50) ? .fixed(wide) : .integer(wide), .dice.pick(.tests.toSlice())))
            }

        case 6:
            if .tests.count
            {
                .values.add(b.op(.dice.chance(50) ? .ExtendU : .ExtendS, .dice.chance(50) ? .I32 : .I64, .dice.pick(.tests.toSlice())))
            }

        default:
            let wide = .dice.pick(Integers)
            let op   = .dice.pick(ValueOps)
            .values.add(b.op(op, wide, .integer(wide), op == .ShrU ? b.integer(wide, .dice.below(8)) : .integer(wide)))
        }
    }

    // Merges what the iteration computed in `total`.
    mtd merge(total: *const Total)
    {
        let b    = ref .builder
        let type = total.type
        if total.isSearch
        {
            for value in .values where b.function().values[value] == type
            {
                let isFloat = type == .F32 or type == .F64
                let test    = isFloat ? .dice.chance(50) ? IrOp.LtF : .LeF : .dice.pick(IntegerTests)
                let isFirst = .dice.chance(50)
                let better  = b.op(test, type, isFirst ? value : total.value, isFirst ? total.value : value)
                let isKept  = .dice.chance(80)
                let best    = b.op(.Select, type, isKept ? value : total.value, isKept ? total.value : value, better)
                if .dice.chance(80)
                {
                    let at = .dice.chance(80) ? .counter : b.op(.Add, .I64, b.op(.Mul, .I64, .counter, b.integer(.I64, 3)), 1)
                    b.copy(total.position, b.op(.Select, .I64, isKept ? at : total.position, isKept ? total.position : at, better))
                }

                b.copy(total.value, best)
                return
            }

            return
        }

        if .dice.chance(15)
        {
            let value = .integer(type)
            let test  = b.op(.dice.pick(IntegerTests), type, value, total.value)
            b.copy(total.value, b.op(.Select, type, value, total.value, test))
            return
        }

        let op  = .dice.pick(MergeOps)
        var sum = b.op(op, type, total.value, .dice.chance(30) ? b.integer(type, .dice.chance(70) ? 1 : -1) : .integer(type))
        if .dice.chance(20)
        {
            sum = b.op(op, type, sum, .integer(type))
        }

        if .tests.count and .dice.chance(70)
        {
            let isKept = .dice.chance(70)
            sum = b.op(.Select, type, isKept ? sum : total.value, isKept ? total.value : sum, .dice.pick(.tests.toSlice()))
        }

        b.copy(total.value, sum)
    }

    // Writes blocks that some iterations skip: one or two tests, what they allow, and sometimes the
    // work of the other iterations.
    mtd writeBranch(slots: [3] u32, types: [2] IrType, totals: *Array!{Total}, depth: u32)
    {
        let b     = ref .builder
        let yes   = b.addBlock()
        let no    = b.addBlock()
        let join  = b.addBlock()
        let count = .values.count
        let known = .tests.count
        var isAnd = true
        if .dice.chance(30)
        {
            // The first test alone can decide.
            let second = b.addBlock()
            isAnd = .dice.chance(60)
            b.branch(.branchTest(), isAnd ? second : yes, isAnd ? no : second)
            b.begin(second)
            .addStep()
        }

        b.branch(.branchTest(), yes, no)
        if not isAnd
        {
            // The first test alone leads there, without what the second one computed.
            .values.resize(count)
            .tests.resize(known)
        }

        b.begin(yes)
        .writeWork(slots, types, totals, depth)
        b.jump(join)

        // The next block does not see what this one computed.
        .values.resize(count)
        .tests.resize(known)
        b.begin(no)
        if .dice.chance(30)
        {
            .writeWork(slots, types, totals, depth)
        }

        b.jump(join)
        .values.resize(count)
        .tests.resize(known)
        b.begin(join)
    }

    // Returns a condition: one of the iteration, or one on its number.
    mtd branchTest()->u32
    {
        let b = ref .builder
        if .tests.count and .dice.chance(70)
        {
            return .dice.pick(.tests.toSlice())
        }

        let number = .dice.chance(50) ? .counter : b.op(.Truncate, .I32, .counter)
        let type   = b.function().values[number]
        let limit  = b.integer(type, .dice.below(4) * .dice.below(30))
        let first  = .dice.chance(50)
        return b.op(.dice.pick(IntegerTests), type, first ? number : limit, first ? limit : number)
    }

    mtd writeWork(slots: [3] u32, types: [2] IrType, totals: *Array!{Total}, depth: u32)
    {
        let b = ref .builder
        if .dice.chance(30)
        {
            // Read the element before, which the first iteration does not have.
            let k      = .dice.below(2)
            let before = b.op(.Sub, .I32, b.op(.Truncate, .I32, .counter), b.integer(.I32, 1))
            let test   = b.op(.dice.chance(50) ? .Ne : .LtU, .I32, b.integer(.I32, 0), b.op(.Truncate, .I32, .counter))
            let inner  = b.addBlock()
            let next   = b.addBlock()
            let size   = b.integer(.I64, sizeOf(types[k]))
            b.branch(test, inner, next)
            b.begin(inner)
            let place = b.op(.Mul, .I64, b.op(.ExtendU, .I64, before), size)
            let value = b.op(.Load, types[k], b.op(.Add, .I64, b.op(.SlotAddress, .I64, slots[k]), place))
            let count = .values.count
            .values.add(value)
            .merge(ref totals[.dice.below(totals.count)])
            .values.resize(count)
            b.jump(next)
            b.begin(next)
        }

        for _ in .dice.below(3)
        {
            .addStep()
        }

        for ref total in totals.toSlice() where .dice.chance(50)
        {
            .merge(total)
        }

        if .dice.chance(60)
        {
            let type = .dice.chance(80) ? .dice.chance(70) ? IrType.I32 : .I64 : .dice.pick(Integers)
            b.store(type, .place(slots[2], type), .integer(type))
        }

        if depth and .dice.chance(25)
        {
            .writeBranch(slots, types, totals, depth - 1)
        }
    }

    mtd writeLoop(slots: [3] u32, types: [2] IrType)
    {
        // The totals start from anything.
        let b = ref .builder
        var totals: Array!{Total}
        for _ in 1 + .dice.below(3)
        {
            var total: Total
            total.isSearch = .dice.chance(30)
            total.type     = total.isSearch ? .dice.pick(types) : .dice.pick(Integers)
            total.value    = b.value(total.type)
            total.position = b.value(.I64)
            b.copy(total.value, .fixed(total.type))
            b.copy(total.position, .dice.below(4))
            totals.add(total)
        }

        let least  = b.op(.And, .I64, .dice.below(4), b.integer(.I64, 63))
        let bound  = .dice.chance(50) ? b.integer(.I64, 1 + .dice.below(MaxCount - 1)) : b.op(.Add, .I64, least, b.integer(.I64, 1 + .dice.below(40)))
        let given  = .fixed(.dice.pick(Integers))
        let blocks = .beginLoop()

        // The number of the next iteration can be computed first, and serve to read the next elements.
        let next = b.value(.I64)
        b.copy(next, b.op(.Add, .I64, .counter, b.integer(.I64, 1)))
        for type, k in types
        {
            .values.add(b.op(.Load, type, .place(slots[k], type)))
            if .dice.chance(25) and sizeOf(type) <= 2
            {
                // One field of a structure, or two.
                let stride = 2 + .dice.below(sizeOf(type) == 1 ? 3 : 2)
                let from   = b.op(.Add, .I64, b.op(.SlotAddress, .I64, slots[k]), b.op(.Mul, .I64, .counter, b.integer(.I64, stride * sizeOf(type))))
                .values.add(b.op(.Load, type, from))
                .values.add(b.op(.Load, type, from, imm: sizeOf(type)))
            }

            if .dice.chance(30)
            {
                let offset = b.op(.Mul, .I64, next, b.integer(.I64, sizeOf(type)))
                .values.add(b.op(.Load, type, b.op(.Add, .I64, b.op(.SlotAddress, .I64, slots[k]), offset)))
            }
        }

        if .dice.chance(20)
        {
            .values.add(given)
        }

        for _ in 1 + .dice.below(5)
        {
            .addStep()
        }

        for ref total in totals
        {
            .merge(total)
        }

        if .dice.chance(50)
        {
            .writeBranch(slots, types, ref totals, 1)
            if .dice.chance(20)
            {
                .writeBranch(slots, types, ref totals, 0)
            }
        }

        if .dice.chance(10)
        {
            let type  = .dice.pick(Integers)
            let value = b.op(.dice.chance(50) ? .IntToFloatS : .IntToFloatU, .F32, .integer(type))
            b.store(.F32, .place(slots[2], .F32), value)
        }
        else if .dice.chance(30)
        {
            let type = .dice.pick(Integers)
            b.store(type, .place(slots[2], type), .integer(type))
        }

        if .dice.chance(30)
        {
            b.copy(.counter, next)
            b.branch(b.op(.LtU, .I64, next, bound), blocks[0], blocks[1])
            b.begin(blocks[1])
        }
        else
        {
            .endLoop(blocks, 1, bound)
        }

        for ref total in totals
        {
            .mix(total.value)
            .mix(total.position)
        }

        .mix(.counter)
    }
}
