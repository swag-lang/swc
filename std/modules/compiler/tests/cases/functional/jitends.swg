#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

private const Turns = 0x1234

// Writes a loop that picks one of `sides` works at each turn, then goes to the same end. A `step` is called in one of
// them, if there is one, and `extra` more instructions come before the test.
private func buildTurns(module: *IrModule, sides: u32, extra = 0_u32, step = NoValue)
{
    var b     = IrWriter.start(module, "turns", .I64, [.I64, .I64, .I64, .I64])
    let sum   = b.value(.I64)
    let index = b.value(.I64)
    b.copy(sum, 1)
    b.copy(index, b.integer(.I64, 0))
    let head = b.addBlock()
    let last = b.addBlock()
    let done = b.addBlock()
    b.jump(head)
    b.begin(head)
    let kind = b.op(.And, .I64, b.op(.Xor, .I64, sum, index), b.integer(.I64, 7))
    for i in sides
    {
        let side = b.addBlock()
        let next = b.addBlock()
        b.branch(b.op(.Eq, .I64, kind, b.integer(.I64, i)), side, next)
        b.begin(side)
        b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, i * 2 + 3)), i & 3))
        if step != NoValue and i == 0
        {
            b.copy(sum, b.call(.Call, .I64, step, [sum]))
        }

        b.jump(last)
        b.begin(next)
    }

    b.copy(sum, b.op(.Xor, .I64, sum, 2))
    b.jump(last)
    b.begin(last)
    for i in extra
    {
        b.copy(sum, b.op(.Add, .I64, sum, i & 3))
    }

    let next = b.op(.Add, .I64, index, b.integer(.I64, 1))
    b.copy(index, next)
    b.branch(b.op(.LtU, .I64, next, b.integer(.I64, Turns)), head, done)
    b.begin(done)
    b.ret(sum)
}

// Returns how many times the machine code compares with the number of turns.
private func countEnds(module: *const IrModule)->u32
{
    Swag.require(verifyModule(module).isValid(), verifyModule(module).message)
    Swag.require(checkModule(module))
    let program = expect JitProgram.compile(module)
    let code    = Swag.makeSlice(cast(*const u8, program.address(0)), program.machineCodeSize())
    var count   = 0_u32
    for i in code.count - 3 where code[i] == Turns & 255 and code[i + 1] == Turns >> 8 and code[i + 2] == 0 and code[i + 3] == 0
    {
        count += 1
    }

    return count
}

#test
{
    // The block before the end goes on into it.
    for sides in [2_u32, 5]
    {
        var module: IrModule
        buildTurns(ref module, sides)
        Swag.require(countEnds(ref module) == sides + 1)
    }
}

// An end with much to do has one place, and so does the one of a loop that makes a call.
#test
{
    var long: IrModule
    buildTurns(ref long, 3, 6)
    Swag.require(countEnds(ref long) == 1)

    var caller: IrModule
    var b = IrWriter.start(ref caller, "step", .I64, [.I64])
    b.ret(b.op(.Mul, .I64, 0, 0))
    let step = b.index
    buildTurns(ref caller, 3, step: step)
    Swag.require(countEnds(ref caller) == 1)
}

// Writes a loop whose turns stop early for the elements that are even. `kind` is what makes the difference.
private func addFilter(module: *IrModule, kind: u32)
{
    var b       = IrWriter.start(module, "filter", .I64, [.I64, .I64, .I64, .I64])
    let sum     = b.value(.I64)
    let counter = b.value(.I64)
    let table   = b.op(.SlotAddress, .I64, b.slot(8 * 8))
    for i in 8_u32
    {
        b.store(.I64, table, b.op(.ShrU, .I64, i & 1 ? 0 : 1, b.integer(.I64, i * 7)), i * 8)
    }

    b.copy(sum, 0)
    b.copy(counter, b.integer(.I64, 0))
    let turn  = b.addBlock()
    let work  = b.addBlock()
    let latch = b.addBlock()
    let last  = b.addBlock()
    b.jump(turn)
    b.begin(turn)
    let value = b.op(.Load, .I64, b.op(.Add, .I64, table, b.op(.Shl, .I64, b.op(.And, .I64, counter, b.integer(.I64, 7)), b.integer(.I64, 3))))
    let test  = b.op(.Eq, .I64, b.op(.And, .I64, value, b.integer(.I64, 1)), b.integer(.I64, 0))
    b.branch(test, latch, work)
    b.begin(work)
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), value))
    b.jump(latch)
    b.begin(latch)
    if kind == 1
    {
        // The end of a turn does something.
        b.store(.I64, table, sum, 56)
    }

    let grown  = b.op(.Add, .I64, counter, b.integer(.I64, 1))
    let isMore = b.op(.LtU, .I64, grown, b.integer(.I64, Turns))
    b.copy(counter, grown)
    b.branch(isMore, turn, last)
    b.begin(last)

    // What the end of a turn computes can be read after the loop.
    b.ret(kind == 2 ? b.op(.Add, .I64, sum, b.op(.Mul, .I64, grown, b.op(.ExtendU, .I64, isMore))) : sum)
}

// A turn that stops early finds the end of the turns just before their start.
#test
{
    for kind in 3_u32
    {
        var module: IrModule
        addFilter(ref module, kind)
        Swag.require(countEnds(ref module) == (kind == 1 ? 1_u32 : 2), Format.toString("kind %", kind).toString())
    }
}

// Writes a loop whose turns end with a copy of its first block, where `kind` chooses what this block computes.
//
// The last instruction of a turn is the jump that the copy replaces. What comes after it belongs to another way.
private func addRepeatedTest(module: *IrModule, kind: u32)
{
    var b     = IrWriter.start(module, "repeated", .I64, [.I64, .I64, .I64, .I64])
    let left  = b.value(.I64)
    let count = b.value(.I64)
    b.copy(left, 0)
    b.copy(count, b.integer(.I64, 0))
    let head = b.addBlock()
    let turn = b.addBlock()
    let done = b.addBlock()
    b.jump(head)
    b.begin(head)
    let test = kind ? b.op(.MemEqual, .I8, left, 1, b.integer(.I64, 4)) : b.op(.LtU, .I64, count, 2)
    let high = kind ? NoValue : b.op(.MulHigh, .I64, left, 1)
    b.branch(test, turn, done)
    if kind
    {
        // Nothing comes after the turn in the function.
        b.begin(done)
        b.ret(count)
    }

    b.begin(turn)
    b.copy(count, b.op(.Add, .I64, count, b.integer(.I64, 1)))
    b.copy(left, b.op(.Add, .I64, left, kind ? b.integer(.I64, 4) : high))
    b.jump(head)
    if not kind
    {
        // The product after the loop has the operands of the one in the copy.
        b.begin(done)
        b.ret(b.op(.Xor, .I64, b.op(.Mul, .I64, left, 1), high))
    }
}

// The copy of a block does not read what comes after the jump that it replaces.
#test
{
    const Start  = 0x1234_5678_9ABC_DEF0_u64
    const Factor = 0xFEDC_BA98_7654_3210_u64

    var module: IrModule
    addRepeatedTest(ref module, 0)
    addRepeatedTest(ref module, 1)
    Swag.require(checkModule(module))
    for v in VariantCount
    {
        let variant = compileVariant(ref module, v)
        for turns in [0_u64, 1, 2, 9]
        {
            var left    = Start
            var product = Math.mulU64(left, Factor)
            for _ in turns
            {
                left    = left + #wrap product.hi
                product = Math.mulU64(left, Factor)
            }

            Swag.require(variant.call(0, Start, Factor, turns, 0) == product.lo ^ product.hi)

            var texts: [10] u32
            for i in turns
            {
                texts[i] = 7
            }

            let wanted = 7_u32
            Swag.require(variant.call(1, cast(u64, ref texts[0]), cast(u64, ref wanted), 0, 0) == turns)
        }
    }
}
