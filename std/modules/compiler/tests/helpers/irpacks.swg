#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes random blocks that do the same work on a few neighboring places in memory, as code on the
// fields of a structure does, and blocks that almost do.
//
// The addresses are those of stack variables or parameters, which can overlap in every way. Between the
// lanes come other loads and stores, and some lanes have their operands exchanged, another offset, another
// constant or another operation. Stores follow their lane, or wait for the last one.
struct IrPackWriter
{
    dice:    IrDice
    module:  *IrModule
    builder: IrWriter
    hash:    u32

    // Work of the current lanes.
    type:    IrType
    size:    u64
    lanes:   u32
    places:  Array!{u32}         // Values that hold an address
    scalars: Array!{u32}         // Values of type `type` that every lane can read
    rows:    Array!{#type [4] u32}     // What the lanes of the operations before computed
    noise:   u32                 // Chances in a hundred for a lane to be different
}

private const PackBytes = 384_u32
private const PackTypes:   [4] IrType = [.F32, .F64, .I32, .I64]
private const PackInteger: [6] IrOp   = [.Add, .Sub, .And, .Or, .Xor, .Mul]

func buildPackModule(seed: u64)->IrModule
{
    var module: IrModule
    var writer = IrPackWriter{dice: IrDice{seed}, module: ref module, builder: IrWriter{ref module, 0, 0}}
    writer.write()
    return module
}

// Returns whether the blocks of `seed` do the same in the interpreter and as machine code, before and
// after the optimizer.
func checkPacks(seed: u64)->bool
{
    var module = buildPackModule(seed)
    let source = module
    if not verifyModule(ref module).isValid() or not checkModule(ref module)
    {
        return false
    }

    optimizeModule(ref module, .Full)
    return verifyModule(ref module).isValid() and checkModule(ref module, ref source)
}

// Returns whether the machine code of the first function of `module` works on vectors outside of its loops.
func hasPack(module: *const IrModule)->bool
{
    var body: X64.Body
    body.build(module, 0)
    return not body.packOps.isEmpty()
}

// Returns the number of packs of the first function of `module`.
func countPacks(module: *const IrModule)->u64
{
    var body: X64.Body
    body.build(module, 0)
    var count = 0_u64
    for ref inst in body.insts where inst.op == .Nop and inst.form == .Pack
    {
        count += 1
    }

    return count
}

impl IrPackWriter
{
    mtd write()
    {
        .type  = .dice.pick(PackTypes)
        .size  = sizeOf(.type)
        .noise = .dice.pick([0_u32, 0, 5, 20])

        // A function gets the address of a result, two other ones and two values.
        .builder = IrWriter.start(.module, "work", .Void, [.I64, .I64, .I64, .I64, .I64])
        let isResult = .dice.chance(40)
        .builder.function().hasNewResult = isResult
        .builder.function().isKept       = .dice.chance(50)
        .places.clear()
        .places.add([0_u32, 1, 2])
        .writeBody([3, 4])
        .builder.retVoid()

        .builder = IrWriter.start(.module, "main", .I64, [.I64, .I64, .I64, .I64])
        let b     = ref .builder
        let slots = [b.slot(PackBytes, 16), b.slot(PackBytes, 16), b.slot(PackBytes, 16)]
        .hash = b.value(.I64)
        b.copy(.hash, b.integer(.I64, 7))
        for slot, i in slots
        {
            .fill(slot, cast(u32, i))
        }

        // The other two addresses are often in the same variable, a few lanes apart.
        let other  = .dice.chance(50) ? slots[1] : slots[2]
        let first  = b.op(.SlotAddress, .I64, slots[0], imm: 64)
        let second = b.op(.SlotAddress, .I64, isResult ? slots[1] : .dice.pick(slots), imm: 64 + .size * .dice.below(6))
        let third  = b.op(.SlotAddress, .I64, other, imm: 64 + .size * .dice.below(6))
        discard b.call(.Call, .Void, 0, [first, second, third, 0, 1])

        // The same kind of work on the variables themselves.
        .places.clear()
        for slot in slots
        {
            .places.add(b.op(.SlotAddress, .I64, slot, imm: 64))
        }

        .writeBody([2, 3])
        for slot in slots
        {
            for at in PackBytes / 8
            {
                .mix(b.op(.Load, .I64, b.op(.SlotAddress, .I64, slot), imm: at * 8))
            }
        }

        b.ret(.hash)
    }

    private mtd mix(value: u32)
    {
        let b     = ref .builder
        let mixed = b.op(.Mul, .I64, b.op(.Xor, .I64, .hash, value), b.integer(.I64, 0x100000001B3))
        b.copy(.hash, b.op(.Xor, .I64, mixed, b.op(.ShrU, .I64, mixed, b.integer(.I64, 29))))
    }

    // Returns a small number of the current type, made of the low bits of `source`.
    private mtd number(source: u32)->u32
    {
        let b    = ref .builder
        let bits = b.op(.Sub, .I64, b.op(.And, .I64, source, b.integer(.I64, 15)), b.integer(.I64, 7))
        switch .type
        {
        case .F32: return b.op(.MulF, .F32, b.op(.IntToFloatS, .F32, bits), b.float32(0.125))
        case .F64: return b.op(.MulF, .F64, b.op(.IntToFloatS, .F64, bits), b.float(0.125))
        case .I32: return b.op(.Truncate, .I32, bits)
        default:   return bits
        }
    }

    private mtd fill(slot, index: u32)
    {
        let b     = ref .builder
        var state = b.op(.Add, .I64, .dice.below(4), b.integer(.I64, index))
        for at in PackBytes / cast(u32, .size)
        {
            state = b.op(.Add, .I64, b.op(.Mul, .I64, state, b.integer(.I64, 0x5851F42D4C957F2D)), b.integer(.I64, 0x14057B7EF767814F))
            let value = .number(b.op(.ShrU, .I64, state, b.integer(.I64, 33)))
            b.store(.type, b.op(.SlotAddress, .I64, slot), value, at * .size)
        }
    }

    private mtd writeBody(inputs: [2] u32)
    {
        .scalars.clear()
        .rows.clear()
        for input in inputs
        {
            .scalars.add(.variable(.number(input)))
        }

        for ref place in .places where .dice.chance(30)
        {
            deref place = .variable(deref place)
        }

        for _ in 1 + .dice.below(4)
        {
            .lanes = 2 + .dice.below(3)
            .writeGroup()
        }
    }

    // Returns a value that [[disturb]] can write again.
    private mtd variable(source: u32)->u32
    {
        let result = .builder.value(.builder.function().values[source])
        .builder.copy(result, source)
        return result
    }

    private mtd isVariable(value: u32)->bool
    {
        for inst in .builder.function().code where inst.dst == value
        {
            return inst.op == .Copy
        }

        return false
    }

    private mtd isDifferent()->bool => .dice.chance(.noise)

    // Writes lanes that all do the operations drawn from the same seed.
    private mtd writeGroup()
    {
        let b       = ref .builder
        let into    = .dice.pick(.places.toSlice())
        let at      = .size * .dice.below(6)
        let waits   = .dice.chance(30)
        let turns   = .dice.chance(20)     // The last lane comes first
        let pattern = .dice.next()
        var row: [4] u32
        for i in .lanes
        {
            let lane = turns ? .lanes - 1 - i : i
            var same = IrDice{pattern}
            row[lane] = .expression(ref same, lane, 0)
            if not waits
            {
                b.store(.type, into, row[lane], at + lane * .size)
            }

            if .isDifferent()
            {
                .disturb()
            }
        }

        for lane in .lanes where waits
        {
            b.store(.type, into, row[lane], at + lane * .size)
        }

        // A later group can read all of these lanes.
        if .lanes != 3
        {
            row[2] = .lanes == 2 ? row[0] : row[2]
            row[3] = .lanes == 2 ? row[1] : row[3]
            .rows.add(row)
        }
    }

    // Reads and writes one place anywhere, or a variable that the lanes read.
    private mtd disturb()
    {
        let b = ref .builder
        if .dice.chance(30)
        {
            let place = .dice.pick(.places.toSlice())
            b.copy(.dice.pick(.scalars.toSlice()), .constant(.dice.below(7)))
            if place >= .builder.function().paramCount and .dice.chance(50) and .isVariable(place)
            {
                b.copy(place, b.op(.Add, .I64, place, b.integer(.I64, cast(s64, .size))))
            }

            return
        }

        let value = b.op(.Load, .type, .dice.pick(.places.toSlice()), imm: .size * .dice.below(8))
        b.store(.type, .dice.pick(.places.toSlice()), value, .size * .dice.below(8))
    }

    // Returns what lane `lane` computes. `same` draws the same choices for each lane.
    private mtd expression(same: *IrDice, lane, depth: u32)->u32
    {
        let b    = ref .builder
        let kind = same.below(depth < 3 ? 10 : 5)
        switch kind
        {
        case 0, 1, 2:
            let place  = same.pick(.places.toSlice())
            let offset = same.below(6) + (.isDifferent() ? .dice.below(3) : lane)
            return b.op(.Load, .type, place, imm: .size * offset)

        case 3:

            // One value for all the lanes, from memory or not.
            let place = same.pick(.places.toSlice())
            let from  = same.below(8)
            return same.chance(50) ? b.op(.Load, .type, place, imm: .size * from) : same.pick(.scalars.toSlice())

        case 4:
            let row = same.next()
            if not .rows.isEmpty() and same.chance(60)
            {
                // Often in another order.
                return .rows[row % .rows.count][lane ^ (same.chance(40) ? same.below(4) : 0)]
            }

            return .constant(same.chance(50) ? cast(u32, row % 7) : .dice.below(7))
        }

        let choice   = same.next()
        let a        = .expression(same, lane, depth + 1)
        let c        = .expression(same, lane, depth + 1)
        let isTurned = .dice.chance(15)
        if not isFloat(.type)
        {
            let op    = .isDifferent() ? .dice.pick(PackInteger) : PackInteger[choice % PackInteger.count]
            let turns = isTurned and op != .Sub
            return b.op(op, .type, turns ? c : a, turns ? a : c)
        }

        // Some lanes work on the opposite of what the others do, or subtract what the others add.
        if same.chance(25)
        {
            let isMinus = same.next() >> lane & 1 != 0
            return same.chance(50) ? b.op(isMinus ? .SubF : .AddF, .type, isTurned ? c : a, isTurned ? a : c) :
                   isMinus ? b.op(.NegF, .type, a) : a
        }

        // A product has a small factor, for the values to stay finite.
        let factor = choice & 16 ? .scalars[choice / 32 % .scalars.count] : .constant(cast(u32, choice / 32 % 7))
        let left   = isTurned ? factor : a
        let right  = isTurned ? a : factor
        switch .isDifferent() ? .dice.below(5) : choice % 5
        {
        case 0:  return b.op(.AddF, .type, isTurned ? c : a, isTurned ? a : c)
        case 1:  return b.op(.SubF, .type, a, c)
        case 2:  return b.op(.MulF, .type, left, right)
        case 3:  return b.op(.DivF, .type, a, .constant(9))
        default: return b.op(.MulAddF, .type, left, right, c)
        }
    }

    private mtd constant(value: u32)->u32
    {
        let b = ref .builder
        switch .type
        {
        case .F32: return b.float32(cast(f32, value) * 0.125)
        case .F64: return b.float(cast(f64, value) * 0.125)
        default:   return b.integer(.type, cast(s64, value) - 3)
        }
    }
}
