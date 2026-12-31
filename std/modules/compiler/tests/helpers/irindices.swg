#global #[Swag.StrictSafety]
#global internal

// Writes two loops, one in the other, that compute indices and addresses from their counters.
//
// The bounds are small when the function accesses memory. They are anything otherwise, for the
// indices to wrap, and their extensions are only added together.
struct IrIndexRandomizer
{
    dice:   IrDice
    b:      IrWriter
    isWild: bool
    fuel:   u32
    sum:    u32
    memory: u32
    outer:  IrCounter
    inner:  IrCounter
    fixed:  [2] u32     // Numbers that no loop changes, one the program does not know
    last:   s64         // Last constant that a counter starts from or is compared with
}

// Holds the counter of a loop, whose value is read in the type of the indices.
struct IrCounter
{
    type:  IrType
    value: u32
    limit: u32
    step:  s64
    edge:  s64     // Constant it is compared with, or starts from
}

private const MemorySize        = 32768
private const MostTurns         = 60
private const NearWrap: [6] s64 = [0, 5, 0x7FFF_FFF8, 0x8000_0002, 0xFFFF_FFF4, 0xFFFF_FFFF]

impl IrIndexRandomizer
{
    // Returns a module whose only function takes four `I64` and returns one.
    func build(seed: u64)->IrModule
    {
        var module: IrModule
        var random = IrIndexRandomizer{dice: IrDice{seed}, b: IrWriter.start(ref module, "indices", .I64, [.I64, .I64, .I64, .I64])}
        random.write()
        return module
    }
}

private impl IrIndexRandomizer
{
    mtd write()
    {
        let b = ref .b
        .isWild = .dice.chance(50)
        .fuel   = b.value(.I64)
        .sum    = b.value(.I64)
        .memory = b.op(.SlotAddress, .I64, b.slot(MemorySize))
        b.emit({op: .MemZero, dst: NoValue, a: .memory, imm: MemorySize})
        b.copy(.fuel, b.integer(.I64, 0))
        b.copy(.sum, 0)
        .fixed[0] = .isWild ? b.op(.Truncate, .I32, 1) : b.op(.And, .I32, b.op(.Truncate, .I32, 1), b.integer(.I32, 7))
        .fixed[1] = b.integer(.I32, .dice.below(9))
        .outer    = .newCounter()
        .inner    = .newCounter()
        b.copy(.inner.value, .begin(.inner.type))

        let done = b.addBlock()
        .loop(ref .outer, done)
        {
            // Sometimes the counter goes on from where it was, or the loop is entered from two places.
            let from = .dice.below(10)
            if from == 0
            {
                let other = b.addBlock()
                let next  = b.addBlock()
                b.branch(b.op(.Eq, .outer.type, .outer.value, b.integer(.outer.type, 3)), other, next)
                b.begin(other)
                b.copy(.inner.value, .begin(.inner.type))
                b.jump(next)
                b.begin(next)
            }
            else if from != 1
            {
                b.copy(.inner.value, .begin(.inner.type))
            }

            .statement()
            let after = b.addBlock()
            .loop(ref .inner, after)
            {
                for _ in .dice.below(3) + 1
                {
                    .statement()
                }
            }

            .statement()
        }

        .statement()
        b.ret(.sum)
    }

    mtd newCounter()->IrCounter
    {
        let type: IrType = .dice.chance(75) ? .I32 : .I64
        let value        = .b.value(type)
        .b.copy(value, .begin(type))
        let limit = .isWild ? .begin(type) : .b.integer(type, .dice.below(12) + 1)
        return IrCounter{type, value, limit, cast(s64, .dice.below(4)) + 1, .last}
    }

    // Returns the first value of a counter.
    mtd begin(type: IrType)->u32
    {
        if not .isWild
        {
            return .b.integer(type, .dice.below(4))
        }

        if .dice.chance(15)
        {
            return type == .I64 ? 2 : .b.op(.Truncate, .I32, 2)
        }

        // A loop is short when it ends where it starts.
        .last = .dice.chance(50) ? .last + .dice.below(12) : .dice.pick(NearWrap) + .dice.below(8) - 4
        return .b.integer(type, .last)
    }

    // Writes a loop that tests its counter first, last or in its middle, and goes on in `done`.
    //
    // The last block of a loop left from its middle ends with a jump.
    #[Swag.Macro]
    mtd loop(counter: *IrCounter, done: u32, stmt: #code)
    {
        let writer  = ref .b
        let isFirst = .dice.chance(40)
        let isSplit = not isFirst and .dice.chance(35)
        let body    = writer.addBlock()
        let head    = isFirst ? writer.addBlock() : body
        let test    = .dice.pick([IrOp.LtU, .LtU, .LtS, .LtS, .LeU, .LeS, .Ne])
        writer.jump(head)
        if isFirst
        {
            writer.begin(head)
            writer.branch(writer.op(test, counter.type, counter.value, counter.limit), body, done)
        }

        writer.begin(body)
        let burnsLast = isSplit and .dice.chance(60)
        if not burnsLast
        {
            let next = writer.addBlock()
            .burn(done, next)
            writer.begin(next)
        }

        #inject(stmt)
        if isSplit
        {
            let rest = writer.addBlock()
            writer.branch(writer.op(test, counter.type, counter.value, counter.limit), rest, done)
            writer.begin(rest)
            if burnsLast
            {
                let next = writer.addBlock()
                .burn(done, next)
                writer.begin(next)
            }
        }

        let old  = writer.value(counter.type)
        let kept = not .isWild and .dice.chance(30) ? .address() : NoValue
        writer.copy(old, counter.value)
        writer.copy(counter.value, writer.op(.Add, counter.type, counter.value, writer.integer(counter.type, counter.step)))
        if kept != NoValue
        {
            .access(kept)
        }
        else if .dice.chance(30)
        {
            .statement()
        }

        if isFirst or isSplit
        {
            writer.jump(head)
        }
        else
        {
            let tested = .dice.chance(80) ? counter.value : old
            writer.branch(writer.op(test, counter.type, tested, counter.limit), body, done)
        }

        writer.begin(done)
    }

    // Leaves for `done` after too many turns.
    mtd burn(done, next: u32)
    {
        let b = ref .b
        b.copy(.fuel, b.op(.Add, .I64, .fuel, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, b.integer(.I64, MostTurns), .fuel), done, next)
    }

    mtd statement()
    {
        let b = ref .b
        if not .isWild
        {
            .access(.address())
            return
        }

        b.copy(.sum, b.op(.Add, .I64, b.op(.Mul, .I64, .sum, b.integer(.I64, 31)), .index(3)))
    }

    mtd address()->u32
    {
        let b = ref .b

        // The greatest index is 27 times the most turns, times 4.
        let scale   = 1_u64 << .dice.below(3)
        let scaled  = b.op(.Mul, .I64, .index(3), b.integer(.I64, scale))
        let isAfter = .dice.chance(50)
        return b.op(.Add, .I64, isAfter ? .memory : scaled, isAfter ? scaled : .memory)
    }

    mtd access(address: u32)
    {
        let b = ref .b
        if .dice.chance(40)
        {
            b.store(.I32, address, b.op(.Truncate, .I32, .sum), .dice.below(4) * 4)
        }

        let found = b.op(.Load, .I32, address, imm: .dice.below(4) * 4)
        b.copy(.sum, b.op(.Add, .I64, b.op(.Mul, .I64, .sum, b.integer(.I64, 31)), b.op(.ExtendU, .I64, found)))
    }

    // Returns an index of 64 bits, computed on 32 bits as far as it can.
    mtd index(depth: u32)->u32
    {
        let b = ref .b
        if .dice.chance(20)
        {
            return b.op(.Add, .I64, .widened(.outer.value, .outer.type), .widened(.inner.value, .inner.type))
        }

        let part = .isWild and .dice.chance(50) ? .nearWrap() : .part(depth)
        return b.op(.dice.chance(75) ? .ExtendU : .ExtendS, .I64, part)
    }

    mtd widened(value: u32, type: IrType)->u32 => type == .I64 ? value : .b.op(.ExtendU, .I64, value)
    mtd narrow(value: u32, type: IrType)->u32  => type == .I32 ? value : .b.op(.Truncate, .I32, value)

    // Returns a sum or a product that wraps, or almost, when a counter gets where its loop ends.
    mtd nearWrap()->u32
    {
        const Wrap = 0x1_0000_0000_s64

        let b       = ref .b
        let counter = .dice.chance(70) ? .inner : .outer
        let value   = .narrow(counter.value, counter.type)
        let near    = cast(s64, .dice.below(9)) - 4
        let edge    = counter.edge & 0xFFFF_FFFF
        if edge and .dice.chance(25)
        {
            return b.op(.Mul, .I32, value, b.integer(.I32, (Wrap / edge + near / 4) & 0xFFFF_FFFF))
        }

        // The extension of a signed index changes at half the way.
        let wrap = .dice.chance(75) ? Wrap : Wrap / 2
        return b.op(.Add, .I32, value, b.integer(.I32, (wrap - edge + near) & 0xFFFF_FFFF))
    }

    mtd part(depth: u32)->u32
    {
        let b = ref .b
        if not depth or .dice.chance(20)
        {
            switch .dice.below(4)
            {
            case 0:  return .narrow(.outer.value, .outer.type)
            case 1:  return .fixed[.dice.below(2)]
            default: return .narrow(.inner.value, .inner.type)
            }
        }

        switch .dice.below(6)
        {
        case 0, 1, 2:
            let left = .part(depth - 1)
            return b.op(.Add, .I32, left, .part(depth - 1))

        case 3:
            return b.op(.Mul, .I32, .part(depth - 1), b.integer(.I32, .dice.below(.isWild ? 90 : 4)))

        case 4:
            return b.op(.Shl, .I32, .part(depth - 1), b.integer(.I32, .dice.below(.isWild ? 20 : 2)))

        default:
            let isDivided = .dice.chance(50)
            return b.op(isDivided ? .DivU : .RemU, .I32, .part(depth - 1), b.integer(.I32, .dice.below(9) + 1))
        }
    }
}
