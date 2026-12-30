#global internal

using Core

// Compares two numbers in a loop instead of computing the difference that only its end reads.
//
// ```text
// while true                              while true
// {                                       {
//     d = extend x - extend y                 if x != y
//     if d != 0                               {
//     {                                           return extend x - extend y
//         return d                            }
//     }                                   }
// }
// ```
//
// A comparison of texts gives the difference of the first letters that are not the same: the turns before only need to
// know whether they are. The comparison also takes the numbers as they are read, without more bits.
struct DifferenceTester
{
    private
    {
        definitions: maybe *Definitions
        moves:       Array!{DifferenceMove}
        isGone:      Array!{bool}     // Instructions that moved
        code:        Array!{IrInst}
    }
}

// Holds a difference that moves to the start of `block`, with the extensions that only it reads.
private struct DifferenceMove
{
    block: u32
    insts: [3] IrInst
    count: u32
}

private const MaxMoves = 16_u64     // For one function

impl DifferenceTester
{
    // Changes `function`, and tells whether it did. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where .definitions keeps graph
        where ends .code
        where ends .isGone
        where ends .moves
        where function.code keeps me
        where .code keeps function
    {
        if graph.loops.isEmpty()
        {
            return false
        }

        .definitions = graph.describeValues(function)
        .moves.clear()
        for block in graph.order where graph.loopOf[block] != NoValue and .moves.count < MaxMoves
        {
            .change(function, graph, block)
        }

        if .moves.isEmpty()
        {
            return false
        }

        .rebuild(function)
        return true
    }
}

private impl DifferenceTester
{
    // Returns the instruction of `block` that alone writes `value`, or `NoValue`.
    mtd homeIn(function: *IrFunction, value, block: u32)->u32
    {
        let at    = .definitions!.isVariable[value] ? NoValue : .definitions.at[value]
        let range = function.blocks[block]
        return at != NoValue and at >= range.first and at < range.first + range.count ? at : NoValue
    }

    mtd change(function: *IrFunction, graph: *const FlowGraph, block: u32)
    {
        let last = function.terminatorOf(block)
        if last.op != .Branch or last.a == last.b
        {
            return
        }

        let testAt = .homeIn(function, last.dst, block)
        if testAt == NoValue
        {
            return
        }

        let test = ref function.code[testAt]
        if (test.op != .Eq and test.op != .Ne) or not isInteger(test.type)
        {
            return
        }

        let zero    = .definitions!.isVariable[test.b] ? NoValue : .definitions.at[test.b]
        let value   = test.a
        let place   = .homeIn(function, value, block)
        let isTried = place != NoValue and
                      function.code[place].op == .Sub and
                      zero != NoValue and
                      function.code[zero].op == .Const and
                      function.code[zero].imm == 0
        if not isTried
        {
            return
        }

        // The operands must still be there where the difference goes.
        let sum    = function.code[place]
        let target = test.op == .Ne ? last.a : last.b
        if .definitions.isVariable[sum.a] or
           .definitions.isVariable[sum.b] or
           graph.isInLoop(target, graph.loopOf[block]) or
           graph.predecessorsOf(target).count != 1 or
           .isReadBefore(function, graph, value, testAt, target)
        {
            return
        }

        .isGone.resize(function.code.count)
        .isGone[place] = true

        // Two numbers with more bits are equal when the numbers that they come from are.
        var move = DifferenceMove{block: target}

        // A bounds check on the second load may separate the two extensions.
        // Both extended values have a single definition. Keep loop invariants where they are.
        let one    = .definitions.at[sum.a]
        let two    = .definitions.at[sum.b]
        let left   = one != NoValue ? function.code[one] : IrInst{}
        let right  = two != NoValue ? function.code[two] : IrInst{}
        let isSame = one != NoValue and
                     two != NoValue and
                     one != two and
                     graph.loopOf[.definitions.block[sum.a]] == graph.loopOf[block] and
                     graph.loopOf[.definitions.block[sum.b]] == graph.loopOf[block] and
                     left.op == right.op and
                     (left.op == .ExtendU or left.op == .ExtendS) and
                     function.values[left.a] == function.values[right.a] and
                     not .definitions.isVariable[left.a] and
                     not .definitions.isVariable[right.a]
        test.a = isSame ? left.a : sum.a
        test.b = isSame ? right.a : sum.b
        if isSame
        {
            test.type = function.values[left.a]
            for at in [one, two]
            {
                if not .isRead(function, function.code[at].dst, place)
                {
                    .isGone[at] = true
                    move.insts[move.count] = function.code[at]
                    move.count  += 1
                }
            }
        }

        move.insts[move.count] = sum
        move.count += 1
        .moves.add(move)
    }

    // Tells whether something else than the test at `except` reads `value` outside of `target` and of what follows it only.
    mtd isReadBefore(function: *IrFunction, graph: *const FlowGraph, value, except, target: u32)->bool
    {
        var isFound = false
        for block in graph.order where not graph.dominates(target, block)
        {
            let range = function.blocks[block]
            for at in range.first until range.first + range.count where at != except
            {
                visitReads(function, ref function.code[at])
                {
                    isFound = isFound or deref operand == value
                }
            }

            if isFound
            {
                return true
            }
        }

        return false
    }

    // Tells whether something else than the instruction at `except` reads `value`.
    mtd isRead(function: *IrFunction, value, except: u32)->bool
    {
        var isFound = false
        for at in cast(u32, function.code.count) where at != except
        {
            visitReads(function, ref function.code[at])
            {
                isFound = isFound or deref operand == value
            }
        }

        return isFound
    }

    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        for ref block, i in function.blocks
        {
            let first = cast(u32, .code.count)
            for ref move in .moves where move.block == i
            {
                .code.add(move.insts[0 until move.count])
            }

            for at in block.first until block.first + block.count where not .isGone[at]
            {
                .code.add(function.code[at])
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        .isGone.clear()
        swap(ref function.code, ref .code)
    }
}
