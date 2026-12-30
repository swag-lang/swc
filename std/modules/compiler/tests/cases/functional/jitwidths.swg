#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results
#global private

using Core

// Loops between elements of two widths, on every length that a vector loop starts, ends or leaves to
// the scalar one, at any address and with arrays that overlap.

const Longest   = 40_u64
const PoolBytes = 2200_u64

// Reads `type` at `memory + from`, transforms it, and writes the result at `memory + into`.
struct WidthCase
{
    read:     IrType     // In memory, before
    type:     IrType     // Of the lanes
    written:  IrType     // In memory, after
    isSigned: bool       // The extension keeps the sign
    op:       IrOp
    operand:  u64
}

// Writes `for i < count: into[i] = narrow(extend(from[i]) op operand)`, with parameters `from`, `into`
// and `count`.
func addWidthLoop(module: *IrModule, it: WidthCase)
{
    var b     = IrWriter.start(module, "loop", .I64, [.I64, .I64, .I64])
    let i     = b.value(.I64)
    let loop  = b.addBlock()
    let begin = b.addBlock()
    let done  = b.addBlock()
    b.copy(i, b.integer(.I64, 0))
    b.branch(b.op(.Ne, .I64, 2, b.integer(.I64, 0)), begin, done)
    b.begin(begin)
    b.jump(loop)
    b.begin(loop)

    func place(b: *IrWriter, base, index: u32, type: IrType)->u32
    {
        return b.op(.Add, .I64, base, b.op(.Shl, .I64, index, b.integer(.I64, cast(s64, Math.trailingZeros(cast(u64, sizeOf(type)))))))
    }

    var value = b.op(.Load, it.read, place(ref b, 0, i, it.read))
    if it.read != it.type
    {
        value = b.op(it.isSigned ? .ExtendS : .ExtendU, it.type, value)
    }

    if it.op != .Nop
    {
        value = b.op(it.op, it.type, value, b.op(.Const, it.type, imm: it.operand))
    }

    if it.written != it.type
    {
        value = b.op(.Truncate, it.written, value)
    }

    b.store(it.written, place(ref b, 1, i, it.written), value)
    b.nextTurn(i, 2, loop, done)
    b.ret(i)
}

func readBytes(bytes: [..] const u8, at: u64, size: u32)->u64
{
    var result: u64
    for i in size
    {
        result |= cast(u64, bytes[at + i]) << (i * 8)
    }

    return result
}

// Does in order what the loop states.
func runWidthLoop(bytes: [..] u8, it: WidthCase, from, into, count: u64)
{
    for i in count
    {
        let size = sizeOf(it.read)
        var bits = readBytes(bytes, from + i * size, size)
        if it.isSigned
        {
            bits = cast #bit (u64, signedOf(bits, it.read)) & maskOf(it.type)
        }

        if it.op != .Nop
        {
            bits = compute(it.op, it.type, it.type, bits, it.operand) & maskOf(it.type)
        }

        for k in sizeOf(it.written)
        {
            bytes[into + i * sizeOf(it.written) + k] = cast(u8, (bits >> (k * 8)) & 0xFF)
        }
    }
}

// Runs every case at places that are apart, that touch and that overlap.
func checkWidthLoops(cases: [..] const WidthCase)
{
    var module: IrModule
    for it in cases
    {
        addWidthLoop(ref module, it)
    }

    Swag.require(verifyModule(ref module).isValid())
    var places: Array!{struct {from: u64, into: u64}}
    places.add({16_u64, 1200_u64})
    places.add({1211_u64, 23_u64})
    for distance in [1_u64, 2, 4, 7, 8, 16, 31, 32, 33, 64, 100]
    {
        places.add({1000_u64, 1000_u64 + distance})
        places.add({1000_u64 + distance, 1000_u64})
    }

    var counts: Array!{u64}
    for i in Longest + 1
    {
        counts.add(i)
    }

    // A step takes up to 64 bytes.
    counts.add([63_u64, 64, 65, 66, 70, 97])
    var pool: [PoolBytes] u8
    for i in PoolBytes
    {
        pool[i] = cast(u8, ((i * 0x9E37) >> 7) & 0xFF)
    }

    for v in [0_u32, VariantCount - 1]
    {
        let variant = compileVariant(ref module, v)
        for it, index in cases
        {
            for place in places
            {
                for count in counts
                {
                    var bytes  = pool
                    var wanted = pool
                    runWidthLoop(wanted, it, place.from, place.into, count)
                    let base = cast(u64, ref bytes[0])
                    discard variant.call(cast(u32, index), base + place.from, base + place.into, count, 0)
                    Swag.require(not Memory.compare(ref bytes, ref wanted, PoolBytes))
                }
            }
        }
    }
}

// Every pair of widths: read narrow or not, compute, write narrow or not.
#test
{
    const Types = [IrType.I8, .I16, .I32, .I64]
    var cases: Array!{WidthCase}
    for type in Types
    {
        for read in Types where read <= type
        {
            for written in Types where written <= type
            {
                for isSigned in [false, true]
                {
                    cases.add(WidthCase{read: read, type: type, written: written, isSigned: isSigned, op: .Xor, operand: 0x1234_5678_9ABC_DEF1 & maskOf(type)})
                    cases.add(WidthCase{read: read, type: type, written: written, isSigned: isSigned, op: .ShrU, operand: 3})
                    cases.add(WidthCase{read: read, type: type, written: written, isSigned: isSigned, op: .Nop, operand: 0})
                }
            }
        }
    }

    checkWidthLoops(cases.toSlice())
}

// Divides by a constant what is next to its multiples and to the limits of the type.
#test
{
    const Count = 96_u32
    for type in [IrType.I16, .I32]
    {
        let size = sizeOf(type)
        let top  = 1_u64 << (size * 8 - 1)
        var divisors: Array!{u64}
        divisors.add([2_u64, 3, 5, 6, 7, 9, 10, 11, 12, 14, 25, 28, 100, 125, 641, 1000, 32767, top - 1, top, top + 1])
        for i in divisors.count
        {
            divisors.add((0 - #wrap divisors[i]) & maskOf(type))
        }

        var module: IrModule
        for divisor in divisors
        {
            for op in [IrOp.DivS, .DivU, .RemS, .RemU]
            {
                addWidthLoop(ref module, WidthCase{read: type, type: type, written: type, op: op, operand: divisor})
            }
        }

        Swag.require(verifyModule(ref module).isValid())
        for v in [0_u32, VariantCount - 1]
        {
            let variant = compileVariant(ref module, v)
            var index   = 0_u32
            for divisor in divisors
            {
                var values: [Count] u64
                for i in Count
                {
                    // Around multiples of the divisor, then around the limits.
                    let around = i % 3
                    let start  = i < 60 ? divisor * #wrap (cast(u64, i / 3) * 0x0101) : i < 78 ? cast(u64, i / 3) * (top >> 3) : top >> (i / 3 - 26)
                    values[i] = (start + #wrap around - #wrap 1) & maskOf(type)
                }

                for op in [IrOp.DivS, .DivU, .RemS, .RemU]
                {
                    var input, output: [Count * 4] u8
                    for i in Count
                    {
                        Memory.copy(ref input[i * size], ref values[i], size)
                    }

                    discard variant.call(index, cast(u64, ref input[0]), cast(u64, ref output[0]), Count, 0)
                    for i in Count
                    {
                        let wanted = compute(op, type, type, values[i], divisor) & maskOf(type)
                        Swag.require(readBytes(output, i * size, size) == wanted, Format.toString("% %: % and %", op, type, values[i], divisor))
                    }

                    index += 1
                }
            }
        }
    }
}

// Reads the low half of a value on the stack, then the whole value, when the place has also been read whole for a half.
#test
{
    var module: IrModule
    var b    = IrWriter.start(ref module, "halves", .I64, [.I64, .I64, .I64])
    let half = b.value(.I32)
    let sum  = b.value(.I64)
    let yes  = b.addBlock()
    let no   = b.addBlock()
    let end  = b.addBlock()
    let last = b.op(.Load, .I32, 2)
    b.copy(half, last)
    let first = b.op(.ExtendU, .I64, last)
    b.branch(b.op(.LtU, .I64, 0, first), yes, no)
    b.begin(yes)
    let whole = b.op(.Mul, .I64, 0, b.integer(.I64, 0x1_0000_0001))
    b.emit(IrInst{op: .Truncate, type: .I32, dst: half, a: whole, b: NoValue})
    b.copy(sum, b.op(.Xor, .I64, whole, 1))
    b.jump(end)
    b.begin(no)
    b.copy(sum, b.op(.Mul, .I64, first, b.integer(.I64, 5)))
    b.jump(end)
    b.begin(end)
    let wide = b.op(.ExtendU, .I64, half)
    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), wide))
    Swag.require(verifyModule(ref module).isValid())
    for v in VariantCount
    {
        let variant = compileVariant(ref module, v)
        for i in 10_u64
        {
            var kept   = 5_u32
            let isLess = i < kept
            let sum64  = isLess ? (i * 0x1_0000_0001) ^ 77 : 25
            let wanted = sum64 * 31 + (isLess ? i : 5)
            Swag.require(variant.call(0, i, 77, cast(u64, ref kept), 0) == wanted, Format.toString("variant % value %", v, i))
        }
    }
}

// The final vector can repeat a turn only when none of the earlier stores has changed
// any of the three bytes read there. The first read lies between the other two.
#test
{
    var pool: [512] u8
    for i in pool.count
    {
        pool[i] = cast(u8, ((i * 0x9E37) >> 7) & 0xFF)
    }

    for gap in [1_u64, 64]
    {
        for isBack in [false, true]
        {
            var module: IrModule
            var b    = IrWriter.start(ref module, "neighbors", .I64, [.I64, .I64, .I64])
            let i    = b.value(.I64)
            let loop = b.addBlock()
            let done = b.addBlock()
            let zero = b.integer(.I64, 0)
            let one  = b.integer(.I64, 1)
            b.copy(i, zero)
            b.jump(loop)
            b.begin(loop)
            let move   = isBack ? IrOp.Sub : .Add
            let from   = b.op(move, .I64, 0, i)
            let middle = b.op(.Load, .I8, from, imm: gap)
            let left   = b.op(.Load, .I8, from)
            let right  = b.op(.Load, .I8, from, imm: 2 * gap)
            b.store(.I8, b.op(move, .I64, 1, i), b.op(.Xor, .I8, middle, b.op(.Add, .I8, left, right)))
            b.copy(i, b.op(.Add, .I64, i, one))
            b.branch(b.op(.LtU, .I64, i, 2), loop, done)
            b.begin(done)
            b.ret(i)
            requireValid(ref module)
            let body = bodyOf(ref module)
            Swag.require(body.vectorLoops.count == 1)
            var steps = 0
            for ref inst in body.insts where inst.flags & .Vector and inst.form == .Step
            {
                steps += 1
            }

            Swag.require((steps >= 3) == (gap == 1), Format.toString("gap % back % steps %", gap, isBack, steps))
            let compiled = compileVariant(ref module, 0)
            const Counts: [12] u64 = [1, 15, 16, 17, 31, 32, 33, 47, 63, 64, 65, 97]
            for count in Counts
            {
                for into in 80_u64 to 176
                {
                    var wanted = pool
                    for j in count
                    {
                        let k = isBack ? count - 1 - j : j
                        wanted[into + k] = wanted[128 + gap + k] ^ (wanted[128 + k] + #wrap wanted[128 + 2 * gap + k])
                    }

                    var bytes = pool
                    let base  = cast(u64, ref bytes[0]) + (isBack ? count - 1 : 0)
                    Swag.require(compiled.call(0, base + 128, base + into, count, 0) == count)
                    Swag.require(not Memory.compare(ref bytes, ref wanted, 512), Format.toString("back % count % into %", isBack, count, into))
                }
            }
        }
    }
}

// Three bytes or two overlapping words cover a short copy. A store before a load can
// change its input when the destination follows the source by a few bytes.
#test
{
    var module: IrModule
    var b    = IrWriter.start(ref module, "forward", .I64, [.I64, .I64, .I64])
    let {index, loop, done} = b.beginTurns()
    let byte = b.op(.Load, .I8, b.op(.Add, .I64, 0, index))
    b.store(.I8, b.op(.Add, .I64, 1, index), byte)
    b.nextTurn(index, 2, loop, done)
    b.ret(index)
    requireValid(ref module)
    let body  = bodyOf(ref module)
    var words = 0
    for ref inst in body.insts where inst.op == .Store and inst.type == .I32
    {
        words += 1
    }

    Swag.require(words == 2 and body.vectorLoops.count == 1)
    let compiled = compileVariant(ref module, 0)
    var pool: [192] u8
    for i in pool.count
    {
        pool[i] = cast(u8, ((i * 0x9E37) >> 7) & 0xFF)
    }

    // The test follows the body, so even a limit of zero copies one byte.
    for limit in 0_u64 to 97
    {
        let count = Swag.max(limit, 1)
        for into in 0_u64 to 64
        {
            var wanted = pool
            for i in count
            {
                wanted[into + i] = wanted[32 + i]
            }

            var bytes = pool
            let base  = cast(u64, ref bytes[0])
            Swag.require(compiled.call(0, base + 32, base + into, limit, 0) == count)
            Swag.require(not Memory.compare(ref bytes, ref wanted, pool.count), Format.toString("count % into %", count, into))
        }
    }
}

// A checked negation must keep its original overflow site at either width.
#test
{
    const Position = 137_u32
    for type in [IrType.I32, IrType.I64]
    {
        var module: IrModule
        var b = IrWriter.start(ref module, "negate", .I64, [type])
        let safe = b.addBlock()
        let stop = b.addBlock()
        let most = maskOf(type) >> 1
        let min  = b.integer(type, cast #bit(s64, most + 1))
        b.branch(b.op(.Eq, type, 0, min), stop, safe)
        b.begin(safe)
        let negative = b.op(.Neg, type, 0)
        b.ret(type == .I32 ? b.op(.ExtendS, .I64, negative) : negative)
        b.begin(stop)
        b.emit({op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Overflow), position: Position})
        requireValid(ref module)

        let body = bodyOf(ref module)
        var fused = false
        for ref inst in body.insts where inst.op == .Ne and inst.form == .Overflow
        {
            fused = true
        }

        Swag.require(fused)
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            for input in [0_u64, 1, most, maskOf(type)]
            {
                let expected = cast #bit(u64, X64.signExtend(type, 0_u64 - #wrap input))
                Swag.require(compiled.call(0, input, 0, 0, 0) == expected)
                Swag.require(compiled.program.trap().reason == .None)
            }

            discard compiled.call(0, most + 1, 0, 0, 0)
            let error = compiled.program.trap()
            Swag.require(error.reason == .Trap and error.code == .Overflow and error.position == Position)
        }
    }
}

// A load can leave a register when it spans other arithmetic. A store
// between the load and sum still leaves the original word in the sum.
#test
{
    const Position = 139_u32
    for type in [IrType.I32, IrType.I64]
    {
        for mode in 3
        {
            let overwrites = mode == 2
            let spansWork  = mode != 0
            var module: IrModule
            var b = IrWriter.start(ref module, "sum", .I64, [.I64, type, type, type])
            let stop = b.addBlock()
            let done = b.addBlock()
            let take = b.op(.Load, type, 0)
            if overwrites
            {
                b.store(type, 0, 3)
            }

            let operand = spansWork ? b.op(.And, type, b.op(.Mul, type, 1, 1), 2) : 1_u32
            let sum     = b.op(.Add, type, take, operand)
            let left    = b.op(.Xor, type, take, sum)
            let right   = b.op(.Xor, type, operand, sum)
            let both    = b.op(.And, type, left, right)
            b.branch(b.op(.LtS, type, both, b.integer(type, 0)), stop, done)
            b.begin(stop)
            b.emit({op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Overflow), position: Position})
            b.begin(done)
            b.ret(type == .I32 ? b.op(.ExtendS, .I64, sum) : sum)
            requireValid(ref module)

            let body = bodyOf(ref module)
            var fused, memory: bool
            for ref inst in body.insts where inst.op == .Add and inst.form == .Checked
            {
                fused  = true
                memory = (inst.flags & .MemB) != .Zero
            }

            Swag.require(fused and memory == (spansWork and not overwrites))
            for variant in VariantCount
            {
                let compiled = compileVariant(ref module, variant)
                let most = maskOf(type) >> 1
                var word = most - 1
                let pointer = cast(u64, ref word)
                Swag.require(compiled.call(0, pointer, 1, maskOf(type), 3) == most)
                Swag.require(compiled.program.trap().reason == .None)
                Swag.require(word == (overwrites ? 3 : most - 1))
                word = most
                discard compiled.call(0, pointer, 1, maskOf(type), 3)
                let trapped = compiled.program.trap()
                Swag.require(trapped.reason == .Trap and trapped.code == .Overflow and trapped.position == Position)
                Swag.require(word == (overwrites ? 3 : most))
            }
        }
    }
}
