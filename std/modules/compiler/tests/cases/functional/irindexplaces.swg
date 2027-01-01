#global private
#global #[Swag.StrictSafety]

using Core

// Tells what reads the address that an array gives, which is not the one of its storage when it has none.
private enum BaseShape
{
    Load
    Direct     // The address has no index
    Store
    Inverse           // The test asks whether the pointer is null
    Returned          // The function also gives the address
    StoredAddress     // The address goes in memory
    BigNumber         // The other number can be a place of the program
    OtherSource       // The test is about another pointer
    OtherTest         // The pointer is compared with something else than null
    Variable          // Something else can write the pointer before the access
}

private const FirstKeptBase = BaseShape.Returned

// Writes `(cells ? cells : 8)[index]`, for the parameters `cells`, `index` and `other`.
private func addChoice(module: *IrModule, shape: BaseShape)
{
    var b      = IrWriter.start(module, "choice", .I64, [.I64, .I64, .I64])
    let number = b.integer(.I64, shape == .BigNumber ? 4096 : 8)
    let limit  = b.integer(.I64, shape == .OtherTest ? 1 : 0)
    let pair   = [shape == .Variable ? b.value(.I64) : 0_u32, number]
    if shape == .Variable
    {
        b.copy(pair[0], 0)
    }

    let isInverse = shape == .Inverse
    let test      = b.op(isInverse ? .Eq : .Ne, .I64, shape == .OtherSource ? 2_u32 : pair[0], limit)
    let base      = b.op(.Select, .I64, pair[isInverse ? 1 : 0], pair[isInverse ? 0 : 1], test)
    if shape == .Variable
    {
        b.copy(pair[0], 2)
    }

    let place = shape == .Direct ? base : b.op(.Add, .I64, base, b.op(.Shl, .I64, 1, b.integer(.I64, 3)))
    if shape == .Store
    {
        b.store(.I64, place, 1)
    }

    if shape == .StoredAddress
    {
        b.store(.I64, 0, place)
    }

    let cell   = b.op(.Load, .I64, place)
    let result = shape == .Variable ? b.op(.Add, .I64, cell, pair[0]) : cell
    b.ret(shape == .Returned ? b.op(.Add, .I64, result, base) : result)
}

// The number that an empty array has as its address goes away when only accesses read it.
#test
{
    for shape in BaseShape
    {
        var module: IrModule
        addChoice(ref module, shape)
        requireValid(ref module)
        let original = module
        var graph: FlowGraph
        var pass:  PlainAddresses
        graph.build(ref module.functions[0])
        let isPlain = pass.run(ref module.functions[0], ref graph)
        Swag.require(isPlain == (shape < FirstKeptBase))
        Swag.require(countOf(ref module, 0, .Select) == (isPlain ? 0_u32 : 1))
        requireValid(ref module)

        var optimized = original
        optimizeSafely(ref optimized)
        for index in 1_u64 until 4
        {
            var originalCells  = [10_u64, 11, 12, 13]
            var sunkCells      = originalCells
            var optimizedCells = originalCells
            let originalPlace  = cast(u64, ref originalCells)
            let sunkPlace      = cast(u64, ref sunkCells)
            let optimizedPlace = cast(u64, ref optimizedCells)
            let adjustment     = shape == .Returned or shape == .Variable
            let expected       = runOver(ref original, 0, originalCells, [originalPlace, index, originalPlace]) - (adjustment ? originalPlace : 0)
            let sunk           = runOver(ref module, 0, sunkCells, [sunkPlace, index, sunkPlace]) - (adjustment ? sunkPlace : 0)
            let found          = runOver(ref optimized, 0, optimizedCells, [optimizedPlace, index, optimizedPlace]) - (adjustment ? optimizedPlace : 0)
            Swag.require(sunk == expected and found == expected)
        }
    }
}
