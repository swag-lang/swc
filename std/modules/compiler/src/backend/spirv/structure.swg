#global internal

using Core

// Names the parts of a program whose loops and choices each tell where they end.
enum FlowKind: u8
{
    Code         // The instructions of a block, without the last one
    Choice       // Runs one of two lists
    Loop         // Runs a list again until something leaves it
    Scope        // Runs a list once, which can be left early when `isUsed`
    Break        // Goes to what follows `owner`
    Continue     // Starts the next turn of the loop `owner`
    Assign       // Gives a constant to a value
    Return       // Ends the function
    Stop         // Is never reached
}

// Holds one part of the program. The parts of a list are linked.
struct FlowNode
{
    kind:     FlowKind
    isUsed:   bool              // Something leaves the scope early
    isFlag:   bool              // The choice compares `value` with `constant`
    next:     u32 = NoValue     // What comes after in the same list
    block:    u32 = NoValue     // Block of a `Code`, or first block of a `Loop` or of a `Scope`
    target:   u32 = NoValue     // Block that comes after the part, or that an exit goes to
    first:    u32 = NoValue     // List of the part, or the one of a choice whose condition holds
    second:   u32 = NoValue     // The other list of a choice
    value:    u32 = NoValue     // Condition of a choice, or value of an `Assign`
    constant: u32
    owner:    u32 = NoValue     // Loop or scope that an exit leaves
    detour:   u32 = NoValue     // First exit that crosses the loop or the scope
}

// Tells that an exit crosses a loop or a scope: it leaves it like any other exit, and goes on after it.
struct FlowDetour
{
    next:     u32     // The next one of the same part, or `NoValue`
    kind:     FlowKind
    owner:    u32
    target:   u32
    constant: u32     // Value of the flag that tells it
}

// Turns the blocks of a function into nested loops and choices, as SPIR-V wants them.
//
// The code of Swag has no `goto`, so its graph can always be written this way: a block goes where its immediate
// dominator needs it, and one that several others lead to comes after a scope that they leave. This is the method of
// "Beyond Relooper" by N. Ramsey, with a place after each loop for what follows it. Most scopes are only left at their
// end and disappear.
struct FlowStructure
{
    nodes:   Array!{FlowNode}
    detours: Array!{FlowDetour}
    root:    u32     // First part of the function
    flags:   u32     // Number of values added to tell where an exit goes
    scopes:  u32     // Number of scopes that are left early

    private
    {
        function: maybe *IrFunction
        graph:    maybe *FlowGraph
        rank:     Array!{u32}     // Place of each block in reverse postorder
        loopFrom: Array!{u32}     // Loop that each block starts, or `NoValue`
        frames:   Array!{Frame}
        reached:  Array!{u64}     // Exits of a loop that lead to each block
        exits:    Array!{u32}
    }
}

// Describes a loop or a scope around what is being placed.
private struct Frame
{
    node:   u32
    target: u32     // Block that comes after it
    header: u32     // First block of a loop, or `NoValue`
}

private struct FlowList
{
    first: u32 = NoValue
    last:  u32 = NoValue
}

impl FlowStructure
{
    // Finds the structure of `function`, for which `graph` is built. It can add values to the function.
    mtd build(function: *IrFunction, graph: *FlowGraph)
        where .function keeps function
        where .graph keeps graph
    {
        .nodes.clear()
        .detours.clear()
        .frames.clear()
        .flags    = 0
        .scopes   = 0
        .function = function
        .graph    = graph
        graph.findLoops()

        reset(ref .rank, function.blocks.count, NoValue)
        for block, i in graph.order
        {
            .rank[block] = cast(u32, i)
        }

        reset(ref .loopFrom, function.blocks.count, NoValue)
        for loop, i in graph.loops
        {
            .loopFrom[loop.header] = cast(u32, i)
        }

        .root = .place(0, NoValue).first
        .resolve(.root)
    }
}

// ------------------------------------------------------------------------------------------------
// Places of the blocks
private impl FlowStructure
{
    mtd addNode(node: FlowNode)->u32
    {
        .nodes.add(node)
        return cast(u32, .nodes.count - 1)
    }

    mtd listOf(node: FlowNode)->FlowList
    {
        let index = .addNode(node)
        return {index, index}
    }

    mtd join(list: *FlowList, added: FlowList)
    {
        if added.first == NoValue
        {
            return
        }

        if list.first == NoValue
        {
            deref list = added
            return
        }

        .nodes[list.last].next = added.first
        list.last = added.last
    }

    // Places a block and what it dominates. What reaches the end of the list goes to `next`.
    mtd place(block, next: u32)->FlowList
    {
        return .placeWithin(block, next, .loopFrom[block] == NoValue ? .Code : .Loop)
    }

    // Places a loop, then what follows it.
    mtd placeLoop(block, next: u32)->FlowList
    {
        let target  = .targetOfLoop(.loopFrom[block])
        let isOwner = target != NoValue and .graph!.dominates(block, target) and not .isTarget(target)
        let node    = .addNode({kind: .Loop, block: block, target: target})
        .frames.add(Frame{node, target, block})
        let body = .placeWithin(block, block, .Code)
        discard .frames.popBack()
        .nodes[node].first = body.first

        var list = FlowList{node, node}
        if target != NoValue
        {
            .join(ref list, isOwner ? .place(target, next) : .goTo(target, next))
        }

        return list
    }

    // Places the instructions of a block or the loop that it starts, then each block that it dominates and that
    // several others lead to.
    //
    // For a loop, these are the blocks after it. For the instructions of its first block, they are those of the loop.
    mtd placeWithin(block, next: u32, kind: FlowKind)->FlowList
    {
        // The last one comes first.
        let graph = unwrap .graph
        let loop  = .loopFrom[block]
        let base  = .frames.count
        var child = graph.firstChild[block]
        while child != NoValue
        {
            let isHere = kind != .Loop or not graph.isInLoop(child, loop)
            if isHere and .entriesOf(child) > 1 and not .isTarget(child) and not .isEnd(child)
            {
                var at = .frames.count
                .frames.add(Frame{NoValue, child, NoValue})
                while at > base and .rank[.frames[at - 1].target] < .rank[child]
                {
                    .frames[at] = .frames[at - 1]
                    at -= 1
                }

                .frames[at] = Frame{NoValue, child, NoValue}
            }

            child = graph.nextSibling[child]
        }

        let count = .frames.count - base
        for i in count
        {
            .frames[base + i].node = .addNode({kind: .Scope, block: block, target: .frames[base + i].target})
        }

        let after = count != 0 ? .frames.back().target : next
        var list  = kind == .Loop ? .placeLoop(block, after) : .placeCode(block, after)
        for i in count
        {
            let frame = .frames.popBack()
            .nodes[frame.node].first = list.first
            list = {frame.node, frame.node}
            .join(ref list, .place(frame.target, i + 1 < count ? .frames.back().target : next))
        }

        return list
    }

    // Places the instructions of a block, then the ways that it can take.
    mtd placeCode(block, next: u32)->FlowList
    {
        let last = deref .function!.terminatorOf(block)
        var list = .listOf({kind: .Code, block: block})
        switch last.op
        {
        case .Jump:
            .join(ref list, .goTo(last.a, next))

        case .Branch:
            let node   = .addNode({kind: .Choice, block: block, target: next, value: last.dst})
            let first  = .goTo(last.a, next)
            let second = .goTo(last.b, next)
            .nodes[node].first  = first.first
            .nodes[node].second = second.first
            .join(ref list, {node, node})

        case .Return:
            .join(ref list, .listOf({kind: .Return, block: block}))

        default:
            .join(ref list, .listOf({kind: .Stop}))
        }

        return list
    }

    // Goes to a block from the end of a list that is followed by `next`.
    mtd goTo(block, next: u32)->FlowList
    {
        if block == next
        {
            return {}
        }

        var at = .frames.count
        while at != 0
        {
            at -= 1
            let frame = .frames[at]
            if frame.header == block
            {
                return .listOf({kind: .Continue, target: block, owner: frame.node})
            }

            if frame.target == block
            {
                .nodes[frame.node].isUsed = true
                return .listOf({kind: .Break, target: block, owner: frame.node})
            }
        }

        return .place(block, next)
    }

    // Tells whether a block only ends the program. Each way to it does the same by itself: leaving a scope early for
    // that costs more, because the drivers of Mesa make a loop of such a scope.
    mtd const isEnd(block: u32)->bool => .function!.blocks[block].count == 1 and .function.terminatorOf(block).op == .Return

    mtd const isTarget(block: u32)->bool
    {
        for frame in .frames where frame.target == block
        {
            return true
        }

        return false
    }

    // Returns the number of blocks that lead to `block`, but those that start its loop again.
    mtd const entriesOf(block: u32)->u32
    {
        var count = 0_u32
        for from in .graph!.predecessorsOf(block) where .rank[from] < .rank[block]
        {
            count += 1
        }

        return count
    }

    // Returns the block that `block` leads to when it only gives values to variables, for other exits to go there too.
    mtd afterCopies(block, header: u32)->u32
    {
        let function = unwrap .function
        let last     = function.terminatorOf(block)
        let range    = function.blocks[block]
        for at in range.first until range.first + range.count - 1 where function.code[at].op != .Copy and function.code[at].op != .Const
        {
            return block
        }

        let isShared = last.op == .Jump and .entriesOf(last.a) > 1 and .graph!.dominates(header, last.a)
        return isShared and .rank[last.a] > .rank[block] ? last.a : block
    }

    // Chooses the block that comes after a loop, among those that its exits lead to, or returns `NoValue`.
    //
    // The code between an exit and this block is written in the loop, where the invocations that leave it run it at
    // different times. The exit of the first block is the end of a `while` or of a `for`, so it is the best one.
    mtd targetOfLoop(loop: u32)->u32
    {
        let graph    = unwrap .graph
        let function = unwrap .function
        let header   = graph.loops[loop].header
        .exits.clear()
        for block in graph.order where graph.isInLoop(block, loop)
        {
            let ways = successorsOf(function.terminatorOf(block))
            for way in [ways.first, ways.second] where way != NoValue and not graph.isInLoop(way, loop)
            {
                if block == header and graph.dominates(header, way)
                {
                    return .afterCopies(way, header)
                }

                .exits.addOnce(way)
            }
        }

        if .exits.count < 2
        {
            return .exits.isEmpty() ? NoValue : .exits[0]
        }

        // Otherwise, it is the first block that the most exits lead to.
        reset(ref .reached, function.blocks.count, 0)
        for exit, i in .exits where i < 64
        {
            .reached[exit] = 1_u64 << i
        }

        var best  = NoValue
        var count = 1_u64
        for block in graph.order where .reached[block] != 0
        {
            let given = Math.countOnes(.reached[block])
            if given > count and graph.dominates(header, block)
            {
                best  = block
                count = given
            }

            let ways = successorsOf(function.terminatorOf(block))
            for way in [ways.first, ways.second] where way != NoValue and .rank[way] > .rank[block]
            {
                .reached[way] |= .reached[block]
            }
        }

        if best != NoValue
        {
            return best
        }

        for exit in .exits where graph.dominates(header, exit)
        {
            best = exit
        }

        return best != NoValue ? best : .exits[0]
    }
}

// ------------------------------------------------------------------------------------------------
// Exits
private impl FlowStructure
{
    // Makes each exit of a list one that SPIR-V has: out of the innermost loop, to its next turn, or out of the
    // innermost scope when no loop is between.
    mtd resolve(first: u32)
    {
        var at = first
        while at != NoValue
        {
            let node = .nodes[at]
            switch node.kind
            {
            case .Choice:
                .resolve(node.first)
                .resolve(node.second)

            case .Scope where not node.isUsed:
                .resolve(node.first)

            case .Loop, .Scope:
                .frames.add(Frame{at, node.target, node.kind == .Loop ? node.block : NoValue})
                .resolve(node.first)
                discard .frames.popBack()
                .scopes += node.kind == .Scope ? 1_u32 : 0
                .addDetours(at)

            case .Break, .Continue:
                .resolveExit(at)

            default:
                break
            }

            at = .nodes[at].next
        }
    }

    mtd resolveExit(index: u32)
    {
        let node = .nodes[index]
        var at   = .frames.count
        var loop = NoValue
        while .frames[at - 1].node != node.owner
        {
            at -= 1
            if loop == NoValue and .frames[at].header != NoValue
            {
                loop = .frames[at].node
            }
        }

        let isLoop = .frames[at - 1].header != NoValue
        if loop == NoValue and (isLoop or at == .frames.count)
        {
            return
        }

        // Leaves the part that is in the way, which then goes on.
        let through  = loop != NoValue ? loop : .frames.back().node
        var constant = 1_u32
        var known    = .nodes[through].detour
        while known != NoValue
        {
            let detour = .detours[known]
            if detour.owner == node.owner and detour.kind == node.kind
            {
                constant = detour.constant
                break
            }

            constant += 1
            known    = detour.next
        }

        if known == NoValue
        {
            if .nodes[through].detour == NoValue
            {
                .nodes[through].value = .function!.addValue(.I32)
                .flags += 1
            }

            .detours.add(FlowDetour{.nodes[through].detour, node.kind, node.owner, node.target, constant})
            .nodes[through].detour = cast(u32, .detours.count - 1)
        }

        let exit = .addNode({kind: .Break, target: .nodes[through].target, owner: through, next: node.next})
        .nodes[index] = {kind: .Assign, next: exit, value: .nodes[through].value, constant: constant}
    }

    // Goes on with the exits that crossed a loop or a scope.
    mtd addDetours(index: u32)
    {
        var at   = .nodes[index].detour
        var last = index
        let rest = .nodes[index].next
        let flag = .nodes[index].value
        while at != NoValue
        {
            let detour = .detours[at]
            let exit   = .addNode({kind: detour.kind, target: detour.target, owner: detour.owner})
            let choice = .addNode({kind: .Choice, target: .nodes[index].target, isFlag: true, value: flag, constant: detour.constant, first: exit})
            .nodes[last].next = choice
            last = choice
            at   = detour.next
        }

        if last != index
        {
            .nodes[last].next = rest
        }
    }
}
