#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Tells what is between the first test and the one that reads memory.
enum EarlyShape
{
    Side        // A side that computes something
    Loop        // A loop that reads
    Named       // The address is a variable that the end changes
    Storing     // The side writes in memory
    Leaving     // The side can return
    Moving      // The side changes the address
    Late        // The last block writes before it reads
    Again       // The last block is a loop, which changes what it reads
    Turning     // The end goes back to the two ways, after it changed what it reads
}

const FirstRefused = EarlyShape.Storing

// Writes a test, what `shape` says, and another test on a number read from memory.
func addReads(module: *IrModule, shape: EarlyShape)
{
    var b     = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
    let place = b.op(.SlotAddress, .I64, b.slot(64))
    for i in 8
    {
        b.store(.I64, place, b.op(.And, .I64, b.op(.ShrU, .I64, 1, b.integer(.I64, i * 3)), b.integer(.I64, i == 7 ? 0 : 7)), i * 8)
    }

    let side  = b.addBlock()
    let last  = b.addBlock()
    let small = b.addBlock()
    let large = b.addBlock()
    let sum   = b.value(.I64)
    let index = b.value(.I64)
    let item  = b.value(.I64)
    let zero  = b.integer(.I64, 0)
    let one   = b.integer(.I64, 1)
    let eight = b.integer(.I64, 8)
    b.copy(sum, zero)
    b.copy(index, b.op(.Add, .I64, place, b.op(.Shl, .I64, b.op(.And, .I64, 0, b.integer(.I64, 3)), b.integer(.I64, 3))))
    b.branch(b.op(.LtU, .I64, 2, b.integer(.I64, 100)), side, last)
    b.begin(side)
    b.copy(sum, b.op(.Add, .I64, sum, b.op(.Mul, .I64, 0, b.integer(.I64, 3))))
    switch shape
    {
    case .Loop:
        let value = b.op(.Load, .I64, b.op(.Add, .I64, place, b.op(.And, .I64, sum, b.integer(.I64, 56))))
        b.branch(b.op(.Ne, .I64, value, zero), side, last)

    case .Storing:
        b.store(.I64, index, one)
        b.jump(last)

    case .Leaving:
        b.branch(b.op(.Eq, .I64, b.op(.And, .I64, 0, one), zero), last, large)

    case .Moving:
        b.copy(index, b.op(.Add, .I64, index, eight))
        b.jump(last)

    default:
        b.jump(last)
    }

    b.begin(last)
    if shape == .Late
    {
        b.store(.I64, index, zero)
    }

    if shape == .Named
    {
        b.copy(index, b.op(.Add, .I64, index, eight))
    }

    b.copy(item, b.op(.Load, .I64, index))
    if shape == .Again or shape == .Turning
    {
        b.copy(index, b.op(.Add, .I64, index, eight))
    }

    let other = shape == .Again ? last : shape == .Turning ? side : large
    b.branch(b.op(.LtU, .I64, item, b.integer(.I64, 4)), small, other)
    b.begin(small)
    b.copy(sum, b.op(.Add, .I64, sum, b.op(.Mul, .I64, item, b.integer(.I64, 1000))))
    b.jump(large)
    b.begin(large)
    b.ret(b.op(.Add, .I64, sum, b.op(.Load, .I64, index)))
    Swag.require(verifyModule(module).isValid(), verifyModule(module).message)
}

// Returns how many places in memory `block` reads.
func countLoads(function: *const IrFunction, block: u32)->u32
{
    let range = function.blocks[block]
    var count = 0_u32
    for ref inst in function.code[range.first until range.first + range.count]
    {
        count += inst.op == .Load ? 1 : 0
    }

    return count
}

// What a test reads is read before the test that comes first, when nothing between them can matter.
#test
{
    for shape in EarlyShape
    {
        var module: IrModule
        addReads(ref module, shape)
        let source = module

        var graph:  FlowGraph
        var loader: EarlyLoader
        graph.build(ref module.functions[0])
        let isMoved = loader.run(ref module.functions[0], ref graph)
        Swag.require(isMoved == (shape < FirstRefused), Format.toString("%", shape).toString())
        Swag.require(countLoads(ref module.functions[0], 0) == (isMoved ? 1 : 0))
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        Swag.require(checkModule(ref module, ref source), Format.toString("%", shape).toString())
        optimizeModule(ref module)
        Swag.require(checkModule(ref module, ref source), Format.toString("optimized %", shape).toString())
    }
}

// Random functions do the same work in the new order.
#test
{
    let seeds   = seedCount(1000)
    var changed = 0_u32
    for seed in seeds
    {
        var module  = buildRandomModule(seed)
        let source  = module
        var graph:  FlowGraph
        var loader: EarlyLoader
        var cfg:    CfgSimplifier
        var isMoved = false
        for ref function in module.functions
        {
            discard cfg.run(function)
            graph.forgetValues()
            graph.build(function)
            isMoved = loader.run(function, ref graph) or isMoved
        }

        if isMoved
        {
            changed += 1
            Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
            Swag.require(checkModule(ref module, ref source), Format.toString("seed %", seed).toString())
        }
    }

    Swag.require(changed != 0, Format.toString("only % functions", changed).toString())
}
