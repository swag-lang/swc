#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results
#global #[Swag.StrictSafety]

using Core

#[Swag.CallingConvention(.C)]
private alias Loop = func(*const void, *void, u64)->u64

// What each iteration does with `value`, the element of `from`, and `old`, the element of `into`.
private enum Shape
{
    Store          // if value < old { old = value }
    LongStore      // The same with 64-bit elements
    BothStores     // if value < 3 { old = value } else { old = old + 1 }
    TwoTests       // if value > 0 and (value & 1) == 0 { total += value }
    EitherTest     // if value < 0 or value > 9 { total += value }
    BothTotals     // if value < 3 { total += value } else { total -= 1 }
    LateTotal      // total += value; if value < 3 { total += 5 }
    Before         // if index { old = the element of `from` before value }
    Wrap           // if index < 5 { total += index - 1 }, which has 32 bits without a sign
    Grown          // The index grows first; if index < 7 { total += value }
    WordStore      // The same as `Store` with 16-bit elements
    Quotient       // if value { total += 1000 / value }
    FloatTotal     // if value < 3 { total += value } with 32-bit floats
}

// Returns the shapes that work on vectors.
private func isWide(shape: Shape)->bool => shape < .WordStore

private func elementType(shape: Shape)->IrType
{
    switch shape
    {
    case .LongStore:  return .I64
    case .WordStore:  return .I16
    case .FloatTotal: return .F32
    default:          return .I32
    }
}

// Writes `loop(from, into, count)`, which returns a total.
private func buildShape(module: *IrModule, shape: Shape)
{
    let type  = elementType(shape)
    let size  = type == .I64 ? 8 : type == .I16 ? 2 : 4
    let sum   = type == .F32 ? IrType.F32 : .I64
    let isLow = shape == .Before or shape == .Wrap
    var b     = IrWriter.start(module, "loop", .I64, [.I64, .I64, .I64])
    let index = b.value(.I64)
    let total = b.value(sum)
    b.copy(index, b.integer(.I64, 0))
    b.copy(total, sum == .F32 ? b.float32(0) : b.integer(.I64, 0))

    // A limit of 32 bits is enough to know that `index - 1` does not wrap.
    let limit = isLow ? b.op(.ExtendU, .I64, b.op(.Truncate, .I32, 2)) : 2
    let loop  = b.addBlock()
    let yes   = b.addBlock()
    let no    = b.addBlock()
    let latch = b.addBlock()
    let done  = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let offset = b.op(.Mul, .I64, index, b.integer(.I64, size))
    let from   = b.op(.Add, .I64, 0, offset)
    let into   = b.op(.Add, .I64, 1, offset)
    let value  = b.op(.Load, type, from)
    let three  = type == .F32 ? b.float32(3) : b.integer(type, 3)
    if shape == .Grown
    {
        b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    }

    switch shape
    {
    case .Store, .LongStore, .WordStore:
        b.branch(b.op(.LtS, type, value, b.op(.Load, type, into)), yes, latch)
        b.begin(yes)
        b.store(type, into, value)

    case .BothStores:
        b.branch(b.op(.LtS, type, value, three), yes, no)
        b.begin(yes)
        b.store(type, into, value)

    case .TwoTests, .EitherTest:
        let second = b.addBlock()
        let zero   = b.integer(type, 0)
        if shape == .TwoTests
        {
            b.branch(b.op(.LtS, type, zero, value), second, latch)
            b.begin(second)
            b.branch(b.op(.Eq, type, b.op(.And, type, value, b.integer(type, 1)), zero), yes, latch)
        }
        else
        {
            b.branch(b.op(.LtS, type, value, zero), yes, second)
            b.begin(second)
            b.branch(b.op(.LtS, type, b.integer(type, 9), value), yes, latch)
        }

        b.begin(yes)
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendS, .I64, value)))

    case .BothTotals, .LateTotal:
        let next = b.op(.Add, .I64, total, b.op(.ExtendS, .I64, value))
        b.branch(b.op(.LtS, type, value, three), yes, no)
        b.begin(yes)
        b.copy(total, shape == .LateTotal ? b.op(.Add, .I64, next, b.integer(.I64, 5)) : next)
        b.jump(latch)
        b.begin(no)
        b.copy(total, shape == .LateTotal ? next : b.op(.Sub, .I64, total, b.integer(.I64, 1)))

    case .Before, .Wrap:
        let number = b.op(.Truncate, .I32, index)
        let test   = shape == .Before ? b.op(.Ne, .I32, number, b.integer(.I32, 0)) : b.op(.LtU, .I32, number, b.integer(.I32, 5))
        b.branch(test, yes, latch)
        b.begin(yes)
        let before = b.op(.ExtendU, .I64, b.op(.Sub, .I32, number, b.integer(.I32, 1)))
        if shape == .Wrap
        {
            b.copy(total, b.op(.Add, .I64, total, before))
        }
        else
        {
            let place = b.op(.Mul, .I64, before, b.integer(.I64, 4))
            b.store(type, into, b.op(.Load, type, b.op(.Add, .I64, 0, place)))
        }

    case .Grown:
        b.branch(b.op(.LtS, .I64, index, b.integer(.I64, 7)), yes, latch)
        b.begin(yes)
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendS, .I64, value)))

    case .Quotient:
        b.branch(b.op(.Ne, type, value, b.integer(type, 0)), yes, latch)
        b.begin(yes)
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendS, .I64, b.op(.DivS, type, b.integer(type, 1000), value))))

    case .FloatTotal:
        b.branch(b.op(.LtF, type, value, three), yes, latch)
        b.begin(yes)
        b.copy(total, b.op(.AddF, .F32, total, value))
    }

    b.jump(latch)
    if shape != .BothTotals and shape != .LateTotal
    {
        // Only one shape comes here.
        b.begin(no)
        b.store(type, into, type == .F32 ? value : b.op(.Add, type, b.op(.Load, type, into), b.integer(type, 1)))
        b.jump(latch)
    }

    b.begin(latch)
    if shape != .Grown
    {
        b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    }

    b.branch(b.op(.LtU, .I64, index, limit), loop, done)
    b.begin(done)
    b.ret(sum == .F32 ? b.op(.ExtendU, .I64, b.op(.BitCast, .I32, total)) : total)
}

// Several steps of vectors and every number of iterations left.
private const Count = 100_u64

// Compares the loop, on elements of type `T`, with what its shape says.
private func checkShape!{T}(shape: Shape, loop: Loop)
{
    const Guard = cast(T, 77)

    var from: [Count] T
    for i in Count
    {
        from[i] = cast(T, cast(s32, (i * 37 + 11) % 23) - 9)
    }

    for count in 1_u64 until Count
    {
        var into, wanted: [Count] T
        for i in Count
        {
            into[i]   = i < count ? cast(T, cast(s32, (i + 3) % 7) - 3) : Guard
            wanted[i] = into[i]
        }

        var total: u64
        for i in count
        {
            let value = cast(s64, from[i])
            let old   = cast(s64, wanted[i])
            switch shape
            {
            case .Store, .LongStore, .WordStore: wanted[i] = cast(T, Math.min(value, old))
            case .BothStores: wanted[i] = cast(T, value < 3 ? value : old + 1)
            case .TwoTests:   total += #wrap cast #bit(u64, value > 0 and (value & 1) == 0 ? value : 0)
            case .EitherTest: total += #wrap cast #bit(u64, value < 0 or value > 9 ? value : 0)
            case .BothTotals: total += #wrap cast #bit(u64, value < 3 ? value : -1)
            case .LateTotal:  total += #wrap cast #bit(u64, value < 3 ? value + 5 : value)
            case .Before:     wanted[i] = i ? from[i - 1] : wanted[i]
            case .Wrap:       total += i < 5 ? cast #wrap(u32, i - #wrap 1) : 0
            case .Grown:      total += #wrap cast #bit(u64, i + 1 < 7 ? value : 0)
            case .Quotient:   total += #wrap cast #bit(u64, value ? 1000 / value : 0)
            default:          break
            }
        }

        let result = loop(ref from, ref into, count)
        Swag.require(result == total, Format.toString("shape % count %", shape, count).toString())
        for i in Count
        {
            Swag.require(into[i] == wanted[i], Format.toString("shape % count % element %", shape, count, i).toString())
        }
    }

    // Empty masks before and after a single active lane must skip only their own store.
    if shape == .Store or shape == .LongStore
    {
        for active in Count
        {
            var into: [Count] T
            for i in Count
            {
                from[i] = i == active ? cast(T, -1) : Guard
            }

            discard loop(ref from, ref into, Count - 1)
            for i in Count
            {
                Swag.require(into[i] == (i == active and i < Count - 1 ? cast(T, -1) : 0))
            }
        }
    }
}

// The iterations of a loop with conditions work on vectors when what they skip can be masked.
#test
{
    for shape in Shape
    {
        var module: IrModule
        buildShape(ref module, shape)
        Swag.require(verifyModule(ref module).isValid(), Format.toString("shape %", shape).toString())

        let body = bodyOf(ref module)
        Swag.require((body.vectorLoops.count > 0) == isWide(shape), Format.toString("shape %", shape).toString())

        // Never write back what an iteration did not write: another thread may, or the memory is read-only.
        var masked: u32
        for op in body.vectorOps where op.shape == .Store and op.c != Swag.U32.Max
        {
            masked += 1
        }

        let isMasked = shape == .Store or shape == .LongStore or shape == .BothStores or shape == .Before
        Swag.require((masked > 0) == isMasked, Format.toString("shape %", shape).toString())

        let program = expect JitProgram.compile(ref module)
        var loop: Loop
        #[Swag.Trusted("IrWriter emits loop with the Loop signature and C calling convention")]
        {
            loop = cast(Loop, program.address(0))
        }
        switch elementType(shape)
        {
        case .I64: checkShape!{s64}(shape, loop)
        case .I16: checkShape!{s16}(shape, loop)
        case .I32: checkShape!{s32}(shape, loop)
        default:   break
        }
    }
}

#[Swag.CallingConvention(.C)]
private alias CheckedChain = func(s64, s64)->s64

// Many checked additions in a row share two distant traps. Each addition
// must still reach the right source position, including after a prior trap.
#test
{
    const Steps = 48_u32
    var module: IrModule
    var b = IrWriter.start(ref module, "checked", .I64, [.I64, .I64])
    var steps:  [Steps] u32
    for ref block in steps
    {
        deref block = b.addBlock()
    }

    let even  = b.addBlock()
    let odd   = b.addBlock()
    var value = 0_u32
    for next, i in steps
    {
        let sum   = b.op(.Add, .I64, value, 1)
        let left  = b.op(.Xor, .I64, value, sum)
        let right = b.op(.Xor, .I64, 1, sum)
        let lost  = b.op(.LtS, .I64, b.op(.And, .I64, left, right), b.integer(.I64, 0))
        b.branch(lost, i & 1 ? odd : even, next)
        b.begin(next)
        value = sum
    }

    b.ret(value)
    for block, i in [even, odd]
    {
        b.begin(block)
        b.trap(.Overflow)
        b.function().code.backPtr().position = 100 + cast(u32, i)
    }

    Swag.require(verifyModule(ref module).isValid())
    let program = expect JitProgram.compile(ref module)

    // A short JO to a long JO must occur in this chain.
    let code  = machineCodeOf(ref program)
    var found = false
    for i in Swag.min(code.count - 1, 192_u64) where code[i] == 0x70 and code[i + 1] >= 128
    {
        let back = 256_u64 - code[i + 1]
        if back <= i + 2 and code[i + 2 - back] == 0x0F and code[i + 3 - back] == 0x80
        {
            found = true
            break
        }
    }

    Swag.require(found)
    var run: CheckedChain
    #[Swag.Trusted("IrWriter emits checked with the CheckedChain signature and C calling convention")]
    {
        run = cast(CheckedChain, program.address(0))
    }
    for i in Steps
    {
        Swag.require(run(Swag.S64.Max - cast(s64, i), 1) == 0)
        let trap = program.trap()
        Swag.require(trap.reason == .Trap and trap.code == .Overflow and trap.position == 100 + (i & 1))
        Swag.require(run(0, 1) == Steps and program.trap().reason == .None)
    }
}

// Two masked stores share their condition. Arithmetic between the stores
// cannot disappear when the total after the second store still reads it.
#test
{
    const Count = 128_u64
    for reused in [false, true]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "pair", .I32, [.I64, .I64, .I64])
        let zero  = b.integer(.I32, 0)
        let total = b.value(.I32)
        b.copy(total, zero)
        let {index, loop, done} = b.beginTurns()
        let store  = b.addBlock()
        let step   = b.addBlock()
        let offset = b.op(.Shl, .I64, index, b.integer(.I64, 2))
        let from   = b.op(.Add, .I64, 0, offset)
        let into   = b.op(.Add, .I64, 1, offset)
        let value  = b.op(.Load, .I32, from)
        b.branch(b.op(.LtS, .I32, value, zero), store, step)
        b.begin(store)
        b.store(.I32, into, value)
        let next = b.op(.Add, .I32, value, b.integer(.I32, 17))
        b.store(.I32, into, next, Count * 4)
        if reused
        {
            b.copy(total, b.op(.Add, .I32, total, next))
        }

        b.jump(step)
        b.begin(step)
        b.nextTurn(index, 2, loop, done)
        b.ret(total)
        requireValid(ref module)
        let variant = compileVariant(ref module, 0)

        // VPTEST on a low or a high vector register.
        let joined = holdsMark(ref variant.program, 0x177D_42C4) or holdsMark(ref variant.program, 0x177D_E2C4)
        Swag.require(joined != reused, Format.toString("mask % total %", joined, reused).toString())
        for width in [0_u64, 1, 4, 8, 15, 16]
        {
            var input: [Count] s32
            for i in Count
            {
                input[i] = (i & 15) < width ? -cast(s32, i) - 1 : cast(s32, i)
            }

            for length in 1_u64 to Count
            {
                var wanted, output: [2 * Count] s32
                var sum: s32
                for i in length where input[i] < 0
                {
                    wanted[i]         = input[i]
                    wanted[Count + i] = input[i] + 17
                    if reused
                    {
                        sum += input[i] + 17
                    }
                }

                let actual = variant.call(0, cast(u64, ref input[0]), cast(u64, ref output[0]), length, 0)
                Swag.require(cast #wrap(s32, actual) == sum and not Memory.compare(ref output, ref wanted, #sizeof(#typeof(output))))
            }
        }
    }
}
