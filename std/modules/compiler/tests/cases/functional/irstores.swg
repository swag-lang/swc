#global #[Swag.StrictSafety]
#global internal

using Core

private enum Between
{
    Nothing
    Forwarded     // A load of the same place, whose result is known
    Apart         // A load of the next element
    Part          // A load of one byte of the element
    Unknown       // A load at another address
    Written       // A store at another address
    Call
    Copy
    Division     // It can stop the program
    Zero         // It always does
    Constant     // A division that cannot
    Block        // Another block starts
}

// Writes twice the element that the first parameter is the address of, and `between` in the meantime.
private func buildStores(module: *IrModule, between: Between, first, second: IrType)
{
    var other = IrWriter.start(module, "other", .Void)
    other.ret(NoValue)
    other.function().isKept = true
    var b   = IrWriter.start(module, "main", .I32, [.I64, .I64, .I32, .I32])
    var sum = 2_u32
    b.store(first, 0, first == .I32 ? 2_u32 : b.op(.Truncate, first, 2))
    switch between
    {
    case .Nothing:
        break

    case .Forwarded:
        sum = b.op(.Load, .I32, 0)

    case .Apart:
        sum = b.op(.Load, .I32, b.op(.Add, .I64, 0, b.integer(.I64, 4)))

    case .Part:
        sum = b.op(.ExtendU, .I32, b.op(.Load, .I8, b.op(.Add, .I64, 0, b.integer(.I64, 3))))

    case .Unknown:
        sum = b.op(.Load, .I32, 1)

    case .Written:
        b.store(.I32, 1, 3)

    case .Call:
        discard b.call(.Call, .Void, 0, [])

    case .Copy:
        b.emit(IrInst{op: .MemCopy, dst: NoValue, a: 0, b: 1, imm: 64})

    case .Division:
        sum = b.op(.DivU, .I32, 2, 3)

    case .Zero:
        sum = b.op(.DivU, .I32, 2, b.integer(.I32, 0))

    case .Constant:
        sum = b.op(.DivU, .I32, 2, b.integer(.I32, 7))

    case .Block:
        let next = b.addBlock()
        let skip = b.addBlock()
        b.branch(b.op(.Ne, .I32, 3, 2), next, skip)
        b.begin(skip)
        b.ret(3)
        b.begin(next)
    }

    b.store(second, 0, second == .I32 ? 3_u32 : b.op(.Truncate, second, 3))
    b.ret(sum)
}

private func countStores(module: *const IrModule)->u32 => countOf(module, 1, .Store)

// A store disappears when the next one at the same place comes before anything that could read it.
#test
{
    for between in Between
    {
        var module: IrModule
        buildStores(ref module, between, .I32, .I32)
        optimizeModule(ref module)
        let count  = countStores(ref module)
        let isGone = between == .Nothing or between == .Forwarded or between == .Apart or between == .Constant
        let wanted = between == .Written ? 2_u32 : isGone ? 1 : 2
        Swag.require(count == wanted, Format.toString("%: % stores", between, count).toString())
    }
}

// The next one must cover it.
#test
{
    for first in [IrType.I8, .I16, .I32]
    {
        for second in [IrType.I8, .I16, .I32]
        {
            var module: IrModule
            buildStores(ref module, .Nothing, first, second)
            optimizeModule(ref module)
            Swag.require(countStores(ref module) == (first <= second ? 1_u32 : 2))
        }
    }
}
