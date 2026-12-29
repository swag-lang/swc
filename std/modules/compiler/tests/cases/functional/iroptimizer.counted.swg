#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Compares random nests of loops with their interpretation, and requires that many of them disappear.
#test
{
    let seeds = seedCount(120)
    var flat  = 0_u32
    for seed in seeds
    {
        Swag.require(checkCounted(seed), Format.toString("seed %", seed).toString())
        var module = buildCountedModule(seed)
        optimizeModule(ref module, .Full)
        flat += hasLoop(ref module) ? 0 : 1
    }

    Swag.require(flat > seeds / 13, Format.toString("only % nests", flat).toString())
}

// Writes `for i = first; i < limit; i += step`, whose turns have `size` instructions, and maybe a branch or a call.
private func isUnrolled(first, step, limit: s64, size = 1_u32, isBranched = false, isCalling = false, type = IrType.I32, isSwapped = false)->bool
{
    var module: IrModule
    addHost(ref module, "observe", null, .I64, [.I64])
    var b       = IrWriter.start(ref module, "count", .I64, [.I64, .I64, .I64, .I64])
    let counter = b.value(type)
    let sum     = b.value(.I64)
    let header  = b.addBlock()
    let done    = b.addBlock()
    b.copy(sum, 0)
    b.copy(counter, b.integer(type, first))
    b.jump(header)
    b.begin(header)
    for _ in size
    {
        b.copy(sum, b.op(.Xor, .I64, b.op(.Mul, .I64, sum, 1), b.op(.ExtendS, .I64, counter)))
    }

    if isBranched
    {
        let some = b.addBlock()
        let next = b.addBlock()
        b.branch(b.op(.LtU, .I64, sum, 2), some, next)
        b.begin(some)
        b.store(.I64, 0, sum)
        b.jump(next)
        b.begin(next)
    }

    if isCalling
    {
        b.copy(sum, b.call(.CallHost, .I64, 0, [sum]))
    }

    b.copy(counter, b.op(.Add, type, counter, b.integer(type, step)))
    let end = limit < 0 ? b.op(.Truncate, type, 3) : b.integer(type, limit)
    if isSwapped
    {
        b.branch(b.op(.LeS, type, end, counter), done, header)
    }
    else
    {
        b.branch(b.op(.LtS, type, counter, end), header, done)
    }

    b.begin(done)
    b.ret(sum)
    Swag.require(verifyModule(ref module).isValid())
    optimizeModule(ref module, .Full)
    Swag.require(verifyModule(ref module).isValid())
    return not hasLoop(ref module)
}

#test
{
    // Few turns, whatever the counter does, and only the first one when the test never holds.
    Swag.require(isUnrolled(0, 1, 4))
    Swag.require(isUnrolled(3, 5, 27))
    Swag.require(isUnrolled(9, 1, 3))
    Swag.require(isUnrolled(125, 1, 127, type: .I8))
    Swag.require(isUnrolled(0, 1, 12, isBranched: true))

    // The limit can come first in the test.
    Swag.require(isUnrolled(0, 1, 4, isSwapped: true))
    Swag.require(isUnrolled(3, 5, 27, isSwapped: true))
    Swag.require(not isUnrolled(0, 1, 17, isSwapped: true))

    // Too many of them, turns that are too long, and a limit that is not known.
    Swag.require(not isUnrolled(0, 1, 17))
    Swag.require(not isUnrolled(0, 1, 1000))
    Swag.require(not isUnrolled(0, 1, 4, size: 60))
    Swag.require(not isUnrolled(0, 1, 16, size: 4, isBranched: true))
    Swag.require(not isUnrolled(0, 1, -1))

    // The counter wraps before it reaches the limit, and a call costs more than the test.
    Swag.require(not isUnrolled(0, 100, 101, type: .I8))
    Swag.require(not isUnrolled(0, 1, 4, isCalling: true))
}

// A row of checked products fits the unrolling budget once the unused
// extensions of its factors are gone. Wide inputs still need the tests.
#test
{
    for wide in [false, true]
    {
        var module: IrModule
        var b       = IrWriter.start(ref module, "rows", .I32, [.I64, .I64])
        let counter = b.value(.I64)
        let sum     = b.value(.I32)
        let header  = b.addBlock()
        let stop    = b.addBlock()
        let done    = b.addBlock()
        b.copy(counter, b.integer(.I64, 0))
        b.copy(sum, b.integer(.I32, 0))
        b.jump(header)
        b.begin(header)
        let offset = b.op(.Shl, .I64, counter, b.integer(.I64, 5))
        let first  = b.op(.Add, .I64, 0, offset)
        let second = b.op(.Add, .I64, 1, offset)
        for i in 7_u64
        {
            let a       = b.op(.Load, .I32, first, imm: i * 4)
            let c       = b.op(.Load, .I32, second, imm: i * 4)
            let x       = wide ? a : b.op(.And, .I32, a, b.integer(.I32, 32767))
            let y       = wide ? c : b.op(.And, .I32, c, b.integer(.I32, 32767))
            let product = b.op(.Mul, .I64, b.op(.ExtendS, .I64, x), b.op(.ExtendS, .I64, y))
            let word    = b.op(.Truncate, .I32, product)
            let next    = b.addBlock()
            b.branch(b.op(.Ne, .I64, product, b.op(.ExtendS, .I64, word)), stop, next)
            b.begin(next)
            b.copy(sum, b.op(.Add, .I32, sum, word))
        }

        b.copy(counter, b.op(.Add, .I64, counter, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, counter, b.integer(.I64, 8)), header, done)
        b.begin(stop)
        b.trap(.Overflow)
        b.begin(done)
        b.ret(sum)
        Swag.require(verifyModule(ref module).isValid())
        optimizeModule(ref module, .Full)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require((countOf(ref module, 0, .Trap) != 0) == wide)
        Swag.require(hasLoop(ref module) == wide)
    }
}
