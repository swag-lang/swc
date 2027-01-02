#global #[Swag.StrictSafety]
#global private

// Compares a narrow value extended to 64 bits, with a separate division that makes the backend
// calculate widths. Both sides return the division so that it remains in the function.
func addWidthBranch(module: *IrModule, narrow: IrType, op: IrOp, limit: u64, swapped: bool, inverted = false)
{
    var b         = IrWriter.start(module, "branch", .I64, [.I64, .I64])
    let yes       = b.addBlock()
    let no        = b.addBlock()
    let value     = b.op(.ExtendU, .I64, b.op(.Truncate, narrow, 0))
    let bound     = b.op(.Const, .I64, imm: limit)
    let quotient  = b.op(.DivU, .I64, 1, b.integer(.I64, 7))
    var condition = b.op(op, .I64, swapped ? bound : value, swapped ? value : bound)
    if inverted
    {
        condition = b.op(.Eq, .I8, condition, b.integer(.I8, 0))
    }

    b.branch(condition, yes, no)
    b.begin(yes)
    b.ret(b.op(.Add, .I64, quotient, b.integer(.I64, 1)))
    b.begin(no)
    b.ret(b.op(.Add, .I64, quotient, b.integer(.I64, 2)))
}

// A folded memory operand and other comparison forms must not be discarded by the proof.
#test
{
    var module: IrModule
    addWidthBranch(ref module, .I8, .LtU, 256, false)
    var body = bodyOf(ref module)
    var widths: X64.ValueWidths
    widths.run(ref body)
    var found = false
    for ref branch in body.insts where branch.op == .Branch and widths.knownBranch(ref body, branch) != NoValue
    {
        found = true
        let compare  = ref body.insts[branch.c]
        let original = deref compare
        compare.flags |= .MemA
        Swag.require(widths.knownBranch(ref body, branch) == NoValue)
        deref compare = original
        compare.form  = .Mask
        Swag.require(widths.knownBranch(ref body, branch) == NoValue)
        deref compare = original
        compare.op    = .LtS
        Swag.require(widths.knownBranch(ref body, branch) == NoValue)
        deref compare = original
        compare.imm   = Swag.U64.Max
        Swag.require(widths.knownBranch(ref body, branch) != NoValue)
        deref compare = original
        var noWidths: X64.ValueWidths
        Swag.require(noWidths.knownBranch(ref body, branch) == NoValue)
    }

    Swag.require(found)
}

// Exercise the exact maximum and its neighbours, in both operand orders and for both comparisons.
#test
{
    for narrow in [IrType.I8, .I16]
    {
        let top = narrow == .I8 ? 255_u64 : 65535_u64
        for limit in [top - 1, top, top + 1, top + 2, 100000_u64]
        {
            for op in [IrOp.LtU, .LeU]
            {
                for swapped in [false, true]
                {
                    for inverted in [false, true]
                    {
                        var module: IrModule
                        addWidthBranch(ref module, narrow, op, limit, swapped, inverted)
                        Swag.require(verifyModule(ref module).isValid())
                        var body = bodyOf(ref module)
                        var widths: X64.ValueWidths
                        widths.run(ref body)
                        var proved = false
                        for ref inst in body.insts where inst.op == .Branch
                        {
                            proved = proved or widths.knownBranch(ref body, inst) != NoValue
                        }

                        Swag.require(proved == (limit > top or limit == top and swapped == (op == .LtU)))
                        for v in [0_u32, VariantCount - 1]
                        {
                            let variant = compileVariant(ref module, v)
                            for value in [0_u64, 1, top - 1, top, top + 1, top + 2]
                            {
                                let number = value & top
                                let left   = swapped ? limit : number
                                let right  = swapped ? number : limit
                                let holds  = (op == .LtU ? left < right : left <= right) != inverted
                                let actual = variant.call(0, value, 100, 0, 0)
                                Swag.require(actual == 100 / 7 + (holds ? 1_u64 : 2))
                            }
                        }
                    }
                }
            }
        }
    }
}

// Keep loop-carried values live across the proven branch and its two successors.
#test
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "loop", .I64, [.I64, .I64])
    let head  = b.addBlock()
    let yes   = b.addBlock()
    let no    = b.addBlock()
    let next  = b.addBlock()
    let done  = b.addBlock()
    let index = b.value(.I64)
    let sum   = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    b.copy(sum, b.integer(.I64, 0))
    b.jump(head)
    b.begin(head)
    let narrow   = b.op(.Truncate, .I8, index)
    let value    = b.op(.ExtendU, .I64, narrow)
    let quotient = b.op(.DivU, .I64, 1, b.integer(.I64, 7))
    b.branch(b.op(.LtU, .I64, value, b.integer(.I64, 256)), yes, no)
    b.begin(yes)
    b.copy(sum, b.op(.Add, .I64, sum, quotient))
    b.jump(next)
    b.begin(no)
    b.copy(sum, b.op(.Sub, .I64, sum, quotient))
    b.jump(next)
    b.begin(next)
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, 0), head, done)
    b.begin(done)
    b.ret(sum)
    Swag.require(verifyModule(ref module).isValid())
    for v in [0_u32, VariantCount - 1]
    {
        let variant = compileVariant(ref module, v)
        for count in [1_u64, 2, 255, 256, 257, 513]
        {
            Swag.require(variant.call(0, count, 100, 0, 0) == count * (100 / 7))
        }
    }
}
