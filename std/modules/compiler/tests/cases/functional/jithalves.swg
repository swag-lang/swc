#global #[Swag.StrictSafety]
#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

using Core

// Loops whose reads vectors only take in pieces: two iterations read the same element, or each one reads some bytes of
// an element of eight.

#[Swag.CallingConvention(.C)]
private alias Loop = func(*const void, *void, s64, s64)

private const Bytes = 4096

// Tells what one iteration does.
private struct HalvedWork
{
    index:       IrType     // Type of the counter
    from:        IrType     // Type of an element that is read
    into:        IrType     // Type of an element that is written
    isSigned:    bool       // The counter, its half and their extension
    isWideSign:  bool       // The element that is read is extended with its sign
    offset:      s64        // Added to the half
    isFar:       bool       // The offset is in the address, and not in the half
    isScaledLow: bool       // The half is scaled before it becomes an address
    weight:      u64        // Of the element
    addsHalf:    bool       // The half itself is a part of what is written
    shift:       u32        // The counter grows by one, but starts that much further than the place to write
}

private func drawWork(dice: *IrDice)->HalvedWork
{
    let into = dice.pick([IrType.I8, .I16, .I32, .I64])
    var from = dice.pick([IrType.I8, .I16, .I32, .I64])
    if sizeOf(from) > sizeOf(into)
    {
        from = into
    }

    return HalvedWork{
        index: dice.pick([IrType.I32, .I64]),
        from: from,
        into: into,
        isSigned: dice.chance(50),
        isWideSign: dice.chance(30),
        offset: cast(s64, dice.below(5)),
        isFar: dice.chance(50),
        isScaledLow: dice.chance(30),
        weight: dice.pick([1_u64, 1, 3, 250]),
        addsHalf: dice.chance(25),
        shift: dice.chance(30) ? dice.below(5) : 0}
}

// Writes `loop(from, into, start, end)`.
private func buildHalved(module: *IrModule, work: HalvedWork)
{
    var b       = IrWriter.start(module, "loop", .Void, [.I64, .I64, .I64, .I64])
    let type    = work.index
    let index   = b.value(type)
    let end     = type == .I64 ? 3 : b.op(.Truncate, type, 3)
    let loop    = b.addBlock()
    let done    = b.addBlock()
    let compare = work.isSigned ? IrOp.LtS : .LtU
    b.copy(index, type == .I64 ? 2 : b.op(.Truncate, type, 2))
    b.branch(b.op(compare, type, index, end), loop, done)
    b.begin(loop)
    let source = work.shift ? b.op(.Add, type, index, b.integer(type, work.shift)) : index
    var half   = b.op(work.isSigned ? .ShrS : .ShrU, type, source, b.integer(type, 1))
    let number = half
    if not work.isFar
    {
        half = b.op(.Add, type, half, b.integer(type, work.offset))
    }

    let size = cast(s64, sizeOf(work.from))
    if work.isScaledLow
    {
        half = b.op(.Mul, type, half, b.integer(type, size))
    }

    if type == .I32
    {
        half = b.op(work.isSigned ? .ExtendS : .ExtendU, .I64, half)
    }

    if not work.isScaledLow
    {
        half = b.op(.Mul, .I64, half, b.integer(.I64, size))
    }

    let from = b.op(.Add, .I64, 0, half)
    var sum  = b.op(.Load, work.from, from, imm: work.isFar ? cast(u64, work.offset * size) : 0)
    if work.from != work.into
    {
        sum = b.op(work.isWideSign ? .ExtendS : .ExtendU, work.into, sum)
    }

    if work.weight != 1 and work.into != .I64
    {
        sum = b.op(.Mul, work.into, sum, b.integer(work.into, cast(s64, work.weight)))
    }

    if work.addsHalf
    {
        let isNarrow = sizeOf(work.into) < sizeOf(type)
        let isWide   = sizeOf(work.into) > sizeOf(type)
        let part     = isNarrow ? b.op(.Truncate, work.into, number) : isWide ? b.op(.ExtendU, work.into, number) : number
        sum = b.op(.Add, work.into, sum, part)
    }

    let place = type == .I64 ? index : b.op(work.isSigned ? .ExtendS : .ExtendU, .I64, index)
    b.store(work.into, b.op(.Add, .I64, 1, b.op(.Mul, .I64, place, b.integer(.I64, cast(s64, sizeOf(work.into))))), sum)
    b.copy(index, b.op(.Add, type, index, b.integer(type, 1)))
    b.branch(b.op(compare, type, index, end), loop, done)
    b.begin(done)
    b.ret(NoValue)
}

private func readBits(bytes: [..] const u8, at: s64, size: u32)->u64
{
    var bits: u64
    for i in size
    {
        bits |= cast(u64, bytes[at + i]) << (i * 8)
    }

    return bits
}

private func writeBits(bytes: [..] u8, at: s64, size: u32, bits: u64)
{
    for i in size
    {
        bytes[at + i] = cast #wrap(u8, bits >> (i * 8))
    }
}

private func keepSign(bits: u64, size: u32)->u64
{
    let above = 64 - size * 8
    return cast #bit(u64, cast #bit(s64, bits << above) >> above)
}

// Does the same one element at a time, in `bytes`, where the two arrays start at `from` and `into`.
private func runHalved(bytes: [..] u8, from, into, start, end: s64, work: HalvedWork)
{
    var i = start
    while i < end
    {
        let half = (i + work.shift) >> 1
        var bits = readBits(bytes, from + (half + work.offset) * sizeOf(work.from), cast(u32, sizeOf(work.from)))
        if work.isWideSign
        {
            bits = keepSign(bits, cast(u32, sizeOf(work.from)))
        }

        if work.into != .I64
        {
            bits *= work.weight
        }

        if work.addsHalf
        {
            bits += work.index == .I32 ? cast(u64, cast #wrap(u32, half)) : cast #bit(u64, half)
        }

        writeBits(bytes, into + i * sizeOf(work.into), cast(u32, sizeOf(work.into)), bits)
        i += 1
    }

}

private func fill(bytes: [..] u8)
{
    for i in Bytes
    {
        bytes[i] = cast #wrap(u8, i * 167 + (i >> 5))
    }
}

// The elements that two iterations share, from an even number and from an odd one, in arrays that touch or not.
#test
{
    for seed in seedCount(400)
    {
        var dice = IrDice{seed}
        let work = drawWork(ref dice)
        let name = Format.toString("halves, seed %", seed)
        var module: IrModule
        buildHalved(ref module, work)
        Swag.require(verifyModule(ref module).isValid(), name.toString())

        // No instruction multiplies bytes.
        let addsWide = work.addsHalf and not (work.index == .I32 and work.into == .I32)
        let isHard   = work.isWideSign or addsWide or (work.into == .I8 and work.weight != 1)
        Swag.require(countVectorLoops(ref module) == 1 or isHard, name.toString())
        let program = expect JitProgram.compile(ref module)
        for turn in 60_u32
        {
            // A number without a sign starts from zero at least.
            let start    = cast(s64, dice.below(6)) - (work.isSigned ? dice.below(50) : 0)
            let end      = start + dice.below(turn < 30 ? 20_u32 : 150)
            let distance = turn % 3 ? cast(s64, dice.below(1200)) - 600 : 1500
            var bytes, wanted, actual: [Bytes] u8
            fill(bytes[0 until Bytes])
            wanted = bytes
            #[Swag.Trusted("The JIT code reads and writes only the tested ranges within this 4096-byte array, and retains neither pointer")]
            {
                discard cast(Loop, program.address(0))(ref bytes[1000], ref bytes[1000 + distance], start, end)
                actual = bytes
            }
            runHalved(wanted[0 until Bytes], 1000, 1000 + distance, start, end, work)
            Swag.require(actual[0 until Bytes] == wanted[0 until Bytes], Format.toString("turn %, from % to %, distance %", turn, start, end, distance).toString())
        }
    }
}

private const MaxParts = 4

private struct PartsWork
{
    count:   u32
    from:    IrType
    into:    IrType
    offsets: [MaxParts] u32
    weights: [MaxParts] u32
}

// Writes `loop(from, into, start, end)`, which adds up some parts of each element of eight bytes.
private func buildParts(module: *IrModule, work: PartsWork)
{
    var b     = IrWriter.start(module, "loop", .Void, [.I64, .I64, .I64, .I64])
    let index = b.value(.I64)
    b.copy(index, 2)
    let loop = b.addBlock()
    let done = b.addBlock()
    b.branch(b.op(.LtS, .I64, index, 3), loop, done)
    b.begin(loop)
    let from = b.op(.Add, .I64, 0, b.op(.Mul, .I64, index, b.integer(.I64, 8)))
    var sum  = b.integer(.I32, 9)
    for i in work.count
    {
        let part = b.op(.ExtendU, .I32, b.op(.Load, work.from, from, imm: work.offsets[i]))
        sum = b.op(.Add, .I32, sum, b.op(.Mul, .I32, part, b.integer(.I32, work.weights[i])))
    }

    sum = b.op(.ShrU, .I32, sum, b.integer(.I32, 2))
    let place = b.op(.Add, .I64, 1, b.op(.Mul, .I64, index, b.integer(.I64, cast(s64, sizeOf(work.into)))))
    b.store(work.into, place, work.into == .I32 ? sum : b.op(.Truncate, work.into, sum))
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtS, .I64, index, 3), loop, done)
    b.begin(done)
    b.ret(NoValue)
}

// The bytes and the words of elements of eight bytes, in any order.
#test
{
    for seed in seedCount(400)
    {
        var dice = IrDice{seed}
        var work: PartsWork
        work.count = 1 + dice.below(MaxParts)
        work.from  = dice.pick([IrType.I8, .I8, .I16])
        work.into  = dice.pick([IrType.I8, .I16, .I32])
        let size = cast(u32, sizeOf(work.from))
        let base = dice.below(4)
        for i in work.count
        {
            work.offsets[i] = base + dice.below(8 / size) * size
            work.weights[i] = 1 + dice.below(300)
        }

        let name = Format.toString("parts, seed %", seed)
        var module: IrModule
        buildParts(ref module, work)
        Swag.require(countVectorLoops(ref module) == 1, name.toString())
        let program = expect JitProgram.compile(ref module)
        for turn in 40_u32
        {
            let start    = cast(s64, dice.below(6)) - 3
            let end      = start + dice.below(turn < 20 ? 20_u32 : 90)
            let distance = turn % 3 ? cast(s64, dice.below(1200)) - 600 : 1500
            var bytes, wanted, actual: [Bytes] u8
            fill(bytes[0 until Bytes])
            wanted = bytes
            #[Swag.Trusted("The JIT code reads and writes only the tested ranges within this 4096-byte array, and retains neither pointer")]
            {
                discard cast(Loop, program.address(0))(ref bytes[1000], ref bytes[1000 + distance], start, end)
                actual = bytes
            }
            for i in start until end
            {
                var sum = 9_u32
                for k in work.count
                {
                    sum += cast #wrap(u32, readBits(wanted[0 until Bytes], 1000 + i * 8 + work.offsets[k], size)) * work.weights[k]
                }

                writeBits(wanted[0 until Bytes], 1000 + distance + i * sizeOf(work.into), cast(u32, sizeOf(work.into)), sum >> 2)
            }

            Swag.require(actual[0 until Bytes] == wanted[0 until Bytes], Format.toString("turn %, from % to %, distance %", turn, start, end, distance).toString())
        }
    }
}
