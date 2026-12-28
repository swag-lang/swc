#global internal

using Core

// Writes random functions that test their own numbers as the checks of a program do.
//
// Their numbers are near the ends of the types, or small, so that a test that nearly always passes fails for some of the
// inputs. Each test stops with a code of its own, up to [[Compiler.StopCount]], which tells them apart.
struct IrGuardRandomizer
{
    dice:   IrDice
    b:      IrWriter
    fuel:   u32
    sum:    u32
    stops:  u64             // Tests written
    depth:  u32             // Statements around the one being written
    pool:   Array!{u32}     // Values that can be read here
    params: [4] u32
}

const StopCount = 10_u64
private const Types: [5] IrType = [.I8, .I16, .I32, .I32, .I64]
private const Tests: [6] IrOp   = [.Eq, .Ne, .LtS, .LeS, .LtU, .LeU]
private const Small: [8] s64    = [0, 1, 2, 3, 7, 10, -1, -2]

impl IrGuardRandomizer
{
    // Returns a module whose only function takes four `I64` and returns one.
    func build(seed: u64)->IrModule
    {
        var module: IrModule
        var it = IrGuardRandomizer{dice: IrDice{seed}, b: IrWriter.start(ref module, "guards", .I64, [.I64, .I64, .I64, .I64])}
        it.write()
        return module
    }

    // Returns arguments that suit these functions.
    func arguments(dice: *IrDice)->[4] u64
    {
        var result: #returntype
        for i in 4
        {
            result[i] = cast #bit (u64, numberNear(dice, dice.pick(Types)))
        }

        return result
    }
}

// Returns a small number, or one near the ends of a type.
private func numberNear(dice: *IrDice, type: IrType)->s64
{
    let bits = sizeOf(type) * 8
    let near = dice.pick(Small)
    switch dice.below(6)
    {
    case 0:  return cast(s64, Swag.U64.Max >> (65 - bits)) + #wrap near
    case 1:  return cast #bit (s64, Swag.U64.Max >> (64 - bits)) + #wrap near
    case 2:  return -cast(s64, 1_u64 << (bits - 2)) * 2 + #wrap near
    default: return near
    }
}

private impl IrGuardRandomizer
{
    mtd write()
    {
        let b = ref .b
        .fuel = b.value(.I64)
        .sum  = b.value(.I64)
        b.copy(.fuel, b.integer(.I64, 0))
        b.copy(.sum, 0)
        for i in 4_u32
        {
            .params[i] = i
            .pool.add(i)
        }

        for type in [IrType.I32, .I64, .I8]
        {
            let variable = b.value(type)
            b.copy(variable, .number(type))
            .pool.add(variable)
        }

        for _ in 5 + .dice.below(6)
        {
            .statement()
        }

        b.ret(.sum)
    }

    mtd typeOf(value: u32)->IrType => .b.function().values[value]

    // Returns a value of type `type`, constant or not.
    mtd number(type: IrType)->u32
    {
        if .dice.chance(35)
        {
            return .b.integer(type, numberNear(ref .dice, type))
        }

        let value = .dice.pick(.pool.toSlice())
        let from  = .typeOf(value)
        if from == type
        {
            return value
        }

        if sizeOf(from) > sizeOf(type)
        {
            let small = .b.op(.Truncate, type, value)
            if .dice.chance(50)
            {
                let isSigned = .dice.chance(50)
                .stopIf(.b.op(.Ne, from, .b.op(isSigned ? .ExtendS : .ExtendU, from, small), value))
            }

            return small
        }

        return .b.op(.dice.chance(50) ? .ExtendS : .ExtendU, type, value)
    }

    // Ends the program when `condition` is true.
    mtd stopIf(condition: u32)
    {
        let b    = ref .b
        let stop = b.addBlock()
        let next = b.addBlock()
        if .dice.chance(80)
        {
            b.branch(condition, stop, next)
        }
        else
        {
            b.branch(b.op(.Eq, .I8, condition, b.integer(.I8, 0)), next, stop)
        }

        b.begin(stop)
        b.emit({op: .Trap, dst: NoValue, imm: 1 + .stops % StopCount})
        .stops += 1
        b.begin(next)
    }

    mtd condition()->u32
    {
        let b     = ref .b
        let type  = .dice.pick(Types)
        let left  = .number(type)
        let right = .number(type)
        let first = b.op(.dice.pick(Tests), type, left, right)
        if .dice.chance(75)
        {
            return first
        }

        let second = b.op(.dice.pick(Tests), type, .dice.chance(50) ? left : right, .number(type))
        switch .dice.below(4)
        {
        case 0:  return b.op(.And, .I8, first, second)
        case 1:  return b.op(.Or, .I8, first, second)
        case 2:  return b.op(.Select, .I8, b.integer(.I8, 0), second, imm: first)
        default: return b.op(.Select, .I8, second, b.integer(.I8, 1), imm: first)
        }
    }

    // Writes a sum, a difference or a product with the test of its overflow.
    mtd checked(type: IrType)->u32
    {
        let b        = ref .b
        let isSigned = .dice.chance(50)
        let left     = .number(type)
        let zero     = b.integer(type, 0)
        if .dice.chance(35)
        {
            let added  = .dice.pick([1_s64, 1, 2, 5, 100, -1, -1, -3])
            let result = b.op(.Add, type, left, b.integer(type, added))
            let isDown = added < 0
            .stopIf(isDown ? b.op(isSigned ? .LtS : .LtU, type, left, result) : b.op(isSigned ? .LtS : .LtU, type, result, left))
            return result
        }

        let right = .number(type)
        switch .dice.below(3)
        {
        case 0:
            let result = b.op(.Add, type, left, right)
            .stopIf(isSigned
                    ? b.op(.LtS, type, b.op(.And, type, b.op(.Xor, type, left, result), b.op(.Xor, type, right, result)), zero)
                    : b.op(.LtU, type, result, left))
            return result

        case 1:
            let result = b.op(.Sub, type, left, right)
            .stopIf(isSigned
                    ? b.op(.LtS, type, b.op(.And, type, b.op(.Xor, type, left, right), b.op(.Xor, type, left, result)), zero)
                    : b.op(.LtU, type, left, right))
            return result

        default:
            if type != .I64
            {
                let extend: IrOp = isSigned ? .ExtendS : .ExtendU
                let wide         = b.op(.Mul, .I64, b.op(extend, .I64, left), b.op(extend, .I64, right))
                let result       = b.op(.Truncate, type, wide)
                .stopIf(b.op(.Ne, .I64, b.op(extend, .I64, result), wide))
                return result
            }

            if .dice.chance(70)
            {
                return .wideProduct(left, .dice.chance(30) ? b.integer(type, .dice.pick([2_s64, 8, 10, -3, 1024])) : right, isSigned)
            }

            // The quotient gives the other operand back.
            let result  = b.op(.Mul, type, left, right)
            let divide  = b.addBlock()
            let next    = b.addBlock()
            let isMinus = b.op(.Eq, type, left, b.integer(type, -1))
            b.branch(b.op(.Or, .I8, b.op(.Eq, type, left, zero), isMinus), next, divide)
            b.begin(divide)
            .stopIf(b.op(.Ne, type, b.op(isSigned ? .DivS : .DivU, type, result, left), right))
            b.jump(next)
            b.begin(next)
            return result
        }
    }

    // Tests a product on its high half, the way that the semantic pass does.
    mtd wideProduct(left, right: u32, isSigned: bool)->u32
    {
        let b      = ref .b
        let high   = b.op(.MulHigh, .I64, left, right)
        let result = b.op(.Mul, .I64, left, right)
        if not isSigned
        {
            .stopIf(b.op(.Ne, .I64, high, b.integer(.I64, 0)))
            return result
        }

        let sign   = b.integer(.I64, 63)
        let first  = b.op(.And, .I64, b.op(.ShrS, .I64, left, sign), right)
        let second = b.op(.And, .I64, b.op(.ShrS, .I64, right, sign), left)
        let whole  = b.op(.Sub, .I64, b.op(.Sub, .I64, high, first), second)
        .stopIf(b.op(.Ne, .I64, whole, b.op(.ShrS, .I64, result, sign)))
        return result
    }

    mtd expression(type: IrType)->u32
    {
        let b    = ref .b
        let bits = sizeOf(type) * 8
        switch .dice.below(12)
        {
        case 0:
            return b.op(.And, type, .number(type), .number(type))

        case 1:
            return b.op(.Or, type, .number(type), .number(type))

        case 2:
            return b.op(.dice.pick([IrOp.Shl, .ShrU, .ShrS]), type, .number(type), b.integer(type, .dice.below(bits)))

        case 3:
            return b.op(.dice.pick([IrOp.DivU, .RemU, .DivS, .RemS]), type, .number(type), b.integer(type, 1 + .dice.below(9)))

        case 4:
            return b.op(.dice.pick([IrOp.Add, .Sub, .Mul, .Xor]), type, .number(type), .number(type))

        case 5:
            let left  = .number(type)
            let right = .number(type)
            return b.op(.Select, type, left, right, imm: b.op(.dice.pick(Tests), type, left, right))

        case 6 where bits >= 32:
            return b.op(.dice.pick([IrOp.CountOnes, .LeadingZeros, .TrailingZeros]), type, .number(type))

        case 7:
            return .number(type)

        default:
            return .checked(type)
        }
    }

    // Writes `statement` calls that only read what is defined before them on every path.
    mtd nested()
    {
        let count = .pool.count
        .depth += 1
        for _ in 1 + .dice.below(4)
        {
            .statement()
        }

        .depth -= 1
        .pool.resize(count)
    }

    mtd statement()
    {
        let b    = ref .b
        let kind = .dice.below(.depth < 3 ? 12 : 8)
        switch kind
        {
        case 0, 1:
            .pool.add(.expression(.dice.pick(Types)))

        case 2, 3:

            // The first variables can be written.
            let variable = .pool[4 + .dice.below(3)]
            b.copy(variable, .expression(.typeOf(variable)))

        case 4, 5:
            .stopIf(.condition())

        case 6, 7:
            let value = .dice.pick(.pool.toSlice())
            let wide  = .typeOf(value) == .I64 ? value : b.op(.ExtendS, .I64, value)
            b.copy(.sum, b.op(.Add, .I64, b.op(.Mul, .I64, .sum, b.integer(.I64, 31)), wide))

        case 8, 9:
            let yes  = b.addBlock()
            let no   = b.addBlock()
            let next = b.addBlock()
            b.branch(.condition(), yes, no)
            b.begin(yes)
            .nested()
            b.jump(next)
            b.begin(no)
            if .dice.chance(50)
            {
                .nested()
            }

            b.jump(next)
            b.begin(next)

        default:
            .loop()
        }
    }

    // Writes a loop on a counter, that a variable of the function can be too.
    mtd loop()
    {
        let b       = ref .b
        let own     = .dice.chance(70)
        let counter = own ? b.value(.dice.pick(Types)) : .pool[4 + .dice.below(3)]
        let type    = .typeOf(counter)
        b.copy(counter, .number(type))
        let isLast = .dice.chance(50)
        let limit  = .number(type)
        let step   = b.integer(type, .dice.pick([1_s64, 1, 1, 2, 3, -1, -1, -2]))
        let test   = .dice.pick(Tests)
        let isBack = .dice.chance(30)
        let head   = b.addBlock()
        let body   = b.addBlock()
        let turn   = b.addBlock()
        let done   = b.addBlock()
        b.jump(isLast ? body : head)
        b.begin(head)
        b.branch(isBack ? b.op(test, type, limit, counter) : b.op(test, type, counter, limit), body, done)
        b.begin(body)
        b.copy(.fuel, b.op(.Add, .I64, .fuel, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, .fuel, b.integer(.I64, 40)), turn, done)
        b.begin(turn)
        let count = .pool.count
        if own
        {
            .pool.add(counter)
            .pool.add(counter)
        }

        .nested()
        let result = b.op(.Add, type, counter, step)
        if .dice.chance(40)
        {
            .stopIf(b.op(.dice.chance(50) ? .LtS : .LtU, type, result, counter))
        }

        b.copy(counter, result)
        .pool.resize(count)
        b.jump(head)
        b.begin(done)
    }
}
