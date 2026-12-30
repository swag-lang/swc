#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Tells how a loop uses the difference of two numbers.
enum DifferenceShape
{
    Unsigned     // It ends the loop, and the numbers are extended without their sign
    Signed
    Mixed         // One of them has its sign
    Plain         // Nothing extends them
    Shared        // Something else reads an extended number
    Guarded       // A branch separates the extensions
    Rewritten     // The branch changes the first byte after its extension
    Swapped       // The loop goes on when they are equal
    Total         // The loop also adds the difference
    Changing      // One of the numbers is a variable that changes after
    Inside        // The difference is read in the loop only
    Later         // Only the turns that go on read it
    Joined        // Another way goes to the end
}

const FirstRefused = DifferenceShape.Total

// Writes a loop on two texts that ends on the first letters that differ, and returns their difference.
func addDifference(module: *IrModule, shape: DifferenceShape)
{
    var b     = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
    let place = b.op(.SlotAddress, .I64, b.slot(64))
    for i in 8
    {
        let mask = b.integer(.I64, i < 4 ? 0x0101010101010101 : 0x01010101010101FF)
        b.store(.I64, place, b.op(.And, .I64, b.op(.ShrU, .I64, cast(u32, i & 1), b.integer(.I64, i * 5)), mask), i * 8)
    }

    let loop  = b.addBlock()
    let next  = b.addBlock()
    let out   = b.addBlock()
    let done  = b.addBlock()
    let sum   = b.value(.I64)
    let index = b.value(.I64)
    let kept  = b.value(.I32)
    let zero  = b.integer(.I64, 0)
    let small = b.integer(.I32, 0)
    b.copy(sum, zero)
    b.copy(index, zero)
    b.jump(loop)

    b.begin(loop)
    let left  = b.op(.Load, .I8, b.op(.Add, .I64, place, index))
    let right = b.op(.Load, .I8, b.op(.Add, .I64, b.op(.Add, .I64, place, index), b.integer(.I64, 32)))
    var x     = 0_u32
    var y     = 0_u32
    if shape == .Plain
    {
        x = b.op(.Load, .I32, b.op(.Add, .I64, place, index))
        y = b.op(.Load, .I32, b.op(.Add, .I64, place, b.op(.Xor, .I64, index, b.integer(.I64, 32))))
    }
    else
    {
        let first = shape == .Rewritten ? b.value(.I8) : left
        if shape == .Rewritten
        {
            b.copy(first, left)
        }

        x = b.op(shape == .Signed ? .ExtendS : .ExtendU, .I32, first)
        if shape == .Guarded or shape == .Rewritten
        {
            let more = b.addBlock()
            b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 24)), more, done)
            b.begin(more)
            if shape == .Rewritten
            {
                b.copy(first, right)
            }
        }

        y = b.op(shape == .Signed or shape == .Mixed ? .ExtendS : .ExtendU, .I32, right)
    }

    if shape == .Changing
    {
        b.copy(kept, x)
        x = kept
    }

    let difference = b.op(.Sub, .I32, x, y)
    if shape == .Shared
    {
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.ExtendU, .I64, x)))
    }

    if shape == .Total or shape == .Inside
    {
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.ExtendS, .I64, difference)))
    }

    if shape == .Later
    {
        b.branch(b.op(.Eq, .I32, difference, small), out, next)
    }
    else if shape == .Swapped
    {
        b.branch(b.op(.Eq, .I32, difference, small), next, out)
    }
    else
    {
        b.branch(b.op(.Ne, .I32, difference, small), out, next)
    }

    b.begin(next)
    if shape == .Later
    {
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.ExtendS, .I64, difference)))
    }

    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 28)), loop, shape == .Joined ? out : done)
    b.begin(out)
    if shape == .Changing
    {
        b.copy(kept, small)
    }

    let last = shape == .Inside or shape == .Later ? small : difference
    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, b.op(.ExtendS, .I64, last), b.integer(.I64, 1000)), b.op(.Add, .I64, sum, index)))
    b.begin(done)
    b.ret(sum)
    Swag.require(verifyModule(module).isValid(), verifyModule(module).message)
}

// The loop compares the numbers, and its end computes the difference.
#test
{
    for shape in DifferenceShape
    {
        var module: IrModule
        addDifference(ref module, shape)
        let source = module

        var graph:  FlowGraph
        var tester: DifferenceTester
        graph.build(ref module.functions[0])
        graph.findLoops()
        let isMoved = tester.run(ref module.functions[0], ref graph)
        Swag.require(isMoved == (shape < FirstRefused), Format.toString("%", shape).toString())
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        Swag.require(checkModule(ref module, ref source), Format.toString("%", shape).toString())

        // Numbers extended in the same way are compared as they are read.
        let isNarrow = shape == .Unsigned or
                       shape == .Signed or
                       shape == .Shared or
                       shape == .Guarded or
                       shape == .Swapped
        var isFound = false
        for inst in module.functions[0].code
        {
            isFound = isFound or (inst.op == .Eq or inst.op == .Ne) and inst.type == .I8
        }

        Swag.require(isFound == isNarrow, Format.toString("%", shape).toString())
        optimizeModule(ref module)
        Swag.require(checkModule(ref module, ref source), Format.toString("optimized %", shape).toString())
    }
}

// Random functions do the same work.
#test
{
    for seed in seedCount(600)
    {
        var module  = buildRandomModule(seed)
        let source  = module
        var graph:  FlowGraph
        var tester: DifferenceTester
        var cfg:    CfgSimplifier
        var isMoved = false
        for ref function in module.functions
        {
            discard cfg.run(function)
            graph.forgetValues()
            graph.build(function)
            graph.findLoops()
            isMoved = tester.run(function, ref graph) or isMoved
        }

        if isMoved
        {
            Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
            Swag.require(checkModule(ref module, ref source), Format.toString("seed %", seed).toString())
        }
    }
}
