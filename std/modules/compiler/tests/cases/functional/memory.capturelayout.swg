#global #[Swag.StrictSafety]
#global private

using Semantic

#test
{
    var program: Program
    program.types.clear()
    let entry = program.types.functionOf([], Native.Void)
    let body  = program.types.closureOf(entry)
    var checker = MemoryChecker{program: ref program}

    let separate = program.types.recordOf([0, entry, 0, body])
    Swag.require(checker.typeAt(separate, 0, #sizeof(u64), unshared: true) == entry)

    let overlaid = program.types.recordOf([0, entry, 0, body], starts: [NoValue, NoValue])
    let layout   = program.types.get(overlaid).element - 1
    let first    = program.types.structs[layout].firstField
    program.types.fields[first + 1].shares = 1
    program.types.computeLayout(layout)

    let nested = program.types.recordOf([0, Native.U64, 0, overlaid])
    Swag.require(checker.typeAt(overlaid, 0, #sizeof(u64)) == entry)
    Swag.require(checker.typeAt(overlaid, 0, #sizeof(u64), unshared: true) == Native.Invalid)
    Swag.require(checker.typeAt(nested, #sizeof(u64), #sizeof(u64), unshared: true) == Native.Invalid)
}
