#global internal

using Core

// Holds one block a value must be given a new version in, because several of its definitions meet.
struct Merge
{
    value: u32
    next:  u32     // Index of the next merge of the same block, or `NoValue`
}

// Describes the control flow of one function: predecessors, dominators and loops.
//
// Every pass needs a function without unreachable blocks and whose entry has no predecessor, which
// is what [[Compiler.CfgSimplifier]] leaves. The arrays are reused from one function to the next.
struct FlowGraph
{
    order:       Array!{u32}     // Blocks in reverse postorder
    dominator:   Array!{u32}     // Immediate dominator of each block, itself for the entry
    enter:       Array!{u32}     // Interval of each block in a walk of the dominator tree
    leave:       Array!{u32}
    firstChild:  Array!{u32}     // Dominator tree, as linked lists
    nextSibling: Array!{u32}
    loops:       Array!{FlowLoop}
    loopOf:      Array!{u32}     // Innermost loop of each block, or `NoValue`

    private
    {
        definitions:      Definitions     // What `describeValues` found last
        hasDefinitions:   bool
        successors:       Array!{u32}     // Two for each block, `NoValue` standing for none
        hasFrontiers:     bool
        hasLoops:         bool
        predecessorStart: Array!{u32}
        predecessors:     Array!{u32}
        visited:          Array!{u32}     // Blocks in the order of a depth-first walk
        number:           Array!{u32}     // Position of each block in `visited`
        parent:           Array!{u32}     // Block each one was reached from
        ancestor:         Array!{u32}     // State of `findDominators`, by position in `visited`
        semi:             Array!{u32}
        label:            Array!{u32}
        closest:          Array!{u32}
        stack:            Array!{u32}
        frontierHead:     Array!{u32}     // Dominance frontiers, as linked lists
        frontier:         Array!{Merge}
    }
}

// Holds one natural loop. A loop comes after the loops it contains.
struct FlowLoop
{
    header: u32
    parent: u32     // The loop around it, or `NoValue`
}

// The blocks that a block can go to.
struct Successors
{
    count:  u32     // The two sides of a test that go to one block count once
    first:  u32     // Or `NoValue`
    second: u32     // Or `NoValue`
}

impl Successors
{
    // Visits each side: a block to which both sides of a test go comes twice.
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(block: u32))
        when not ptr
    {
        scope(Up)
        {
            for side in [.first, .second] where side != NoValue
            {
                #inject(stmt, block = side, break = break to Up)
            }
        }
    }
}

// Lists the blocks that `inst`, the last instruction of a block, can go to.
#[Swag.Inline]
func successorsOf(inst: *const IrInst)->Successors
    where never writes
{
    switch inst.op
    {
    case .Jump:   return {1, inst.a, NoValue}
    case .Branch: return {inst.a == inst.b ? 1_u32 : 2, inst.a, inst.b}
    default:      return {0, NoValue, NoValue}
    }
}

impl IrFunction
{
    // Returns the last instruction of `block`.
    #[Swag.Inline]
    internal mtd terminatorOf(block: u32)->*IrInst
        where result from .code.buffer
        where never writes
    {
        let it = .blocks[block]
        return ref .code[it.first + it.count - 1]
    }

    // Returns the last instruction of a block that this function has.
    #[Swag.Inline]
    internal mtd const lastOf(block: *const IrBlock)->*const IrInst => ref .code[block.first + block.count - 1]

    internal mtd const terminatorOf(block: u32)->*const IrInst
        where result from .code.buffer
        where never writes
    {
        let it = .blocks[block]
        return ref .code[it.first + it.count - 1]
    }
}

impl FlowGraph
{
    // Returns the predecessors of `block`, each one once.
    #[Swag.Inline]
    mtd const predecessorsOf(block: u32)->[..] const u32
    {
        let first = .predecessorStart[block]
        return Swag.makeSlice(.predecessors.storage() + first, .predecessorStart[block + 1] - first)
    }

    // Tells whether every path to `other` goes through `block`.
    #[Swag.Inline]
    mtd const dominates(block, other: u32)->bool
        where never writes => .enter[block] <= .enter[other] and .leave[other] <= .leave[block]

    // Tells whether `block` is in `loop` or in a loop inside of it.
    mtd const isInLoop(block, loop: u32)->bool
    {
        var at = .loopOf[block]
        while at != NoValue
        {
            if at == loop
            {
                return true
            }

            at = .loops[at].parent
        }

        return false
    }

    // Writes the place of each block in [[order]], or `NoValue`, and returns whether a jump goes back in this order.
    internal mtd const rankBlocks(function: *const IrFunction, rank: *Array!{u32})->bool
    {
        reset(rank, function.blocks.count, NoValue)
        for block, i in .order
        {
            rank[block] = cast(u32, i)
        }

        for block in .order
        {
            let next = successorsOf(function.terminatorOf(block))
            if next.count > 0 and rank[next.first] <= rank[block] or next.count > 1 and rank[next.second] <= rank[block]
            {
                return true
            }
        }

        return false
    }

    // Finds only the predecessors and the order of the blocks, for a graph that never calls `build`.
    mtd buildOrder(function: *IrFunction)
    {
        if .readSuccessors(function)
        {
            .findPredecessors(function.blocks.count)
            .findOrder(function.blocks.count)
        }
    }

    // Finds the predecessors, the order of the blocks and the dominator tree.
    //
    // As long as the definitions of the values are known, the function is the same.
    // They only depend on the successors of the blocks, so nothing has to be done when these are the
    // ones of the previous call.
    mtd build(function: *IrFunction)
    {
        if .hasDefinitions
        {
            Swag.assert(.keepsSuccessors(function), "a pass changed the blocks without a call to forgetValues")
            return
        }

        if not .readSuccessors(function)
        {
            return
        }

        let count = function.blocks.count
        .hasFrontiers = false
        .hasLoops     = false
        .findPredecessors(count)
        .findOrder(count)
        .findDominators()

        reset(ref .firstChild, count, NoValue)
        reset(ref .nextSibling, count, NoValue)
        for i in .order.count - 1
        {
            // Going backward leaves the children in reverse postorder.
            let block  = .order[.order.count - 1 - i]
            let parent = .dominator[block]
            .nextSibling[block] = .firstChild[parent]
            .firstChild[parent] = block
        }

        .numberTree()
    }

    // Gives the definitions of the values of `function`, for which the graph is built.
    //
    // They are found once for all the passes that leave the code as it is, and stay until the next call that finds
    // other ones. After any other change of `function`, [[Compiler.FlowGraph.forgetValues]] must be called.
    mtd describeValues(function: *IrFunction)->*Definitions
    {
        if not .hasDefinitions or .definitions.isVariable.count != function.values.count
        {
            .definitions.build(function, me)
            .hasDefinitions = true
        }
        else
        {
            #static if #safety(Swag.SafetyWhat.Assert)
            {
                var expected: Definitions
                expected.build(function, me)
                Swag.assert(expected.isSame(ref .definitions), "a pass changed the code without a call to forgetValues")
            }
        }

        return ref .definitions
    }

    // States that the code of the function has changed.
    mtd forgetValues() { .hasDefinitions = false }

    // Finds the natural loops of a graph that is built.
    mtd findLoops()
        where ends .loopOf
        where ends .loops
        where ends .stack
    {
        if .hasLoops
        {
            return
        }

        .hasLoops = true
        reset(ref .loopOf, .dominator.count, NoValue)
        .loops.clear()

        // Inner headers come later in the order, so their loops exist when the outer ones are found.
        for i in .order.count
        {
            let header = .order[.order.count - 1 - i]
            .stack.clear()
            for latch in .predecessorsOf(header) where .dominates(header, latch)
            {
                .stack.add(latch)
            }

            if .stack.count == 0
            {
                continue
            }

            let loop = cast(u32, .loops.count)
            .loops.add(FlowLoop{header, NoValue})
            while .stack.count != 0
            {
                var block = .stack.popBack()
                let inner = .outermostLoop(block)
                if inner == loop
                {
                    continue
                }

                if inner == NoValue
                {
                    .loopOf[block] = loop
                }
                else
                {
                    .loops[inner].parent = loop
                    block = .loops[inner].header
                }

                if block != header
                {
                    .stack.add(.predecessorsOf(block))
                }
            }
        }
    }

    // Finds the dominance frontiers, which `placeMerges` needs.
    mtd findFrontiers()
        where ends .frontier
        where ends .frontierHead
    {
        if .hasFrontiers
        {
            return
        }

        .hasFrontiers = true
        reset(ref .frontierHead, .dominator.count, NoValue)
        .frontier.clear()
        for block in .order
        {
            let predecessors = .predecessorsOf(block)
            if predecessors.count < 2
            {
                continue
            }

            let stop = .dominator[block]
            for start in predecessors
            {
                var at = start
                while at != stop
                {
                    // The walks of two predecessors share their end.
                    let head = .frontierHead[at]
                    if head != NoValue and .frontier[head].value == block
                    {
                        break
                    }

                    .frontierHead[at] = cast(u32, .frontier.count)
                    deref append(ref .frontier) = Merge{block, head}
                    at = .dominator[at]
                }
            }
        }
    }

    // Tells whether a definition can meet another one somewhere. The frontiers must be known.
    mtd const hasMerges()->bool => .frontier.count != 0

    // Visits the frontier of `block`.
    #[Swag.Macro]
    mtd const visitFrontier(block: u32, stmt: #code(target: u32))
    {
        var at = .frontierHead[block]
        while at != NoValue
        {
            #inject(stmt, target = .frontier[at].value)
            at = .frontier[at].next
        }
    }
}

private impl FlowGraph
{
    // Tests whether the previous graph still describes the successors.
    mtd const keepsSuccessors(function: *const IrFunction)->bool
    {
        if .successors.count != function.blocks.count * 2
        {
            return false
        }

        for block in function.blocks.count
        {
            let next  = successorsOf(function.terminatorOf(cast(u32, block)))
            let known = .successors.storage() + block * 2
            if known[0] != next.first or known[1] != (next.count > 1 ? next.second : NoValue)
            {
                return false
            }
        }

        return true
    }

    // Lists the successors of every block, and tells whether they changed since the last call.
    mtd readSuccessors(function: *IrFunction)->bool
    {
        let count   = function.blocks.count
        var changed = .successors.count != count * 2
        if changed
        {
            reset(ref .successors, count * 2, NoValue)
        }

        for block in count
        {
            let next  = successorsOf(function.terminatorOf(cast(u32, block)))
            let known = .successors.storage() + block * 2
            if known[0] != next.first or known[1] != (next.count > 1 ? next.second : NoValue)
            {
                known[0] = next.first
                known[1] = next.count > 1 ? next.second : NoValue
                changed  = true
            }
        }

        return changed
    }

    mtd findPredecessors(count: u64)
    {
        reset(ref .predecessorStart, count + 1, 0)
        for next in .successors where next != NoValue
        {
            .predecessorStart[next] += 1
        }

        var total = 0_u32
        for block in count + 1
        {
            total += .predecessorStart[block]
            .predecessorStart[block] = total
        }

        // Filling from the end of each range moves its start where it belongs.
        reset(ref .predecessors, total, 0)
        for i in count
        {
            let block  = cast(u32, count - 1 - i)
            let first  = .successors[block * 2]
            let second = .successors[block * 2 + 1]
            if first != NoValue
            {
                .predecessorStart[first] -= 1
                .predecessors[.predecessorStart[first]] = block
            }

            if second != NoValue
            {
                .predecessorStart[second] -= 1
                .predecessors[.predecessorStart[second]] = block
            }
        }
    }

    mtd findOrder(count: u64)
    {
        const Finished = 0x8000_0000_u32

        reset(ref .number, count, NoValue)
        reset(ref .parent, count, 0)
        let order   = emplace(ref .order, count)
        let visited = emplace(ref .visited, count)
        let number  = .number.storage()

        // A visit adds up to three entries.
        let stack        = emplace(ref .stack, count * 3 + 1)
        var depth        = 1_u64
        var finishCount  = 0_u64
        var visitedCount = 0_u32
        stack[0] = 0
        while depth != 0
        {
            depth -= 1
            let top = stack[depth]
            if top & Finished
            {
                order[finishCount] = top & ~Finished
                finishCount        += 1
                continue
            }

            if number[top] != NoValue
            {
                continue
            }

            number[top]  = visitedCount
            visited[visitedCount] = top
            visitedCount += 1
            stack[depth] = top | Finished
            depth        += 1

            // The first successor is walked last, so it follows its block in the final order. The
            // last block to add another one is the one that reaches it first.
            let first  = .successors[top * 2]
            let second = .successors[top * 2 + 1]
            if first != NoValue and number[first] == NoValue
            {
                .parent[first] = top
                stack[depth]   = first
                depth          += 1
            }

            if second != NoValue and number[second] == NoValue
            {
                .parent[second] = top
                stack[depth]    = second
                depth           += 1
            }
        }

        .order.resize(finishCount)
        .visited.resize(visitedCount)
        Slice.reverse(.order.toSlice())
    }

    // Finds the immediate dominators with the Semi-NCA algorithm of Georgiadis, which stays fast when
    // a block has thousands of predecessors.
    //
    // Blocks are named by their number in the depth-first walk here.
    mtd findDominators()
    {
        let count    = cast(u32, .visited.count)
        let ancestor = emplace(ref .ancestor, count)
        let closest  = emplace(ref .closest, count)
        let semi     = emplace(ref .semi, count)
        let label    = emplace(ref .label, count)
        for block, i in .visited
        {
            let parent = .number[.parent[block]]
            ancestor[i] = parent
            closest[i]  = parent
            semi[i]     = cast(u32, i)
            label[i]    = cast(u32, i)
        }

        // The semidominator is the earliest block that reaches this one through later ones only.
        for turn in count - 1
        {
            let at    = count - 1 - turn
            var best  = .ancestor[at]
            let block = .visited[at]
            for i in .predecessorStart[block] until .predecessorStart[block + 1]
            {
                let start = .number[.predecessors[i]]
                let from  = .ancestor[start] < at + 1 ? .label[start] : .earliestLabel(start, at + 1)
                best = Swag.min(best, .semi[from])
            }

            .semi[at] = best
        }

        reset(ref .dominator, count, 0)
        for at in 1 until count
        {
            var best = .closest[at]
            while best > .semi[at]
            {
                best = .closest[best]
            }

            .closest[at] = best
            .dominator[.visited[at]] = .visited[best]
        }
    }

    // Returns the block with the earliest semidominator among `start` and its ancestors from
    // `firstDone` on, and shortens the way for the next search.
    mtd earliestLabel(start, firstDone: u32)->u32
    {
        var at = start
        .stack.clear()
        while .ancestor[at] >= firstDone
        {
            deref append(ref .stack) = at
            at = .ancestor[at]
        }

        while .stack.count != 0
        {
            let lower = .stack.popBack()
            .ancestor[lower] = .ancestor[at]
            if .semi[.label[at]] < .semi[.label[lower]]
            {
                .label[lower] = .label[at]
            }

            at = lower
        }

        return .label[start]
    }

    mtd numberTree()
    {
        reset(ref .enter, .dominator.count, 0)
        reset(ref .leave, .dominator.count, 0)

        var clock = 0_u32
        var block = 0_u32
        for
        {
            .enter[block] = clock
            clock         += 1
            if .firstChild[block] != NoValue
            {
                block = .firstChild[block]
                continue
            }

            // Goes up until a block has a sibling to visit.
            for
            {
                .leave[block] = clock
                clock         += 1
                if block == 0
                {
                    return
                }

                if .nextSibling[block] != NoValue
                {
                    block = .nextSibling[block]
                    break
                }

                block = .dominator[block]
            }
        }
    }

    mtd const outermostLoop(block: u32)->u32
    {
        var loop = .loopOf[block]
        while loop != NoValue and .loops[loop].parent != NoValue
        {
            loop = .loops[loop].parent
        }

        return loop
    }

    // States in `isClosed` that `loop` and the ones around it stay as they are.
    internal mtd const closeAround(isClosed: *Array!{bool}, loop: u32)
    {
        var at = loop
        while at != NoValue and not isClosed[at]
        {
            isClosed[at] = true
            at = .loops[at].parent
        }
    }

    // Closes the loops of more than `limit` instructions. `sizes` has those of each loop alone, and gets those of the ones inside.
    internal mtd const closeLong(isClosed: *Array!{bool}, sizes: [..] u32, limit: u32)
    {
        for loop, i in .loops
        {
            if sizes[i] > limit
            {
                .closeAround(isClosed, cast(u32, i))
            }

            if loop.parent != NoValue
            {
                sizes[loop.parent] += sizes[i]
            }
        }
    }
}

// Gives `variable` another name until [[Compiler.restoreNames]] takes back what `saved` holds.
#[Swag.Inline]
func rename(names: *Array!{u32}, saved: *Array!{Merge}, variable, name: u32)
    where ends saved
{
    deref append(saved) = Merge{variable, names[variable]}
    names[variable]     = name
}

// Gives back the names that the variables had when `saved` had `mark` elements.
#[Swag.Inline]
func restoreNames(names: *Array!{u32}, saved: *Array!{Merge}, mark: u32)
{
    while saved.count > mark
    {
        let it = saved.popBack()
        names[it.value] = it.next
    }
}

// Gives `array` `count` elements that the caller must write before it reads them.
#[Swag.Inline]
func emplace!{T}(array: *Array!{T}, count: u64)->[*] T
    where ends array
{
    array.clear()
    return array.emplaceAddress(cast(u32, count))
}

// Adds one element to `array`, that the caller must write before it reads it.
#[Swag.Inline]
func append!{T}(array: *Array!{T})->*T
    where ends array
{
    return array.emplaceAddress()
}

// Adds `value` to `array` and returns its index.
#[Swag.Inline]
func addIndexed!{T}(array: *Array!{T}, value: T)->u32
    where ends array
{
    array.add(value)
    return cast(u32, array.count - 1)
}

// Gives back the storage that `array` does not use, when it is worth a copy.
//
// The caller must not have the address of one of its elements.
func fit!{T}(array: *Array!{T})
{
    if array.capacity - array.count <= array.count / 8
    {
        return
    }

    var small: Array!{T}
    if array.count
    {
        small.reserve(array.count)
        small.add(array.toSlice())
    }

    deref array = #move small
}

// Gives `array` `count` elements equal to `value`.
#[Swag.Inline]
func reset!{T}(array: *Array!{T}, count: u64, value: T)
    where ends array
{
    let first = emplace(array, count)
    #static if T == bool
    {
        if count
        {
            Memory.set(first, cast(u8, value), count)
        }
    }
    else
    {
        array.fill(value)
    }
}

// Walks the dominator tree, entering each block before the ones it dominates and leaving it after. The walk is over
// once every block was entered: it does not leave the last ones.
struct TreeWalk
{
    block:  u32      // Block being entered or left
    leaves: bool     // The walk leaves `block`
    mark:   u32      // Set by the caller when it enters `block`, and given back when the walk leaves it

    private
    {
        stack:   Array!{Merge}
        entered: u32     // Number of blocks that were entered
    }
}

impl TreeWalk
{
    mtd start()
    {
        .stack.clear()
        .leaves  = false
        .block   = NoValue
        .entered = 0
    }

    // Goes to the next block to enter or to leave. Returns false when the walk is over.
    mtd next(graph: *const FlowGraph)->bool
        where ends .stack
    {
        if .entered == graph.order.count
        {
            return false
        }

        if .block == NoValue
        {
            .block   = 0
            .entered = 1
            return true
        }

        if not .leaves
        {
            deref append(ref .stack) = Merge{.block, .mark}
            let child = graph.firstChild[.block]
            if child != NoValue
            {
                .block   = child
                .entered += 1
                return true
            }
        }
        else
        {
            let sibling = graph.nextSibling[.block]
            if sibling != NoValue
            {
                .block   = sibling
                .leaves  = false
                .entered += 1
                return true
            }
        }

        let top = .stack.popBack()
        .block  = top.value
        .mark   = top.next
        .leaves = true
        return true
    }
}
