#global #[Swag.StrictSafety]
#global public

using Core

// Names each kind of test, in the order of [[Compiler.KeptChecks.counts]].
private const CheckLabels = [
    "Unreachable code", "Assertion", "Index", "Division by zero", "Integer overflow", "Null", "Dynamic cast",
    "Domain of a function", "Case of a union", "Breakpoint", "Uncaught error", "Address", "Shift", "Loop count", "Borrowed value", "Check of a library"]

// Counts the tests that a program makes while it runs, by what each one looks for.
struct KeptChecks
{
    public
    {
        // Tests of each kind, by the number of the [[Compiler.IrTrap]] that they lead to, then those of the borrowed values,
        // then those that call a function which never returns, such as the index of an `Array`.
        counts: [16] u32

        inLoops: [16] u32     // Those of them that are in a loop of their function
    }
}

impl KeptChecks
{
    // Counts the tests of `module`: the branches that lead to a trap, and the calls that look for a borrowed value.
    //
    // A test that was copied counts once for each copy.
    func of(module: *IrModule)->KeptChecks
    {
        const Borrow = 14_u32

        var result:   #returntype
        var isBorrow: Array!{bool}
        var graph:    FlowGraph
        var cfg:      CfgSimplifier
        for ref function in module.functions
        {
            isBorrow.add(isBorrowCheck(function.name.toString()))
        }

        for ref source, index in module.functions
        {
            // The last passes can leave blocks that nothing reaches.
            var copy     = deref source
            let function = ref copy
            discard cfg.run(function)
            var isKnown: bool     // `graph` describes this function
            for ref block, i in function.blocks
            {
                for at in block.first until block.first + block.count
                {
                    let inst = ref function.code[at]
                    var kind = NoValue
                    if inst.op == .Branch
                    {
                        kind = stopOf(function, inst.a)
                        kind = kind == NoValue ? stopOf(function, inst.b) : kind
                    }
                    // A guard that still has its own body already counts at the call site. A question before a loop stops nothing.
                    else if inst.op == .Call and isBorrow[inst.a] and not isBorrow[index] and inst.detail != GuardQuery
                    {
                        kind = Borrow
                    }

                    if kind == NoValue
                    {
                        continue
                    }

                    if not isKnown
                    {
                        isKnown = true
                        graph.build(function)
                        graph.findLoops()
                    }

                    result.counts[kind]  += 1
                    result.inLoops[kind] += graph.loopOf[i] != NoValue ? 1 : 0
                }
            }
        }

        return result
    }

    // Returns one line for each kind of test that is there, then their total.
    mtd const describe()->String
    {
        var text = String.from("Checks:\n")
        var total, inLoops: u32
        for label, i in CheckLabels where .counts[i] != 0
        {
            total   += .counts[i]
            inLoops += .inLoops[i]
            text.appendFormat("  %: %, % in loops\n", label, .counts[i], .inLoops[i])
        }

        text.appendFormat("  Total: %, % in loops\n", total, inLoops)
        return text
    }
}

// Returns the kind of the test that leads to `block`, or [[Compiler.NoValue]] when the block does not stop the program.
private func stopOf(function: *IrFunction, block: u32)->u32
{
    const Library = 15_u32

    let last = function.terminatorOf(block)
    if last.op != .Trap
    {
        return NoValue
    }

    let it = function.blocks[block]
    return last.imm == cast(u8, IrTrap.Unreachable) and it.count > 1 ? Library : cast(u32, last.imm)
}

// Inlining a guard leaves a direct call to the registry in its caller.
private func isBorrowCheck(name: string)->bool
{
    switch name
    {
    case "Swag.__openBorrow", "Swag.__guardWrite", "Swag.__guardWriteSmall", "Swag.__guardRange": return true
    case "Swag.__valueBorrowEnter", "Swag.__valueBorrowStore", "Swag.__valueBorrowWrite": return true
    default: return false
    }
}
