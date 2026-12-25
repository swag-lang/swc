#global internal

using Core

// Asks first whether two keys are equal, when what differs between two smaller answers is a short choice.
//
// ```text
// if a < b { at = c }                 if a == b { if a2 < b2 { at = c } }
// else if a == b                      else if a < b { at = c }
//     if a2 < b2 { at = c }
// ```
//
// Nothing tells which of two keys is the smallest, and a jump that is not guessed costs more than what it avoids. They are
// seldom equal, which a jump guesses well. The choice that is left has no other test inside, and
// [[Compiler.IfConverter]] can make it without a jump.
struct TieSplitter
{
    private
    {
        definitions: maybe *Definitions
        plans:       Array!{TiePlan}
        planOf:      Array!{u32}     // Plan of each block that starts or ends a pair of tests, or `NoValue`
        renamed:     Array!{u32}     // Value of a copied block that stands for each one, or `NoValue`
        code:        Array!{IrInst}
        blocks:      Array!{IrBlock}
        blockCount:  u32     // With the copies to add
    }
}

// Holds two tests in a row: `head` asks for an order, and `inner` for an equality when this order does not hold.
private struct TiePlan
{
    head:       u32
    inner:      u32               // `NoValue` when the equality is apart already
    tie:        u32 = NoValue     // Where equal keys go, when it only comes after `inner`, which is just before
    order:      u32               // Instruction that compares the order
    yes:        u32               // Where the order leads
    no:         u32               // Where neither the order nor the equality leads
    yesCopy:    u32 = NoValue     // New block that replaces `yes` after this order, if any
    noCopy:     u32 = NoValue     // The same for `no`
    isOrderYes: bool              // The condition holds when the order does
    isTieYes:   bool              // The condition of `inner` holds when the keys are equal
}

impl TieSplitter
{
    // Changes `function`, and tells whether it did. `graph` must be built.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where .definitions keeps graph
        where ends .code
        where ends .blocks
        where function.blocks keeps me
        where .blocks keeps function
        where ends function.values
        where ends .planOf
        where ends .plans
        where ends .renamed
        where function.code keeps me
        where .code keeps function
    {
        .plans.clear()
        .blockCount = cast(u32, function.blocks.count)
        for block in graph.order
        {
            let last = function.terminatorOf(block)
            if last.op != .Branch or last.a == last.b
            {
                continue
            }

            if .plans.isEmpty()
            {
                .definitions = graph.describeValues(function)
            }

            if not .plan(function, graph, block, true) and not .plan(function, graph, block, false)
            {
                .planChoice(function, graph, block)
            }
        }

        if .plans.isEmpty()
        {
            return false
        }

        .rebuild(function)
        return true
    }
}

private impl TieSplitter
{
    // Adds the pair of tests that starts at `head`, if any. `isOrderYes` tells which way of its branch is not the other test.
    mtd plan(function: *IrFunction, graph: *const FlowGraph, head: u32, isOrderYes: bool)->bool
    {
        let last  = function.terminatorOf(head)
        let inner = isOrderYes ? last.b : last.a
        let yes   = isOrderYes ? last.a : last.b
        let next  = function.terminatorOf(inner)
        let known = unwrap .definitions
        if inner == head or
           next.op != .Branch or
           next.a == next.b or
           graph.predecessorsOf(inner).count != 1 or
           known.isVariable[last.dst] or
           known.isVariable[next.dst]
        {
            return false
        }

        let order = known.at[last.dst]
        let tie   = known.at[next.dst]
        if order == NoValue or tie == NoValue
        {
            return false
        }

        // Equal keys must go to the second test: `a < b` does not hold then, and `a <= b` does.
        let first     = ref function.code[order]
        let second    = ref function.code[tie]
        let isTieYes  = isEquality(second.op)
        let no        = isTieYes ? next.b : next.a
        let isOrdered = isOrderYes ? isStrictOrder(first.op) : isLooseOrder(first.op)
        if not isOrdered or
           not isTieYes and
           not isInequality(second.op) or
           not areSameKeys(first, second) or
           no == yes or
           no == inner or
           yes == inner
        {
            return false
        }

        if not .isAlone(function, inner, tie) or not .isStill(function, head, order)
        {
            return false
        }

        let equal = isTieYes ? next.a : next.b
        let after = equal == inner + 1 and graph.predecessorsOf(equal).count == 1 ? equal : NoValue
        return .addPlan(function, graph, TiePlan{head: head, inner: inner, tie: after, order: order, yes: yes, no: no, isOrderYes: isOrderYes, isTieYes: isTieYes})
    }

    // Gives the branch of `block` sides of its own when it asks for the order of two keys that are not equal.
    //
    // A function that compares two records splits its tests before it goes in the ones that call it, and only these show what
    // the answer changes.
    mtd planChoice(function: *IrFunction, graph: *const FlowGraph, block: u32)
    {
        let before = graph.predecessorsOf(block)
        let last   = function.terminatorOf(block)
        let known  = unwrap .definitions
        if before.count != 1 or known.isVariable[last.dst]
        {
            return
        }

        let previous = function.terminatorOf(before[0])
        if previous.op != .Branch or previous.a == previous.b or known.isVariable[previous.dst]
        {
            return
        }

        let order = known.at[last.dst]
        let tie   = known.at[previous.dst]
        if order == NoValue or tie == NoValue
        {
            return
        }

        let first  = ref function.code[order]
        let second = ref function.code[tie]
        let isTie  = isEquality(second.op) and block == previous.b or isInequality(second.op) and block == previous.a
        if isTie and (isStrictOrder(first.op) or isLooseOrder(first.op)) and areSameKeys(first, second)
        {
            discard .addPlan(function, graph, TiePlan{head: block, inner: NoValue, order: order, yes: last.a, no: last.b, isOrderYes: true, isTieYes: true})
        }
    }

    // Adds `wanted` when its last choice is short, with the copies it needs.
    mtd addPlan(function: *IrFunction, graph: *const FlowGraph, wanted: TiePlan)->bool
    {
        // One side can be where the other one goes.
        let isYesShort = .isShort(function, wanted.yes)
        let isNoShort  = .isShort(function, wanted.no)
        let a          = function.terminatorOf(wanted.yes)
        let b          = function.terminatorOf(wanted.no)
        let isBoth     = isYesShort and isNoShort and a.op == b.op and (a.op == .Return or a.a == b.a)
        let isYesOnly  = isYesShort and a.op == .Jump and a.a == wanted.no
        let isNoOnly   = isNoShort and b.op == .Jump and b.a == wanted.yes
        if not isBoth and not isYesOnly and not isNoOnly
        {
            return false
        }

        // Another block that leads to a side keeps it, and the choice receives a copy.
        var plan   = wanted
        let hasYes = (isBoth or isYesOnly) and graph.predecessorsOf(wanted.yes).count != 1
        let hasNo  = (isBoth or not isYesOnly) and graph.predecessorsOf(wanted.no).count != 1
        if wanted.inner == NoValue and not hasYes and not hasNo
        {
            return false
        }

        if hasYes
        {
            plan.yesCopy = .blockCount
            .blockCount  += 1
        }

        if hasNo
        {
            plan.noCopy = .blockCount
            .blockCount += 1
        }

        .plans.add(plan)
        return true
    }

    // Tells whether `block` only computes the comparison at `tie`, and constants.
    mtd isAlone(function: *IrFunction, block, tie: u32)->bool
    {
        let it = function.blocks[block]
        for at in it.first until it.first + it.count - 1
        {
            let inst = ref function.code[at]
            if inst.op != .Nop and
               at != tie and
               (inst.op != .Const or .definitions!.isVariable[inst.dst])
            {
                return false
            }
        }

        return tie >= it.first and tie < it.first + it.count
    }

    // Tells whether the comparison at `order` is in `block`, and what it reads stays the same until the end.
    mtd isStill(function: *IrFunction, block, order: u32)->bool
    {
        let it   = function.blocks[block]
        let test = function.code[order]
        if order < it.first or order >= it.first + it.count
        {
            return false
        }

        for at in order + 1 until it.first + it.count
        {
            let inst = ref function.code[at]
            if writesValue(inst) and (inst.dst == test.a or inst.dst == test.b)
            {
                return false
            }
        }

        return true
    }

    // Tells whether `block` only gives a few integers, then goes on or returns one.
    mtd isShort(function: *IrFunction, block: u32)->bool
    {
        const MaxSize = 4_u32

        let it   = function.blocks[block]
        let last = function.terminatorOf(block)
        if it.count > MaxSize or last.op != .Jump and (last.op != .Return or not isInteger(last.type))
        {
            return false
        }

        for at in it.first until it.first + it.count - 1
        {
            let inst = ref function.code[at]
            switch inst.op
            {
            case .Nop:
                break

            case .Copy, .Const, .Add, .Sub:
                if not isInteger(inst.type)
                {
                    return false
                }

            default:
                return false
            }
        }

        return true
    }

    mtd rebuild(function: *IrFunction)
    {
        reset(ref .planOf, function.blocks.count, NoValue)
        reset(ref .renamed, function.values.count, NoValue)
        for ref it, i in .plans
        {
            .planOf[it.head] = cast(u32, i)
            if it.inner != NoValue
            {
                .planOf[it.inner] = cast(u32, i)
            }
        }

        .code.clear()
        .blocks.clear()
        for ref block, i in function.blocks
        {
            let first = cast(u32, .code.count)
            let index = .planOf[i]
            if index == NoValue
            {
                .code.add(rangeOf(ref function.code, block.first, block.count))
            }
            else if .plans[index].inner == NoValue
            {
                .code.add(rangeOf(ref function.code, block.first, block.count - 1))
                .choose(function, ref .plans[index])
            }
            else if .plans[index].head == i
            {
                .askTie(function, ref .plans[index])
            }
            else
            {
                .choose(function, ref .plans[index])
            }

            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        for ref plan in .plans
        {
            for side in [plan.yesCopy, plan.noCopy] where side != NoValue
            {
                .copyBlock(function, side == plan.yesCopy ? plan.yes : plan.no)
            }
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
        for ref plan in .plans where plan.tie != NoValue and .planOf[plan.tie] == NoValue
        {
            // The way of equal keys comes first, where the backend can take it out of a loop.
            let last = function.terminatorOf(plan.head)
            swap(ref function.blocks[plan.inner], ref function.blocks[plan.tie])
            swap(ref last.a, ref last.b)
        }
    }

    // Writes the first block of `plan`, which now asks for the equality.
    mtd askTie(function: *IrFunction, plan: *const TiePlan)
    {
        let head  = function.blocks[plan.head]
        let inner = function.blocks[plan.inner]
        var last  = function.code[inner.first + inner.count - 1]
        if plan.isTieYes
        {
            last.b = plan.inner
        }
        else
        {
            last.a = plan.inner
        }

        .code.add(rangeOf(ref function.code, head.first, head.count - 1))
        .code.add(rangeOf(ref function.code, inner.first, inner.count - 1))
        .code.add(last)
    }

    // Writes the second block of `plan`, or the end of its only one, which asks for the order of two different keys.
    mtd choose(function: *IrFunction, plan: *const TiePlan)
    {
        let yes  = plan.yesCopy == NoValue ? plan.yes : plan.yesCopy
        let no   = plan.noCopy == NoValue ? plan.no : plan.noCopy
        var test = function.code[plan.order]
        var last = deref function.terminatorOf(plan.head)
        test.dst = function.addValue(function.values[test.dst])
        last.dst = test.dst
        last.a   = plan.isOrderYes ? yes : no
        last.b   = plan.isOrderYes ? no : yes
        .code.add(test)
        .code.add(last)
    }

    // Adds a copy of `block`, where what only this block reads becomes values of its own.
    mtd copyBlock(function: *IrFunction, block: u32)
    {
        let it    = function.blocks[block]
        let first = cast(u32, .code.count)
        for at in it.first until it.first + it.count where function.code[at].op != .Nop
        {
            var inst = function.code[at]
            visitReads(function, ref inst)
            {
                if deref operand < .renamed.count and .renamed[deref operand] != NoValue
                {
                    deref operand = .renamed[deref operand]
                }
            }

            if writesValue(ref inst) and not .definitions!.isVariable[inst.dst]
            {
                let value = function.addValue(function.values[inst.dst])
                .renamed[inst.dst] = value
                inst.dst = value
            }

            .code.add(inst)
        }

        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
    }
}

private func isEquality(op: IrOp)->bool    => op == .Eq or op == .EqF
private func isInequality(op: IrOp)->bool  => op == .Ne or op == .NeF
private func isStrictOrder(op: IrOp)->bool => op == .LtS or op == .LtU or op == .LtF
private func isLooseOrder(op: IrOp)->bool  => op == .LeS or op == .LeU or op == .LeF

// Tells whether two comparisons read the same two values, in any order.
private func areSameKeys(one, two: *const IrInst)->bool
{
    return one.type == two.type and (one.a == two.a and one.b == two.b or one.a == two.b and one.b == two.a)
}
