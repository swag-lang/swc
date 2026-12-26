#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Runs IR one instruction at a time, as the reference the compiled code is checked against.
struct IrInterpreter
{
    module: *const IrModule
    trap:   u32 = NoValue       // Code of the trap that stopped it
    steps:  u64 = 1_000_000     // Instructions left before it gives up, with trap `GaveUp`
    frames: Array!{InterpretedFrame}     // The module data, if any, then the stack variables of the functions being run, the last one called last
    data:   Array!{u8}          // A copy of the module data, for the program to change
}

private struct InterpretedFrame
{
    first: u64
    count: u64
}

const GaveUp = 0x100_u32

impl IrInterpreter
{
    // Tells whether an access stays in the stack variables of one of the functions being run.
    private mtd isInside(address, size: u64)->bool
    {
        for frame in .frames
        {
            let offset = address - #wrap frame.first
            if offset <= frame.count and offset + size <= frame.count
            {
                return true
            }
        }

        return false
    }

    private mtd dataStart()->[*] u8 => cast([*] u8, (cast(u64, .data.storage()) + 63) & ~63_u64)

    mtd run(index: u32, args: [..] const u64)->u64
    {
        if .data.isEmpty() and not .module.data.isEmpty()
        {
            // The addresses have the alignment that the data asks for.
            .data.resize(.module.data.count + 64)
            Memory.copy(.dataStart(), ref .module.data[0], .module.data.count)
            .frames.add(InterpretedFrame{cast(u64, .dataStart()), .module.data.count})
        }

        let function = ref .module.functions[index]
        var values: Array!{u64}
        values.resize(function.values.count)
        for arg, i in args
        {
            values[i] = clip(function.values[i], arg)
        }

        var memory: Array!{u8}
        var starts: Array!{u64}
        for slot in function.slots
        {
            starts.add(memory.count)
            memory.resize(memory.count + ((slot.size + 15) & ~15_u32))
        }

        memory.reserve(memory.count + 16)
        let base = (cast(u64, memory.storage()) + 15) & ~15_u64
        .frames.add(InterpretedFrame{base, memory.count})

        var block = 0_u32
        var at    = 0_u32
        for
        {
            let inst = ref function.code[function.blocks[block].first + at]
            let type = inst.type
            at += 1
            if not .steps
            {
                .trap = GaveUp
                return 0
            }

            .steps -= 1

            // A program reduced from another one can compute an address outside its slots.
            var isValid = true
            if isAtomic(inst.op)
            {
                if not .isInside(values[inst.a], widthOf(type))
                {
                    .trap = GaveUp
                    return 0
                }

                // One thread runs: the operation is a load, then a store.
                var old: u64
                let place = cast([*] u8, values[inst.a])
                let given = inst.b != NoValue ? values[inst.b] : 0
                Memory.copy(ref old, place, widthOf(type))
                var next = old
                switch inst.op
                {
                case .AtomicAdd:     next = old + given
                case .AtomicAnd:     next = old & given
                case .AtomicOr:      next = old | given
                case .AtomicXor:     next = old ^ given
                case .AtomicStore, .AtomicExchange: next = given
                case .AtomicCompare: next = old == values[inst.imm] ? given : old
                default:             break
                }

                Memory.copy(place, ref next, widthOf(type))
                if inst.dst != NoValue
                {
                    values[inst.dst] = old
                }

                continue
            }

            switch inst.op
            {
            case .Load, .Store: isValid = .isInside(values[inst.a] + #wrap inst.imm, widthOf(type))
            case .MemCopy:      isValid = .isInside(values[inst.a], inst.imm) and .isInside(values[inst.b], inst.imm)
            case .MemEqual:     isValid = .isInside(values[inst.a], values[inst.imm]) and .isInside(values[inst.b], values[inst.imm])
            case .MemZero:      isValid = .isInside(values[inst.a], inst.imm)
            case .DivS, .DivU, .RemS, .RemU: isValid = values[inst.b] != 0
            default:            break
            }

            if not isValid
            {
                .trap = GaveUp
                return 0
            }

            switch inst.op
            {
            case .Jump:
                block = inst.a
                at    = 0

            case .Branch:
                block = values[inst.dst] ? inst.a : inst.b
                at    = 0

            case .Return:
                discard .frames.popBack()
                return type == .Void ? 0 : values[inst.a]

            case .Trap:
                .trap = cast(u32, inst.imm)
                return 0

            case .Nop, .Prefetch:
                break

            case .Const:
                values[inst.dst] = clip(type, inst.imm)

            case .Load:
                let from = cast([*] const u8, values[inst.a] + #wrap inst.imm)
                var bits: u64
                Memory.copy(ref bits, from, widthOf(type))
                values[inst.dst] = bits

            case .Store:
                Memory.copy(cast([*] u8, values[inst.a] + #wrap inst.imm), ref values[inst.b], widthOf(type))

            case .SlotAddress:
                values[inst.dst] = (base + starts[inst.a]) + #wrap inst.imm

            case .MemCopy:
                Memory.copy(cast([*] u8, values[inst.a]), cast([*] const u8, values[inst.b]), inst.imm)

            case .MemEqual:
                var isSame = true
                for i in values[inst.imm]
                {
                    isSame = isSame and cast([*] const u8, values[inst.a])[i] == cast([*] const u8, values[inst.b])[i]
                }

                values[inst.dst] = isSame ? 1 : 0

            case .MemZero:
                Memory.clear(cast([*] u8, values[inst.a]), inst.imm)

            case .Call:
                var passed: Array!{u64}
                for i in cast(u32, inst.imm)
                {
                    passed.add(values[function.arguments[inst.b + i]])
                }

                let result = .run(inst.a, passed.toSlice())
                if .trap != NoValue
                {
                    return 0
                }

                if inst.dst != NoValue
                {
                    values[inst.dst] = clip(function.values[inst.dst], result)
                }

            case .MulAddF:
                let a = values[inst.a]
                let b = values[inst.b]
                let c = values[inst.imm]
                values[inst.dst] = type == .F32 ? cast #bit(u32, Swag.fusedMulAdd(asF32(a), asF32(b), asF32(c)))
                                   : cast #bit(u64, Swag.fusedMulAdd(asF64(a), asF64(b), asF64(c)))

            case .Select:
                values[inst.dst] = values[inst.imm] ? values[inst.a] : values[inst.b]

            case .GlobalAddress:
                values[inst.dst] = cast(u64, .dataStart()) + #wrap inst.imm

            case .FuncAddress, .HostAddress, .CallHost, .CallIndirect:
                Swag.panic("not interpreted", #curlocation)

            default:
                let b = inst.b != NoValue ? values[inst.b] : 0
                values[inst.dst] = clip(function.values[inst.dst], compute(inst.op, type, function.values[inst.a], values[inst.a], b))
            }
        }
    }
}

func widthOf(type: IrType)->u64         => 1_u64 << X64.sizeLog2(type)
func clip(type: IrType, bits: u64)->u64 => X64.zeroExtend(type, bits)

private func asF32(bits: u64)->f32 => cast #bit(f32, cast(u32, bits))
private func asF64(bits: u64)->f64 => cast #bit(f64, bits)

private func toS64(value: f64)->s64
{
    if value >= -9223372036854775808.0 and value < 9223372036854775808.0
    {
        return cast(s64, value)
    }

    return Swag.S64.Min
}

private func toS32(value: f64)->s64
{
    if value > -2147483649.0 and value < 2147483648.0
    {
        return cast(s64, value)
    }

    return Swag.S32.Min
}

// Computes one operation on values of type `from`, with the bits of the operands above their type clear.
func compute(op: IrOp, type, from: IrType, a, b: u64)->u64
{
    let sa   = X64.signExtend(type, a)
    let sb   = X64.signExtend(type, b)
    let bits = cast(u32, widthOf(type) * 8)
    let mask = Swag.U64.Max
    switch op
    {
    case .Copy, .BitCast, .ExtendU, .Truncate:
        return a

    case .ExtendS:
        return cast #bit(u64, X64.signExtend(from, a))

    case .Add:
        return a + #wrap b

    case .Sub:
        return a - #wrap b

    case .MulHigh:
        return highOf(a, b)

    case .Mul:
        return a * #wrap b

    case .DivU:
        return a / b

    case .RemU:
        return a % b

    case .DivS:
        return sb == -1 ? 0 - #wrap a : cast #bit(u64, sa / sb)

    case .RemS:
        return sb == -1 ? 0 : cast #bit(u64, sa % sb)

    case .And:
        return a & b

    case .Or:
        return a | b

    case .Xor:
        return a ^ b

    case .Shl:
        return a << (cast(u32, b) & (bits - 1))

    case .ShrU:
        return a >> (cast(u32, b) & (bits - 1))

    case .ShrS:
        return cast #bit(u64, sa >> (cast(u32, b) & (bits - 1)))

    case .Neg:
        return 0 - #wrap a

    case .Not:
        return a ^ mask

    case .CountOnes:
        var count = 0_u64
        for i in bits
        {
            count += a >> i & 1
        }

        return count

    case .LeadingZeros:
        var count = 0_u64
        while count < bits and not (a >> cast(u32, bits - 1 - count) & 1)
        {
            count += 1
        }

        return count

    case .TrailingZeros:
        var count = 0_u64
        while count < bits and not (a >> cast(u32, count) & 1)
        {
            count += 1
        }

        return count

    case .SwapBytes:
        var result = 0_u64
        for i in bits / 8
        {
            result = result << 8 | (a >> (i * 8) & 0xFF)
        }

        return result

    case .Eq:
        return a == b ? 1 : 0

    case .Ne:
        return a != b ? 1 : 0

    case .LtS:
        return sa < sb ? 1 : 0

    case .LeS:
        return sa <= sb ? 1 : 0

    case .LtU:
        return a < b ? 1 : 0

    case .LeU:
        return a <= b ? 1 : 0

    case .IntToFloatS:
        let value = X64.signExtend(from, a)
        return type == .F64 ? cast #bit(u64, cast(f64, value)) : cast #bit(u32, cast(f32, value))

    case .IntToFloatU:
        return type == .F64 ? cast #bit(u64, cast(f64, a)) : cast #bit(u32, cast(f32, a))

    case .FloatToIntS, .FloatToIntU:
        let value = from == .F64 ? asF64(a) : cast(f64, asF32(a))
        if op == .FloatToIntU and type == .I64 and value >= 9223372036854775808.0
        {
            return cast #bit(u64, toS64(value - 9223372036854775808.0)) ^ 0x8000_0000_0000_0000
        }

        if type == .I64 or (op == .FloatToIntU and type == .I32)
        {
            return cast #bit(u64, toS64(value))
        }

        return cast #bit(u64, toS32(value))

    case .FloatToFloat:
        if type == from
        {
            return a
        }

        return type == .F64 ? cast #bit(u64, cast(f64, asF32(a))) : cast #bit(u32, cast(f32, asF64(a)))

    default:
        break
    }

    if type == .F32
    {
        let x = asF32(a)
        let y = asF32(b)
        switch op
        {
        case .AddF:   return cast #bit(u32, x + y)
        case .SubF:   return cast #bit(u32, x - y)
        case .MulF:   return cast #bit(u32, x * y)
        case .DivF:   return cast #bit(u32, x / y)
        case .NegF:   return a ^ 0x8000_0000
        case .SqrtF:  return cast #bit(u32, Swag.sqrt(x))
        case .FloorF: return cast #bit(u32, Swag.floor(x))
        case .CeilF:  return cast #bit(u32, Swag.ceil(x))
        case .TruncF: return cast #bit(u32, Swag.trunc(x))
        case .RoundF: return cast #bit(u32, cast(f32, roundAway(x)))
        case .EqF:    return x == y ? 1 : 0
        case .NeF:    return x != y ? 1 : 0
        case .LtF:    return x < y ? 1 : 0
        case .LeF:    return x <= y ? 1 : 0
        default:      break
        }
    }
    else
    {
        let x = asF64(a)
        let y = asF64(b)
        switch op
        {
        case .AddF:   return cast #bit(u64, x + y)
        case .SubF:   return cast #bit(u64, x - y)
        case .MulF:   return cast #bit(u64, x * y)
        case .DivF:   return cast #bit(u64, x / y)
        case .NegF:   return a ^ 0x8000_0000_0000_0000
        case .SqrtF:  return cast #bit(u64, Swag.sqrt(x))
        case .FloorF: return cast #bit(u64, Swag.floor(x))
        case .CeilF:  return cast #bit(u64, Swag.ceil(x))
        case .TruncF: return cast #bit(u64, Swag.trunc(x))
        case .RoundF: return cast #bit(u64, roundAway(x))
        case .EqF:    return x == y ? 1 : 0
        case .NeF:    return x != y ? 1 : 0
        case .LtF:    return x < y ? 1 : 0
        case .LeF:    return x <= y ? 1 : 0
        default:      break
        }
    }

    Swag.panic("operation not interpreted", #curlocation)
}

// Returns the high half of a product, from the products of its halves.
private func highOf(a, b: u64)->u64
{
    const Mask = 0xFFFF_FFFF_u64
    let middle = (a >> 32) * (b & Mask) + (((a & Mask) * (b & Mask)) >> 32)
    let other  = (a & Mask) * (b >> 32) + (middle & Mask)
    return (a >> 32) * (b >> 32) + (middle >> 32) + (other >> 32)
}
