#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

private const SideMark = 0x0123_4567
private const DoneMark = 0x0765_4321

// Writes a loop with a short side, taken when some bits of a sum compare with `limit` as `op` tells.
private func buildSide(module: *IrModule, op: IrOp, limit: s64, type: IrType)
{
    var b     = IrWriter.start(module, "side", .I64, [.I64, .I64, .I64, .I64])
    let sum   = b.value(.I64)
    let index = b.value(.I64)
    b.copy(sum, 1)
    b.copy(index, b.integer(.I64, 0))
    let head = b.addBlock()
    let side = b.addBlock()
    let next = b.addBlock()
    let done = b.addBlock()
    b.jump(head)
    b.begin(head)
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 5)), 2))
    let bits = b.op(.And, .I64, b.op(.ShrU, .I64, sum, b.integer(.I64, 3)), b.integer(.I64, type == .I8 ? 1 : 7))
    b.branch(b.op(op, type, type == .I64 ? bits : b.op(.Truncate, type, bits), b.integer(type, limit)), side, next)
    b.begin(side)
    b.store(.I64, b.op(.SlotAddress, .I64, b.slot(8)), sum)
    b.copy(sum, b.op(.Xor, .I64, sum, b.integer(.I64, SideMark)))
    b.jump(next)
    b.begin(next)
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 50)), head, done)
    b.begin(done)
    b.ret(b.op(.Xor, .I64, sum, b.integer(.I64, DoneMark)))
}

// Returns where the machine code has the four bytes of `mark`.
private func placeOf(program: *const JitProgram, mark: u32)->u64
{
    let code = Swag.makeSlice(cast(*const u8, program.address(0)), program.machineCodeSize())
    for i in code.count - 3
    {
        var found: u32
        Memory.copy(ref found, ref code[i], 4)
        if found == mark
        {
            return i
        }
    }

    Swag.require(false, "mark not found")
    return 0
}

private struct SideCase
{
    op:     IrOp
    limit:  s64
    type:   IrType
    isLate: bool
}

// The side of an equality is after the end of the loop, but not the one of a truth value, of bits or of an order.
#test
{
    for test in [SideCase{.Eq, 3, .I64, true}, {.Eq, 0, .I64, false}, {.Ne, 3, .I64, false}, {.LtU, 3, .I64, false}, {.Eq, 1, .I8, false}]
    {
        var module: IrModule
        buildSide(ref module, test.op, test.limit, test.type)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        Swag.require(checkModule(ref module))
        let program = expect JitProgram.compile(ref module)
        Swag.require((placeOf(ref program, SideMark) > placeOf(ref program, DoneMark)) == test.isLate)
    }
}
