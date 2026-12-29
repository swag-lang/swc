#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes random loops over arrays, of the shapes a vector unit can run and of those it must not.
//
// The program fills four arrays from its arguments, runs a few loops that read and write them, in
// the main function or in one that receives addresses, and returns a hash of all the arrays and of
// what the loops computed. Arrays overlap in every way, indices have offsets and conversions, and
// the number of iterations goes from one to a few vectors. An iteration may do the same work on
// several lanes, like the fields of a structure.
struct IrLoopWriter
{
    dice:    IrDice
    module:  *IrModule
    builder: IrWriter
    hash:    u32     // Value that holds the hash

    // Shape of the loop being written.
    kind:      ArrayKind     // Lanes it works on
    type:      IrType
    index:     IrType
    counter:   u32
    fields:    u32     // Lanes that each iteration works on, one after the other
    field:     u32     // The one being written
    addresses: Array!{LoopArray}
    values:    Array!{u32}     // Values of type `type` that the body can read
    hasNegate: bool            // Changes the sign of floats, whose NaN then differ
}

enum ArrayKind: u8
{
    Integers
    Floats
    Doubles
}

private struct LoopArray
{
    base:  u32
    kind:  ArrayKind
    first: s64     // Offset of the lane that iteration zero may access
}

private const ArrayBytes                  = 4096_u32
private const MaxCount                    = 90_u32
private const Kinds:        [4] ArrayKind = [.Integers, .Integers, .Floats, .Doubles]
private const LaneTypes:    [4] IrType    = [.I8, .I16, .I32, .I64]
private const IntegerOps:   [6] IrOp      = [.Add, .Sub, .And, .Or, .Xor, .Mul]
private const ShiftOps:     [3] IrOp      = [.Shl, .ShrS, .ShrU]
private const DivideOps:    [4] IrOp      = [.DivS, .DivU, .RemS, .RemU]
private const FloatOps:     [4] IrOp      = [.AddF, .SubF, .MulF, .DivF]
private const ReduceOps:    [6] IrOp      = [.Add, .Sub, .And, .Or, .Xor, .Mul]
private const IntegerTests: [6] IrOp      = [.LtS, .LeS, .LtU, .LeU, .Eq, .Ne]
private const FloatTests:   [4] IrOp      = [.LtF, .LeF, .EqF, .NeF]

func buildLoopModule(seed: u64)->IrModule
{
    var module: IrModule
    var writer = IrLoopWriter{dice: IrDice{seed}, module: ref module, builder: IrWriter{ref module, 0, 0}}
    writer.write()
    return module
}

// Returns whether the loops of `seed` do the same in the interpreter and as machine code, before
// and after the optimizer.
func checkLoops(seed: u64)->bool
{
    var module = buildLoopModule(seed)
    let source = module
    if not verifyModule(ref module).isValid() or not checkModule(ref module)
    {
        return false
    }

    optimizeModule(ref module, .Full)
    return verifyModule(ref module).isValid() and checkModule(ref module, ref source)
}

impl IrLoopWriter
{
    mtd write()
    {
        let count = 1 + .dice.below(3)
        var isApart: [3] bool
        var params:  [6] IrType = [.I64, .I64, .I64, .I64, .I64, .I64]
        for i in count
        {
            // A function gets two addresses of each kind of array, the bound and three values.
            isApart[i] = .dice.chance(50)
            if isApart[i]
            {
                .builder = IrWriter.start(.module, "loop", .I64, params)
                .hash    = .builder.integer(.I64, 1)
                .addresses.clear()
                let kind = .dice.pick(Kinds)
                .addresses.add(LoopArray{0, kind, 0})
                .addresses.add(LoopArray{1, kind, 0})
                .writeLoop(kind, 2, [3, 4, 5])
                .builder.ret(.hash)
            }
        }

        .builder = IrWriter.start(.module, "main", .I64, [.I64, .I64, .I64, .I64])
        let b     = ref .builder
        let slots = [b.slot(ArrayBytes, 16), b.slot(ArrayBytes, 16), b.slot(ArrayBytes, 16), b.slot(ArrayBytes, 16)]
        .hash = b.value(.I64)
        b.copy(.hash, b.integer(.I64, 7))
        for slot, k in slots
        {
            .fill(slot, Kinds[k])
        }

        var callee = 0_u32
        for i in count
        {
            if isApart[i]
            {
                .callLoop(callee, slots)
                callee += 1
            }
            else
            {
                .addresses.clear()
                for slot, k in slots
                {
                    .addresses.add(LoopArray{b.op(.SlotAddress, .I64, slot), Kinds[k], 0})
                }

                .writeLoop(.dice.pick(Kinds), 0, [1, 2, 3])
            }
        }

        for slot in slots
        {
            .hashArray(slot)
        }

        b.ret(.hash)
    }

    // Writes `body` as a loop over the eight-byte words of an array.
    private mtd beginWords()->u32
    {
        let b = ref .builder
        .counter = b.value(.I64)
        b.copy(.counter, b.integer(.I64, 0))
        let loop = b.addBlock()
        b.jump(loop)
        b.begin(loop)
        return loop
    }

    private mtd endWords(loop: u32, step: s64)
    {
        let b    = ref .builder
        let next = b.addBlock()
        b.copy(.counter, b.op(.Add, .I64, .counter, b.integer(.I64, step)))
        b.branch(b.op(.LtU, .I64, .counter, b.integer(.I64, ArrayBytes)), loop, next)
        b.begin(next)
    }

    private mtd fill(slot: u32, kind: ArrayKind)
    {
        let b     = ref .builder
        let state = b.value(.I64)
        b.copy(state, b.op(.Add, .I64, .dice.below(4), b.integer(.I64, cast(s64, .dice.below(1000)))))
        let loop  = .beginWords()
        let place = b.op(.Add, .I64, b.op(.SlotAddress, .I64, slot), .counter)
        b.copy(state, b.op(.Add, .I64, b.op(.Mul, .I64, state, b.integer(.I64, 0x5851F42D4C957F2D)), b.integer(.I64, 0x14057B7EF767814F)))
        let bits = b.op(.ShrU, .I64, state, b.integer(.I64, 33))
        switch kind
        {
        case .Integers:

            // Few distinct values make the comparisons interesting.
            b.store(.I64, place, .dice.chance(50) ? state : b.op(.And, .I64, state, b.integer(.I64, 0x0303_0303_0303_0303)))
            .endWords(loop, 8)

        case .Floats:
            let small = b.op(.Sub, .I32, b.op(.And, .I32, b.op(.Truncate, .I32, bits), b.integer(.I32, 15)), b.integer(.I32, 7))
            b.store(.F32, place, b.op(.MulF, .F32, b.op(.IntToFloatS, .F32, small), b.float32(0.75)))
            .endWords(loop, 4)

        case .Doubles:
            let small = b.op(.Sub, .I64, b.op(.And, .I64, bits, b.integer(.I64, 15)), b.integer(.I64, 7))
            b.store(.F64, place, b.op(.MulF, .F64, b.op(.IntToFloatS, .F64, small), b.float(0.75)))
            .endWords(loop, 8)
        }
    }

    private mtd hashArray(slot: u32)
    {
        let b     = ref .builder
        let loop  = .beginWords()
        let place = b.op(.Add, .I64, b.op(.SlotAddress, .I64, slot), .counter)
        .mix(b.op(.Load, .I64, place))
        .endWords(loop, 8)
    }

    // Adds `value`, an `I64`, to the hash.
    private mtd mix(value: u32)
    {
        let b     = ref .builder
        let mixed = b.op(.Mul, .I64, b.op(.Xor, .I64, .hash, value), b.integer(.I64, 0x100000001B3))
        b.copy(.hash, b.op(.Xor, .I64, mixed, b.op(.ShrU, .I64, mixed, b.integer(.I64, 29))))
    }

    private mtd callLoop(callee: u32, slots: [4] u32)
    {
        // The two addresses often are in the same array.
        let b     = ref .builder
        let first = .arrayOf(callee)
        let other = first == 0 and .dice.chance(50) ? 1_u32 : first
        let from  = b.op(.SlotAddress, .I64, slots[first], imm: 128 + .offset())
        let into  = b.op(.SlotAddress, .I64, slots[other], imm: 128 + .offset())
        let bound = .boundOf(.I64)
        .mix(b.call(.Call, .I64, callee, [from, into, bound, .dice.below(4), .dice.below(4), .dice.below(4)]))
    }

    // Returns the array that function `callee` expects, read from the type of its loads.
    private mtd const arrayOf(callee: u32)->u32
    {
        for inst in .module.functions[callee].code
        {
            switch inst.op
            {
            case .Load, .Store: return inst.type == .F32 ? 2 : inst.type == .F64 ? 3 : 0
            default: break
            }
        }

        return 0
    }

    // Draws a distance between two arrays: none, a few lanes, or any number of bytes.
    private mtd offset()->u64
    {
        switch .dice.below(4)
        {
        case 0:  return 0
        case 1:  return 8 * .dice.below(12)
        case 2:  return 256
        default: return 8 * .dice.below(4)
        }
    }

    // Returns a number of iterations below `MaxCount`, constant or not.
    private mtd boundOf(type: IrType)->u32
    {
        let b = ref .builder
        if .dice.chance(50)
        {
            return b.integer(type, 1 + .dice.below(MaxCount - 1))
        }

        let source = b.op(.And, .I64, .dice.below(4), b.integer(.I64, 63))
        let count  = b.op(.Add, .I64, source, b.integer(.I64, 1 + .dice.below(20)))
        return type == .I64 ? count : b.op(.Truncate, type, count)
    }
}

// The loops themselves.
private impl IrLoopWriter
{
    // Writes a loop whose bound is value `bound`, or drawn when it is zero.
    mtd writeLoop(kind: ArrayKind, bound: u32, inputs: [3] u32)
    {
        let b = ref .builder
        .kind      = kind
        .type      = kind == .Integers ? .dice.pick(LaneTypes) : kind == .Floats ? .F32 : .F64
        .index     = .dice.chance(50) ? .I32 : .I64
        .hasNegate = .dice.chance(50)
        .fields    = .dice.chance(30) ? 2 + .dice.below(3) : 1
        .field     = 0
        .values.clear()

        // What does not change in the loop.
        for input in inputs
        {
            .values.add(.convert(input))
        }

        // The arrays start at any offset, and an offset that is not a multiple of a lane is rare. Floats
        // have none: they would be NaN with different bits, and an operation can return either one.
        let size = laneSize(.type)
        for ref array in .addresses
        {
            array.first = bound ? 0 : 128 + cast(s64, .offset())
            if .dice.chance(5)
            {
                let rest = .dice.below(4)
                array.first += kind == .Integers ? rest : 0
            }
        }

        // The loop runs from `start` to `limit`.
        let start = .dice.chance(70) ? 0_u32 : .dice.below(6)
        let limit = not bound ? .boundOf(.index) : .index == .I64 ? bound : b.op(.Truncate, .I32, bound)
        .counter = b.value(.index)
        b.copy(.counter, b.integer(.index, start))

        // Some values go from one iteration to the next.
        var carried: Array!{u32}
        for _ in .dice.below(3)
        {
            let value = b.value(.type)
            b.copy(value, .dice.pick(.values.toSlice()))
            carried.add(value)
        }

        let base = .dice.chance(30) ? .dice.below(4) : 0_u32
        let into = b.op(.Add, .index, b.integer(.index, base), b.integer(.index, 0))
        let loop = b.addBlock()
        let done = b.addBlock()
        b.jump(loop)
        b.begin(loop)
        .writeBody(size, into, carried.toSlice())
        b.copy(.counter, b.op(.Add, .index, .counter, b.integer(.index, 1)))
        if .dice.chance(10)
        {
            // The loop is left from its middle, and its last block ends with a jump.
            let rest  = b.addBlock()
            let count = .values.count
            .writeTest(limit, rest, done)
            b.begin(rest)
            .writeBody(size, into, carried.toSlice())
            .values.resize(count)     // The code after the loop does not always see the others
            b.jump(loop)
        }
        else
        {
            .writeTest(limit, loop, done)
        }

        b.begin(done)

        // Let the rest of the program see what is left.
        for value in carried
        {
            .mixValue(value)
        }

        .mixValue(.values.back())
        .mix(.index == .I64 ? .counter : b.op(.ExtendU, .I64, .counter))
    }

    func laneSize(type: IrType)->u32
    {
        switch type
        {
        case .I8:        return 1
        case .I16:       return 2
        case .I32, .F32: return 4
        default:         return 8
        }
    }

    // Returns `value`, an `I64`, as a value of the type of the lanes.
    mtd convert(value: u32)->u32
    {
        let b = ref .builder
        switch .type
        {
        case .I64:
            return value

        case .F32, .F64:
            let small = b.op(.Sub, .I64, b.op(.And, .I64, value, b.integer(.I64, 7)), b.integer(.I64, 3))
            return b.op(.IntToFloatS, .type, small)

        default:
            return b.op(.Truncate, .type, value)
        }
    }

    mtd mixValue(value: u32)
    {
        let b = ref .builder
        switch .type
        {
        case .I64: .mix(value)
        case .F64: .mix(b.op(.BitCast, .I64, value))
        case .F32: .mix(b.op(.ExtendU, .I64, b.op(.BitCast, .I32, value)))
        default:   .mix(b.op(.ExtendU, .I64, value))
        }
    }

    // Goes back to `loop` while the counter is below `limit`, said in one of several ways.
    mtd writeTest(limit, loop, done: u32)
    {
        let b = ref .builder
        switch .dice.below(6)
        {
        case 0:  b.branch(b.op(.LtS, .index, .counter, limit), loop, done)
        case 1:  b.branch(b.op(.LeU, .index, limit, .counter), done, loop)
        case 2:  b.branch(b.op(.LeS, .index, limit, .counter), done, loop)
        case 3:  b.branch(b.op(.LeU, .index, .counter, b.integer(.index, .dice.below(MaxCount))), loop, done)
        case 4:  b.branch(b.op(.LtS, .index, b.integer(.index, .dice.below(MaxCount)), .counter), done, loop)
        default: b.branch(b.op(.LtU, .index, .counter, limit), loop, done)
        }
    }

    // Returns the address of the lane of `size` bytes of array `array` that the iteration works on.
    mtd laneAddress(array: *const LoopArray, size: u32, into: u32, offset: *u64)->u32
    {
        let b     = ref .builder
        var index = .counter
        switch .dice.below(5)
        {
        case 0: index = b.op(.Add, .index, index, into)
        case 1: index = b.op(.Add, .index, index, b.integer(.index, .dice.below(3)))
        }

        if .index == .I32
        {
            index = b.op(.dice.chance(50) ? .ExtendU : .ExtendS, .I64, index)
        }

        let bytes = size * .fields
        if .fields > 1
        {
            index = b.op(.Mul, .I64, index, b.integer(.I64, bytes))
        }
        else if size > 1
        {
            index = .dice.chance(50) ? b.op(.Mul, .I64, index, b.integer(.I64, size))
                    : b.op(.Shl, .I64, index, b.integer(.I64, Math.trailingZeros(cast(u64, size))))
        }

        let start = cast #bit(u64, array.first)
        deref offset = .dice.chance(30) ? (.dice.chance(50) ? bytes : size) * .dice.below(4) : 0
        deref offset += .field * size
        if .dice.chance(50)
        {
            deref offset += start
            return b.op(.Add, .I64, array.base, index)
        }

        return b.op(.Add, .I64, b.op(.Add, .I64, array.base, b.integer(.I64, array.first)), index)
    }

    // Returns an array that holds lanes of kind `kind`.
    mtd pickArray(kind: ArrayKind)->maybe *const LoopArray
    {
        let start = .dice.below(.addresses.count)
        for i in .addresses.count
        {
            let array = ref .addresses[(start + i) % .addresses.count]
            if array.kind == kind
            {
                return array
            }
        }

        return null
    }

    // Writes the same operations for each field, one by one or with the stores at the end.
    mtd writeFields(size, into: u32)
    {
        let inputs = .values.count
        let isLate = .dice.chance(50)
        let isOdd  = .dice.chance(10)
        let turn   = .dice.chance(50) ? 0_u32 : .dice.below(.fields)
        let isLast = .dice.chance(30)     // The last field comes first
        let count  = 1 + .dice.below(3)
        let steps  = .dice.below(5)
        let start  = .dice
        var results: [4] u32
        for i in .fields
        {
            let f = (isLast ? .fields - 1 - i : i + turn) % .fields
            .field = f
            .dice  = start
            .values.resize(inputs)
            if isOdd and i
            {
                discard .dice.below(2)
            }

            for _ in count
            {
                .writeLoad(size, into)
            }

            for _ in steps
            {
                .writeOperation()
            }

            results[f] = .values.back()
            if not isLate
            {
                .writeStore(size, into, results[f])
            }
        }

        let next = .dice
        for f in .fields where isLate
        {
            .field = f
            .dice  = next
            .writeStore(size, into, results[f])
        }
    }

    mtd writeStore(size, into, value: u32)
    {
        let array = .pickArray(.kind)
        if array
        {
            var offset: u64
            if .kind == .Integers and size > 1 and .dice.chance(25)
            {
                // The low bits, in a narrower lane.
                let narrow  = LaneTypes[.dice.below(Math.trailingZeros(cast(u64, size)))]
                let address = .laneAddress(array, laneSize(narrow), into, ref offset)
                .builder.store(narrow, address, .builder.op(.Truncate, narrow, value), offset)
                return
            }

            let address = .laneAddress(array, size, into, ref offset)
            .builder.store(.type, address, value, offset)
        }
    }

    mtd writeBody(size, into: u32, carried: [..] const u32)
    {
        if .fields > 1
        {
            .writeFields(size, into)
            return
        }

        for _ in 1 + .dice.below(3)
        {
            .writeLoad(size, into)
        }

        // The result of an accumulation is rarely read by the loop.
        for value in carried
        {
            .writeReduction(value)
        }

        for _ in .dice.below(6)
        {
            .writeOperation()
        }

        for _ in 1 + .dice.below(2)
        {
            .writeStore(size, into, .dice.chance(70) ? .values.back() : .pickValue())
            if .dice.chance(50)
            {
                .writeOperation()
            }
        }
    }

    mtd pickValue()->u32
    {
        let b = ref .builder
        if .dice.chance(15)
        {
            return .kind == .Integers ? b.integer(.type, .dice.below(9)) : .type == .F32 ? b.float32(0.5) : b.float(-1.5)
        }

        // Prefer what the loop computes.
        let count = .values.count
        return .values[.dice.chance(75) and count > 3 ? 3 + .dice.below(count - 3) : .dice.below(count)]
    }

    mtd writeLoad(size, into: u32)
    {
        let b     = ref .builder
        let array = .pickArray(.kind)
        if not array
        {
            return
        }

        var offset: u64
        let source = .type == .F32 and .dice.chance(25) ? .pickArray(.Integers) : null
        if source
        {
            // A small number.
            let narrow  = LaneTypes[.dice.below(3)]
            let address = .laneAddress(source, laneSize(narrow), into, ref offset)
            var lane    = b.op(.Load, narrow, address, imm: offset)
            if narrow != .I32
            {
                lane = b.op(.dice.chance(50) ? .ExtendU : .ExtendS, .I32, lane)
            }

            .values.add(b.op(.dice.chance(50) ? .IntToFloatU : .IntToFloatS, .F32, lane))
            return
        }

        if .kind == .Integers and size > 1 and .dice.chance(30)
        {
            // A narrower lane.
            let narrow  = LaneTypes[.dice.below(Math.trailingZeros(cast(u64, size)))]
            let address = .laneAddress(array, laneSize(narrow), into, ref offset)
            let lane    = b.op(.Load, narrow, address, imm: offset)
            .values.add(b.op(.dice.chance(50) ? .ExtendU : .ExtendS, .type, lane))
            return
        }

        let address = .laneAddress(array, size, into, ref offset)
        .values.add(b.op(.Load, .type, address, imm: offset))
    }

    mtd writeReduction(value: u32)
    {
        let b     = ref .builder
        let other = .pickValue()
        if .kind != .Integers
        {
            b.copy(value, b.op(.dice.pick(FloatOps), .type, value, other))
            return
        }

        switch .dice.below(4)
        {
        case 0:
            let test = b.op(.dice.pick(IntegerTests), .type, other, value)
            b.copy(value, .dice.chance(80) ? .select(test, other, value) : .select(test, value, other))

        case 1:
            let sum = b.op(.Add, .type, value, other)
            b.copy(value, b.op(.dice.pick(ReduceOps), .type, sum, .pickValue()))

        default:
            let isFirst = .dice.chance(70)
            b.copy(value, b.op(.dice.pick(ReduceOps), .type, isFirst ? value : other, isFirst ? other : value))
        }

        if .dice.chance(10)
        {
            .values.add(value)
        }
    }

    mtd select(test, yes, no: u32)->u32 => .builder.op(.Select, .type, yes, no, test)

    mtd writeOperation()
    {
        let b       = ref .builder
        let x       = .pickValue()
        let y       = .pickValue()
        let isFloat = .kind != .Integers
        switch .dice.below(8)
        {
        case 0, 1:
            let test = b.op(isFloat ? .dice.pick(FloatTests) : .dice.pick(IntegerTests), .type, x, y)
            let a    = .dice.chance(50) ? x : .pickValue()
            let c    = .dice.chance(50) ? y : .pickValue()
            .values.add(.dice.chance(50) ? .select(test, a, c) : .select(test, c, a))

        case 2:
            if isFloat
            {
                // The sign of a NaN stays as it is, since an operation on two of them returns either one.
                .values.add(.hasNegate ? .select(b.op(.EqF, .type, x, x), b.op(.NegF, .type, x), x) : b.op(.dice.pick([IrOp.SqrtF, .FloorF, .CeilF, .TruncF, .RoundF]), .type, x))
            }
            else
            {
                let isWord = .type == .I32 or .type == .I64
                let bits   = .dice.pick([IrOp.CountOnes, .LeadingZeros, .TrailingZeros, .SwapBytes])
                .values.add(b.op(isWord and .dice.chance(60) ? bits : .dice.chance(50) ? .Neg : .Not, .type, x))
            }

        case 3:
            if isFloat
            {
                .values.add(b.op(.AddF, .type, x, y))
                return
            }

            if .dice.chance(25)
            {
                // Any divisor but zero, small ones more often.
                let bits = .dice.next() >> .dice.below(64)
                .values.add(b.op(.dice.pick(DivideOps), .type, x, b.integer(.type, cast #bit (s64, (bits | 1) << .dice.below(4)))))
                return
            }

            .values.add(b.op(.dice.pick(ShiftOps), .type, x, b.integer(.type, .dice.below(laneSize(.type) * 8))))

        default:

            if isFloat and .dice.chance(25)
            {
                .values.add(b.op(.MulAddF, .type, x, y, .pickValue()))
                return
            }

            // Without a change of sign, every NaN is the same.
            let op = isFloat ? .dice.pick(FloatOps) : .dice.pick(IntegerOps)
            .values.add(b.op(op == .DivF and .hasNegate ? .SubF : op, .type, x, y))
        }
    }
}
