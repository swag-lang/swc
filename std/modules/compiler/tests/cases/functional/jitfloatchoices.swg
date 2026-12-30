#global #[Swag.StrictSafety]
#global internal

using Core

// Which values a selection takes, among the two compared ones and two other ones.
private enum Choice
{
    Same        // `a < b ? a : b`
    Crossed     // `a < b ? b : a`
    Others      // `a < b ? c : d`
    Mixed       // `a < b ? c : b`
}

// How the program chooses.
private enum Way
{
    Select       // A selection
    Inverted     // The same, on the opposite of the test
    Branch       // A branch, that changes a variable
    Shared       // A selection, and one of integers on the same test
    Crowded      // The same, with more floats in use than there are registers
}

// Writes a function that compares every pair of `values`, and mixes the bits of what it chooses.
private func buildChoice(module: *IrModule, type: IrType, compare: IrOp, choice: Choice, way: Way)
{
    const Count = 7

    // A NaN, two zeros, two infinities and two numbers.
    let isWide = type == .F64
    let bits   = isWide ? IrType.I64 : .I32
    let values: [Count] u64 = isWide ?
                              [0x7FF8_0000_0000_0000, 0, 0x8000_0000_0000_0000, 0x7FF0_0000_0000_0000, 0xFFF0_0000_0000_0000, 0x3FF0_0000_0000_0000, 0xC000_0000_0000_0000] :
                              [0x7FC0_0000, 0, 0x8000_0000, 0x7F80_0000, 0xFF80_0000, 0x3F80_0000, 0xC000_0000]
    var b     = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
    let sum   = b.value(.I64)
    let index = b.value(.I64)
    b.copy(sum, b.integer(.I64, 1))
    b.copy(index, b.integer(.I64, 0))
    let table = b.op(.SlotAddress, .I64, b.slot(Count * 8))
    for value, i in values
    {
        b.store(.I64, b.op(.Add, .I64, table, b.integer(.I64, cast(s64, i * 8))), b.integer(.I64, cast #bit(s64, value)))
    }

    var kept: Array!{u32}
    for i in way == .Crowded ? 20_u64 : 0
    {
        kept.add(b.op(.IntToFloatS, type, b.op(.Truncate, .I32, b.op(.Add, .I64, 0, b.integer(.I64, cast(s64, i))))))
    }

    let loop = b.addBlock()
    let end  = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let seven = b.integer(.I64, Count)
    let eight = b.integer(.I64, 8)
    let first = b.op(.DivU, .I64, index, seven)
    let other = b.op(.RemU, .I64, index, seven)
    let x     = b.op(.Load, type, b.op(.Add, .I64, table, b.op(.Mul, .I64, first, eight)))
    let y     = b.op(.Load, type, b.op(.Add, .I64, table, b.op(.Mul, .I64, other, eight)))
    let c     = b.op(.IntToFloatS, type, b.op(.Truncate, .I32, first))
    let d     = b.op(.IntToFloatS, type, b.op(.Truncate, .I32, b.op(.Add, .I64, other, eight)))
    let test  = b.op(compare, type, x, y)
    let yes   = choice == .Same ? x : choice == .Crossed ? y : c
    let no    = choice == .Crossed ? x : choice == .Others ? d : y
    let into  = b.value(type)
    switch way
    {
    case .Inverted:
        b.copy(into, b.op(.Select, type, yes, no, b.op(.Eq, .I8, test, b.integer(.I8, 0))))

    case .Branch:
        let side = b.addBlock()
        let join = b.addBlock()
        b.copy(into, no)
        b.branch(test, side, join)
        b.begin(side)
        b.copy(into, yes)
        b.jump(join)
        b.begin(join)

    default:
        b.copy(into, b.op(.Select, type, yes, no, test))
    }

    var chosen = b.op(.BitCast, bits, into)
    if not isWide
    {
        chosen = b.op(.ExtendU, .I64, chosen)
    }

    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), chosen))
    if way == .Shared or way == .Crowded
    {
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.Select, .I64, first, 1, test)))
    }

    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, Count * Count)), loop, end)
    b.begin(end)
    for value in kept
    {
        b.copy(sum, b.op(.Xor, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), b.op(.FloatToIntS, .I64, value)))
    }

    b.ret(sum)
}

// NaNs and the sign of zero make the minimum of the machine differ from most of the selections.
#test
{
    for type in [IrType.F32, .F64]
    {
        for compare in [IrOp.EqF, .NeF, .LtF, .LeF]
        {
            for choice in Choice
            {
                for way in Way
                {
                    var module: IrModule
                    buildChoice(ref module, type, compare, choice, way)
                    Swag.require(checkModule(ref module), Format.toString("% % % %", type, compare, choice, way).toString())
                }
            }
        }
    }
}

// A minimum that few elements change needs no jump in the loop. A test of integers makes no mask.
#test
{
    for isFloat in [true, false]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64])
        let least = b.value(.F64)
        let x     = b.op(.IntToFloatS, .F64, b.op(.Truncate, .I32, 0))
        let y     = b.op(.IntToFloatS, .F64, b.op(.Truncate, .I32, 1))
        b.copy(least, x)
        let side = b.addBlock()
        let join = b.addBlock()
        b.branch(isFloat ? b.op(.LtF, .F64, y, x) : b.op(.LtS, .I64, 0, 1), side, join)
        b.begin(side)
        b.copy(least, b.op(.AddF, .F64, y, b.float(1)))
        b.jump(join)
        b.begin(join)
        b.ret(b.op(.FloatToIntS, .I64, least))
        Swag.require(checkModule(ref module))
        optimizeModule(ref module)
        Swag.require(countOf(ref module, 0, .Select) == (isFloat ? 1 : 0))
    }
}
