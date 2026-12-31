#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

const DivisionOps: [4] IrOp = [.DivU, .RemU, .DivS, .RemS]

// Odd and even numbers whose inverse has any length, some next to a power of two, and some with
// more low zeros than a short dividend has bits.
const Divisors: [38] u64 = [
    3, 5, 6, 7, 9, 10, 11, 12, 14, 24, 25, 28, 60, 100, 125, 127, 129, 641, 1000, 10007, 65535, 65537, 460000,
    1_000_000_007, 0x7FFF_FFFF, 0x8000_0001, 0xFFFF_FFFB, 0xFFFF_FFFF, 0x1_0000_0001, 10_000_000_000, 6_700_417_000,
    0xFF00_0000, 0xC000_0000_0000_0000, 0x7FFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0001, 0xFFFF_FFFF_FFFF_FFF0, 0xFFFF_FFFF_FFFF_FFFE, 0xFFFF_FFFF_FFFF_FFFD]

// What makes the dividend shorter than its type.
enum Shortening
{
    None
    Shift     // Without its low bits
    LongShift
    Mask
    Extend     // From the type that has half the bits
}

func shorten(form: Shortening, type: IrType, value: u64)->u64
{
    let width = widthOf(type) * 8
    let bits  = clip(type, value)
    switch form
    {
    case .None:      return bits
    case .Shift:     return bits >> 1
    case .LongShift: return bits >> cast(u32, width / 2 + 1)
    case .Mask:      return bits & 0x7FFF
    case .Extend:    return bits & ((1_u64 << cast(u32, width / 2)) - 1)
    }
}

func addDivision(b: *IrBuilder, op: IrOp, type: IrType, form: Shortening, divisor: u64, keepsDividend: bool)
{
    let half: IrType = type == .I64 ? .I32 : type == .I32 ? .I16 : .I8
    discard b.begin("divide", .I64, [type, .I64])
    var dividend = 0_u32
    let width    = cast(u64, widthOf(type)) * 8
    switch form
    {
    case .None:      break
    case .Shift:     dividend = b.binary(.ShrU, type, 0, b.constant(type, 1))
    case .LongShift: dividend = b.binary(.ShrU, type, 0, b.constant(type, width / 2 + 1))
    case .Mask:      dividend = b.binary(.And, type, 0, b.constant(type, 0x7FFF))
    case .Extend:    dividend = type == .I8 ? b.binary(.And, type, 0, b.constant(type, 15)) : b.emit(.ExtendU, type, type, b.emit(.Truncate, half, half, 0))
    }

    var result = b.binary(op, type, dividend, b.constant(type, divisor))
    if keepsDividend
    {
        result = b.binary(.Xor, type, result, dividend)
    }

    b.ret(.I64, type == .I64 ? result : b.emit(.ExtendU, .I64, .I64, result))
}

// Keep the first quotient and the other arguments live across a second
// multiply. Vary which argument starts the chain, including the implicit factor.
#test
{
    var b: IrBuilder
    for source in 4_u32
    {
        discard b.begin("chain", .I64, [.I64, .I64, .I64, .I64])
        let first = b.binary(.DivU, .I64, source, b.constant(.I64, 10))
        let next  = b.binary(.DivU, .I64, first, b.constant(.I64, 100))
        var sum   = b.binary(.Xor, .I64, first, next)
        for i in 4_u32 where i != source
        {
            sum = b.binary(.Xor, .I64, sum, i)
        }

        b.ret(.I64, sum)
    }

    var dice = IrDice{509}
    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for _ in 256
        {
            let args = [dice.next(), dice.next(), dice.next(), dice.next()]
            let all  = args[0] ^ args[1] ^ args[2] ^ args[3]
            for source in 4_u32
            {
                let first = compute(.DivU, .I64, .I64, args[source], 10)
                let next  = compute(.DivU, .I64, .I64, first, 100)
                let value = variant.call(source, args[0], args[1], args[2], args[3])
                Swag.require(value == (first ^ next ^ all ^ args[source]))
            }
        }
    }
}

#test
{
    const Types: [4] IrType = [.I8, .I16, .I32, .I64]
    for type in Types
    {
        for op in DivisionOps
        {
            var b: IrBuilder
            for divisor in Divisors where clip(type, divisor)
            {
                for form in Shortening
                {
                    addDivision(ref b, op, type, form, divisor, keepsDividend: false)
                    addDivision(ref b, op, type, form, divisor, keepsDividend: true)
                }
            }

            for v in VariantCount
            {
                let variant = compileVariant(ref b.module, v)
                var index   = 0_u32
                for divisor in Divisors where clip(type, divisor)
                {
                    // The multiples of the divisor and the numbers around them are where a factor fails first.
                    let d = clip(type, divisor)
                    var dividends: [32] u64
                    for i in 32_u32
                    {
                        let ones     = clip(type, Swag.U64.Max)
                        let multiple = i < 8 ? d * (i + 1) : i < 16 ? ones - ones % d - d * (i - 8) : i < 24 ? (ones >> cast(u32, i - 15)) / d * d : ones / 2 + i - 27
                        dividends[i] = multiple + i % 3 - 1
                    }

                    for form in Shortening
                    {
                        for x in dividends
                        {
                            let value  = shorten(form, type, x)
                            let dirty  = type == .I64 ? x : clip(type, x) | (0xA5A5_A5A5_A5A5_A5A5 << cast(u32, widthOf(type) * 8))
                            let wanted = clip(type, compute(op, type, type, value, d))
                            Swag.require(variant.call(index, dirty, 0, 0, 0) == wanted)
                            Swag.require(variant.call(index + 1, dirty, 0, 0, 0) == wanted ^ value)
                        }

                        index += 2
                    }
                }
            }
        }
    }
}

// Writes a loop that computes on integers of any width, some of which come from the turn before, and divides some.
//
// The function returns a mix of all these values, or the bits that the one of index `shown` had at any turn. Returns
// this one.
func addNarrowLoop(b: *IrBuilder, seed: u64, shown: u64)->u32
{
    var dice = IrDice{seed}
    discard b.begin("main", .I64, [.I64, .I64, .I64, .I64])
    let rest  = b.value(.I64)
    let other = b.value(.I64)
    let left  = b.value(.I64)
    let sum   = b.value(.I64)
    let loop  = b.newBlock()
    let done  = b.newBlock()
    let one   = b.constant(.I64, 1)
    b.copy(rest, dice.chance(50) ? b.constant(.I64, dice.below(5)) : b.binary(.And, .I64, 0, b.constant(.I64, 0xFFFF)))
    b.copy(other, dice.chance(50) ? one : b.binary(.ShrU, .I64, 1, b.constant(.I64, dice.below(64))))
    b.copy(left, b.constant(.I64, 12))
    b.copy(sum, b.constant(.I64, 0))
    b.jump(loop)
    b.enter(loop)
    var values: Array!{u32}
    values.add([rest, other, 2 + dice.below(2)])
    values.add(b.emit(.ExtendU, .I64, .I64, b.emit(.Truncate, .I32, .I32, b.binary(.Mul, .I64, 2, left))))
    for _ in 2 + dice.below(8)
    {
        const Ops: [12] IrOp = [.Add, .Add, .Sub, .Mul, .Mul, .Or, .Xor, .And, .Shl, .ShrU, .DivU, .RemU]
        let op = dice.pick(Ops)
        let a  = dice.pick(values.toSlice())
        var c  = dice.chance(50) ? b.constant(.I64, dice.next() >> dice.below(64)) : dice.pick(values.toSlice())
        if op == .Shl or op == .ShrU
        {
            c = b.constant(.I64, dice.below(64))
        }
        else if op == .DivU or op == .RemU
        {
            const Divisors = [3_u64, 7, 10, 100, 1000, 1_000_000_000, 1_000_000_007, 10_000_000_000, 28, 641]
            c = b.constant(.I64, dice.pick(Divisors))
            if dice.chance(50)
            {
                // The remainder as a program writes it, after the quotient, or almost.
                let quotient = b.binary(.DivU, .I64, a, c)
                let from     = dice.chance(80) ? a : dice.pick(values.toSlice())
                let by       = dice.chance(80) ? c : b.constant(.I64, dice.pick(Divisors))
                values.add(quotient)
                values.add(b.binary(.Sub, .I64, from, b.binary(.Mul, .I64, quotient, by)))
                continue
            }
        }

        values.add(b.binary(op, .I64, a, c))
    }

    values.add(b.binary(.DivU, .I64, values.back(), b.constant(.I64, 1_000_000_007)))
    for value, i in values
    {
        if shown == NoValue
        {
            b.copy(sum, b.binary(.Add, .I64, b.binary(.Mul, .I64, sum, b.constant(.I64, 31)), value))
        }
        else if i == shown
        {
            b.copy(sum, b.binary(.Or, .I64, sum, value))
        }
    }

    b.copy(rest, dice.pick(values.toSlice()))
    b.copy(other, dice.pick(values.toSlice()))
    b.copy(left, b.binary(.Sub, .I64, left, one))
    b.branch(b.compare(.Ne, .I64, left, b.constant(.I64, 0)), loop, done)
    b.enter(done)
    b.ret(.I64, sum)
    return shown < values.count ? values[shown] : NoValue
}

// The width of what a loop divides depends on the turn before, and on values that grow at each turn.
#test
{
    for seed in seedCount(400)
    {
        var b: IrBuilder
        discard addNarrowLoop(ref b, seed, NoValue)
        requireValid(ref b.module)
        requireRight(ref b.module, seed)
    }
}

// No value of such a loop has a bit above the width that is found for it.
#test
{
    var narrow = 0_u32
    for seed in seedCount(400)
    {
        for shown in 3_u64 until 16
        {
            var b: IrBuilder
            let value = addNarrowLoop(ref b, seed, shown)
            if value == NoValue
            {
                break
            }

            var body:   X64.Body
            var widths: X64.ValueWidths
            body.build(ref b.module, 0)
            widths.run(ref body)
            var isWritten = false
            for ref inst in body.insts
            {
                isWritten = isWritten or inst.dst == value
            }

            let width = widths.widthAtMost(value, 64)
            if not isWritten or width == 64
            {
                continue
            }

            narrow += 1
            for i in FuzzInputs.count
            {
                var interpreter = IrInterpreter{module: ref b.module}
                let bits        = interpreter.run(0, inputsOf(i))
                Swag.require(bits >> width == 0, Format.toString("seed %, value %, % bits", seed, shown, width).toString())
            }
        }
    }

    Swag.require(narrow > 400, Format.toString("% widths", narrow).toString())
}

// The remainder of a division by a billion, with a digit after it, has 62 bits: its product needs no shift before it.
#test
{
    for isShort in [false, true]
    {
        var b: IrBuilder
        discard b.begin("main", .I64, [.I64, .I64, .I64, .I64])
        let rest = b.value(.I64)
        let left = b.value(.I64)
        let loop = b.newBlock()
        let done = b.newBlock()
        let by   = b.constant(.I64, 1_000_000_000)
        b.copy(rest, isShort ? b.constant(.I64, 0) : 1)
        b.copy(left, b.constant(.I64, 9))
        b.jump(loop)
        b.enter(loop)
        let digit = b.emit(.ExtendU, .I64, .I64, b.emit(.Truncate, .I32, .I32, b.binary(.Mul, .I64, 0, left)))
        let whole = b.binary(.Or, .I64, b.binary(.Shl, .I64, rest, b.constant(.I64, 32)), digit)
        b.copy(rest, b.binary(.Sub, .I64, whole, b.binary(.Mul, .I64, b.binary(.DivU, .I64, whole, by), by)))
        b.copy(left, b.binary(.Sub, .I64, left, b.constant(.I64, 1)))
        b.branch(b.compare(.Ne, .I64, left, b.constant(.I64, 0)), loop, done)
        b.enter(done)
        b.ret(.I64, rest)
        Swag.require(checkModule(ref b.module))

        let body = bodyOf(ref b.module)
        var divisions = 0_u32
        for ref inst in body.insts where inst.op == .DivU
        {
            divisions += 1
            Swag.require((body.planDivision(inst).preShift == 0) == isShort)
        }

        Swag.require(divisions == 1)
    }
}

// Both edges into a rotated loop must test the actual divisor. A copy
// can connect the values only if neither side changed before the branch.
#test
{
    enum Guard
    {
        Direct
        Copies
        WrongEntry
        WrongBack
        ChangedSource
        ChangedTarget
        Reversed
    }

    for kind in Guard
    {
        for op in DivisionOps
        {
            var module: IrModule
            var b    = IrWriter.start(ref module, "rotated", .I64, [.I64, .I64, .I64, .I64])
            let head = b.addBlock()
            let back = b.addBlock()
            let done = b.addBlock()
            let stop = b.addBlock()
            let zero = b.integer(.I64, 0)
            let turn = b.value(.I8)
            let by   = b.value(.I64)
            b.copy(turn, b.integer(.I8, 0))
            b.copy(by, kind == .ChangedTarget ? 3 : 1)
            if kind == .ChangedSource
            {
                b.copy(1, 3)
            }
            else if kind == .ChangedTarget
            {
                b.copy(by, 1)
            }

            let entry = kind == .Direct ? by : kind == .WrongEntry or kind == .ChangedTarget ? 3 : 1
            b.branch(b.op(kind == .Reversed ? .Ne : .Eq, .I64, entry, zero), stop, head)
            b.begin(head)
            let quotient = b.op(op, .I64, 0, by)
            b.branch(turn, done, back)
            b.begin(back)
            b.copy(turn, b.integer(.I8, 1))
            b.copy(by, 2)
            let again = kind == .Direct ? by : kind == .WrongBack ? 3 : 2
            b.branch(b.op(.Ne, .I64, again, zero), head, stop)
            b.begin(done)
            b.ret(quotient)
            b.begin(stop)
            b.trap(.Assert)
            Swag.require(verifyModule(ref module).isValid())
            let body = bodyOf(ref module)
            let guarded = kind == .Direct or kind == .Copies
            for ref inst in body.insts where inst.op == op
            {
                Swag.require((inst.flags & .NonZero != .Zero) == guarded, Format.toString("%", kind).toString())
            }

            let variant = compileVariant(ref module, 0)
            let first   = kind == .WrongBack ? 3_u64 : 0
            discard variant.call(0, 100, first, 0, 5)
            let trap = variant.program.trap()
            Swag.require(trap.reason == .Trap and trap.code == (guarded ? IrTrap.Assert : IrTrap.DivideByZero), Format.toString("%", kind).toString())
            if guarded
            {
                discard variant.call(0, 100, 3, 0, 5)
                Swag.require(variant.program.trap().code == .Assert)
                let value = variant.call(0, 100, 3, 7, 5)
                Swag.require(variant.program.trap().reason == .None and value == (op == .DivS or op == .DivU ? 14 : 2))
            }
        }
    }
}

// A constant plus or minus a byte can exclude zero and minus one.
// Check both exceptional values at the last possible byte, including
// the signed minimum, where a raw machine division would fault.
#test
{
    enum Offset
    {
        Mask
        Shift
        Extend
        Negative
        AddZero
        AddMinusOne
        SubZero
        SubMinusOne
        Changed
        ChangedTerm
        SignedByte
    }

    for type in [IrType.I32, .I64]
    {
        for kind in Offset
        {
            for op in DivisionOps
            {
                var module: IrModule
                var b      = IrWriter.start(ref module, "offset", .I64, [type, type, .I64, .I64])
                let width  = widthOf(type) * 8
                let sub    = kind == .Negative or kind == .SubZero or kind == .SubMinusOne
                var offset = 1_s64
                switch kind
                {
                case .Negative:    offset = -2
                case .AddZero:     offset = -255
                case .AddMinusOne: offset = -256
                case .SubZero:     offset = 255
                case .SubMinusOne: offset = 254
                default:           break
                }

                var term: u32
                switch kind
                {
                case .Shift: term = b.op(.ShrU, type, 1, b.integer(type, cast(s64, width - 8)))
                case .Extend, .SignedByte: term = b.op(kind == .SignedByte ? .ExtendS : .ExtendU, type, b.op(.Truncate, .I8, 1))
                default:     term = b.op(.And, type, 1, b.integer(type, 255))
                }

                if kind == .ChangedTerm
                {
                    b.copy(term, 1)
                }

                let by = b.op(sub ? .Sub : .Add, type, b.integer(type, offset), term)
                if kind == .Changed
                {
                    b.copy(by, 1)
                }

                let value = b.op(op, type, 0, by)
                b.ret(type == .I64 ? value : b.op(.ExtendU, .I64, value))
                Swag.require(verifyModule(ref module).isValid())
                let body = bodyOf(ref module)
                let safe = kind <= .Negative
                for ref inst in body.insts where inst.op == op
                {
                    Swag.require((inst.flags & .NonZero != .Zero) == (safe or kind == .AddMinusOne))
                    Swag.require((inst.form == .BoundedDiv) == (safe and (op == .DivS or op == .RemS)))
                }

                let variant = compileVariant(ref module, 0)
                let minimum = 1_u64 << cast(u32, width - 1)
                for byte in [0_u64, 1, 254, 255]
                {
                    let input   = kind == .Shift ? byte << cast(u32, width - 8) : byte
                    let part    = kind == .SignedByte and byte >= 128 ? byte - #wrap 256 : byte
                    let divisor = kind == .Changed ? byte : clip(type, sub ? cast #bit(u64, offset) - part : cast #bit(u64, offset) + part)
                    let actual  = variant.call(0, minimum, input, 0, 0)
                    let trap    = variant.program.trap()
                    if divisor == 0
                    {
                        Swag.require(trap.reason == .Trap and trap.code == .DivideByZero)
                    }
                    else
                    {
                        let expected = foldBinary(op, type, minimum, divisor)
                        Swag.require(trap.reason == .None and expected.isKnown and actual == expected.bits)
                    }
                }
            }
        }
    }
}

// The high halves of both operands must be clear on every incoming edge.
// Choosing the short instruction still needs the divide-by-zero trap.
#test
{
    enum Width
    {
        Pair
        Shift
        WiderLeft
        WiderRight
        Parameter
    }

    for kind in Width
    {
        for op in DivisionOps
        {
            var module: IrModule
            var b     = IrWriter.start(ref module, "short", .I64, [.I64, .I64, .I64, .I64])
            let left  = b.value(.I64)
            let right = kind == .Parameter ? 1_u32 : b.value(.I64)
            let first = b.addBlock()
            let other = b.addBlock()
            let done  = b.addBlock()
            b.branch(b.op(.Eq, .I64, 2, b.integer(.I64, 0)), first, other)
            b.begin(first)
            b.emit({op: .ExtendU, type: .I64, dst: left, a: b.op(.Truncate, .I32, 0)})
            if kind != .Parameter
            {
                b.emit({op: .ExtendU, type: .I64, dst: right, a: b.op(.Truncate, .I32, 1)})
            }

            b.jump(done)
            b.begin(other)
            if kind == .WiderLeft
            {
                b.copy(left, 0)
            }
            else
            {
                b.emit({op: .ExtendU, type: .I64, dst: left, a: b.op(.Truncate, .I16, 0)})
            }

            if kind == .WiderRight
            {
                b.copy(right, 1)
            }
            else
            {
                b.emit({op: .ExtendU, type: .I64, dst: right, a: b.op(.Truncate, .I32, 1)})
            }

            b.jump(done)
            b.begin(done)
            let shift = b.integer(.I64, 32)
            let a     = kind == .Shift ? b.op(.ShrU, .I64, 0, shift) : left
            let d     = kind == .Shift ? b.op(.ShrU, .I64, 1, shift) : right
            b.ret(b.op(op, .I64, a, d))
            Swag.require(verifyModule(ref module).isValid())
            let body = bodyOf(ref module)
            var found = false
            for ref inst in body.insts where inst.op == op
            {
                found = true
                Swag.require((inst.form == .ShortDiv) == (kind == .Pair or kind == .Shift))
                Swag.require((inst.form == .BoundedDiv) == (kind == .WiderLeft and (op == .DivS or op == .RemS)))
            }

            Swag.require(found)
            let variant = compileVariant(ref module, 0)
            for path in [0_u64, 1]
            {
                for input in [Swag.U64.Max, 0x8000_0000_8000_0000, 0x1_0000_0000]
                {
                    for divisor in [0_u64, 1, 0x1_0000_0000, Swag.U64.Max]
                    {
                        let lhs    = kind == .Shift ? input >> 32 : not path ? input & 0xFFFF_FFFF : kind == .WiderLeft ? input : input & 65535
                        let wide   = path and kind == .WiderRight or not path and kind == .Parameter
                        let rhs    = kind == .Shift ? divisor >> 32 : wide ? divisor : divisor & 0xFFFF_FFFF
                        let actual = variant.call(0, input, divisor, path, 0)
                        let trap   = variant.program.trap()
                        if rhs == 0
                        {
                            Swag.require(trap.reason == .Trap and trap.code == .DivideByZero)
                        }
                        else
                        {
                            let expected = foldBinary(op, .I64, lhs, rhs)
                            Swag.require(trap.reason == .None and expected.isKnown and actual == expected.bits)
                        }
                    }
                }
            }
        }
    }
}

// A forced bit rules out zero. It need not rule out minus one or high bits.
#test
{
    for op in DivisionOps
    {
        for mask in [1_u64, 0, Swag.U64.Max - 127]
        {
            for full in [false, true]
            {
                var module: IrModule
                var b     = IrWriter.start(ref module, "forced", .I64, [.I64, .I64, .I64, .I64])
                let left  = b.op(.And, .I64, 0, b.integer(.I64, 255))
                let input = full ? 1_u32 : b.op(.And, .I64, 1, b.integer(.I64, 255))
                let right = b.op(.Or, .I64, input, b.op(.Const, .I64, imm: mask))
                b.ret(b.op(op, .I64, left, right))
                Swag.require(verifyModule(ref module).isValid())
                let body = bodyOf(ref module)
                for ref inst in body.insts where inst.op == op
                {
                    Swag.require((inst.flags & .NonZero != .Zero) == (mask != 0))
                    if mask
                    {
                        Swag.require((inst.form == .ShortDiv) == (not full and mask == 1))
                    }
                }

                let variant = compileVariant(ref module, 0)
                for x in [0_u64, 1, 255, 0x1_0000_0000, Swag.U64.Max]
                {
                    let divisor = (full ? x : x & 255) | mask
                    let actual  = variant.call(0, 255, x, 0, 0)
                    let trap    = variant.program.trap()
                    if not divisor
                    {
                        Swag.require(trap.reason == .Trap and trap.code == .DivideByZero)
                    }
                    else
                    {
                        let expected = foldBinary(op, .I64, 255, divisor)
                        Swag.require(trap.reason == .None and expected.isKnown and actual == expected.bits)
                    }
                }
            }
        }
    }
}

// A bit forced before widening cannot disappear, but overwriting the
// narrow operand invalidates the proof.
#test
{
    for extension in [IrOp.ExtendU, .ExtendS]
    {
        for changed in [false, true]
        {
            var module: IrModule
            var b    = IrWriter.start(ref module, "wideDivisor", .I64, [.I64, .I64, .I64, .I64])
            let byte = b.op(.Truncate, .I8, 1)
            let odd  = b.op(.Or, .I8, byte, b.integer(.I8, 1))
            if changed
            {
                b.copy(odd, byte)
            }

            b.ret(b.op(.DivS, .I64, 0, b.op(extension, .I64, odd)))
            Swag.require(verifyModule(ref module).isValid())
            let body = bodyOf(ref module)
            for ref inst in body.insts where inst.op == .DivS
            {
                Swag.require((inst.flags & .NonZero != .Zero) == not changed)
            }

            let variant = compileVariant(ref module, 0)
            let result  = variant.call(0, 100, 0, 0, 0)
            let trap    = variant.program.trap()
            if changed
            {
                Swag.require(trap.reason == .Trap and trap.code == .DivideByZero)
            }
            else
            {
                Swag.require(trap.reason == .None and result == 100)
            }

            let other = variant.call(0, 255, 255, 0, 0)
            Swag.require(other == (extension == .ExtendU ? 1_u64 : Swag.U64.Max - 254))
        }
    }
}

// The bias for division by a power of two uses the original sign.
// A changed input, another count or a shared bias keeps the full sequence.
#test
{
    enum Bias
    {
        Plain
        Reversed
        Changed
        ChangedLate
        OtherCount
        Shared
        TestBit
    }

    for type in [IrType.I32, .I64]
    {
        let width   = widthOf(type) * 8
        let signBit = 1_u64 << cast(u32, width - 1)
        for shift in [1_u64, 2, 6, 31]
        {
            for kind in Bias
            {
                var module: IrModule
                var b     = IrWriter.start(ref module, "roundShift", .I64, [type, type, .I64, .I64])
                let sign  = b.op(.ShrS, type, 0, b.integer(type, cast(s64, width - 1)))
                let count = kind != .OtherCount ? width - shift : (shift == 1 ? width - 2 : width - shift + 1)
                let bias  = b.op(.ShrU, type, sign, b.integer(type, cast(s64, count)))
                if kind == .Changed
                {
                    b.copy(0, 1)
                }

                let sum = kind == .Reversed ? b.op(.Add, type, bias, 0) : b.op(.Add, type, 0, bias)
                if kind == .ChangedLate
                {
                    b.copy(0, 1)
                }

                let quotient = b.op(.ShrS, type, sum, b.integer(type, cast(s64, shift)))
                var result   = quotient
                if kind == .Shared
                {
                    result = b.op(.Xor, type, result, bias)
                }
                else if kind == .TestBit
                {
                    let bit  = b.op(.And, type, 0, b.integer(type, 1_s64 << cast(u32, shift - 1)))
                    let flag = b.op(.Ne, type, bit, b.integer(type, 0))
                    result = b.op(.Xor, type, result, b.op(.ExtendU, type, flag))
                }

                b.ret(type == .I64 ? result : b.op(.ExtendU, .I64, result))
                Swag.require(verifyModule(ref module).isValid())
                let body  = bodyOf(ref module)
                var found = false
                for ref inst in body.insts where inst.form == .RoundShift
                {
                    found = true
                }

                let plain = kind == .Plain or kind == .Reversed or kind == .TestBit
                Swag.require(found == (shift > 1 and plain))
                if shift == 1 and plain
                {
                    var direct = false
                    for ref inst in body.insts where inst.op == .ShrU and inst.a == 0
                    {
                        direct = true
                    }

                    Swag.require(direct)
                }

                let variant = compileVariant(ref module, 0)
                for x in [0_u64, 1, 2, 31, 255, signBit - 1, signBit, signBit + 1, Swag.U64.Max - 63, Swag.U64.Max]
                {
                    let correction = (x & signBit) ? maskOf(type) >> cast(u32, count) : 0_u64
                    let total      = (kind == .Changed ? 7_u64 : x) + correction
                    var expected   = foldBinary(.ShrS, type, clip(type, total), shift).bits
                    if kind == .Shared
                    {
                        expected ^= correction
                    }
                    else if kind == .TestBit
                    {
                        expected ^= (x >> cast(u32, shift - 1)) & 1
                    }

                    let actual = variant.call(0, x, 7, 0, 0)
                    Swag.require(variant.program.trap().reason == .None and actual == expected)
                }
            }
        }
    }
}

// A strict lower bound excludes zero and the exceptional -1. A
// non-strict bound still admits zero and a new definition can be -1.
#test
{
    enum Proof
    {
        Positive
        Nonnegative
        Changed
    }

    for kind in Proof
    {
        for type in [IrType.I32, .I64]
        {
            for op in [IrOp.DivS, .RemS]
            {
                var module: IrModule
                var b     = IrWriter.start(ref module, "signedBound", type, [type, type, type])
                let stop  = b.addBlock()
                let next  = b.addBlock()
                let limit = kind == .Nonnegative ? IrOp.LeS : .LtS
                b.branch(b.op(limit, type, b.integer(type, 0), 1), next, stop)
                b.begin(stop)
                b.trap(.Assert)
                b.begin(next)
                if kind == .Changed
                {
                    b.copy(1, 2)
                }

                b.ret(b.op(op, type, 0, 1))
                let code = ref module.functions[0]
                var graph:  FlowGraph
                var prover: GuardProver
                graph.build(code)
                discard prover.run(code, ref graph)
                Swag.require(verifyModule(ref module).isValid())
                let body = bodyOf(ref module)
                var found = false
                for ref inst in body.insts where inst.op == op
                {
                    found = true
                    Swag.require((inst.flags & .NonZero != .Zero) == (kind == .Positive))
                    Swag.require((inst.form == .BoundedDiv) == (kind == .Positive))
                }

                Swag.require(found)
                let variant = compileVariant(ref module, 0)
                let mask    = maskOf(type)
                let minimum = (mask >> 1) + 1
                let result  = variant.call(0, minimum, 1, mask, 0)
                Swag.require(variant.program.trap().reason == .None)
                Swag.require((result & mask) == (op == .DivS ? minimum : 0))
                discard variant.call(0, minimum, kind == .Changed ? 1 : 0, 0, 0)
                Swag.require(variant.program.trap().code == (kind == .Positive ? IrTrap.Assert : IrTrap.DivideByZero))
            }
        }
    }
}
