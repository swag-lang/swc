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
