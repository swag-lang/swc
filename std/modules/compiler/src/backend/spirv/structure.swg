#global #[Swag.StrictSafety]
#global internal

using Core

// Names the parts of a program whose loops and choices each tell where they end.
enum FlowKind: u8
{
    Code         // The instructions of a block, without the last one
    Choice       // Runs one of two lists
    Loop         // Runs a list again until something leaves it
    Scope        // Runs a list once, which can be left early. None is left once the structure is built.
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
    isFlag:   bool     // The choice compares `value` with `constant`
    next:     u32 = NoValue     // What comes after in the same list
    block:    u32 = NoValue     // Block of a `Code`, or first block of a `Loop` or of a `Scope`
    target:   u32 = NoValue     // Block that comes after the part, or that an exit goes to
    first:    u32 = NoValue     // List of the part, or the one of a choice whose condition holds
    second:   u32 = NoValue     // The other list of a choice
    value:    u32 = NoValue     // Condition of a choice, or value of an `Assign`
    constant: u32
    owner:    u32 = NoValue     // Loop or scope that an exit leaves
    detour:   u32 = NoValue     // First exit that crosses the part
}

// Tells that an exit crosses a loop or a choice: it goes to the end of it, and goes on from there.
struct FlowDetour
{
    next:     u32     // The next one of the same part, or `NoValue`
    kind:     FlowKind
    owner:    u32
    target:   u32
    flag:     u32     // Value that tells which exit it is, or zero for none
    constant: u32
}

// Turns the blocks of a function into nested loops and choices, as SPIR-V wants them.
//
// The code of Swag has no `goto`, so its graph can always be written this way: a block goes where its immediate
// dominator needs it, and one that several others lead to comes after a scope that they leave. This is the method of
// "Beyond Relooper" by N. Ramsey, with a place after each loop for what follows it.
//
// SPIR-V has no scope. A `switch` that is left early can stand for one, but the drivers of Mesa make a loop of it. So what
// an exit skips goes to the other side of its choice instead.
struct FlowStructure
{
    nodes:   Array!{FlowNode}
    detours: Array!{FlowDetour}
    root:    u32     // First part of the function
    flags:   u32     // Number of values added to tell where an exit goes

    private
    {
        firstFlag: u64     // Where the synthetic flags start in the function's values

        #[Swag.View]
        function: maybe *IrFunction
        #[Swag.View]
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
        where ends .nodes
        where ends .detours
        where ends .rank
        where ends .loopFrom
        where ends .reached
        where ends function.values
        where ends graph.loopOf
        where ends graph.loops
        where ends graph.stack
    {
        .nodes.clear()
        .detours.clear()
        .frames.clear()
        .flags     = 0
        .firstFlag = function.values.count
        .function  = function
        .graph     = graph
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
        .crossLoops(.root)
        .root = .closeScopes(.root)

        // Register the flags after the structure has assigned their indices.
        for _ in .flags
        {
            discard function.addValue(.I32)
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Places of the blocks
private impl FlowStructure
{
    mtd listOf(node: FlowNode)->FlowList
    {
        let index = addIndexed(ref .nodes, node)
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
        let node    = addIndexed(ref .nodes, FlowNode{kind: .Loop, block: block, target: target})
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
        where ends .reached
        where ends .nodes
    {
        // The last one comes first.
        let graph = unwrap .graph
        let loop  = .loopFrom[block]
        let base  = .frames.count
        var child = graph.firstChild[block]
        while child != NoValue
        {
            let isHere = kind != .Loop or not graph.isInLoop(child, loop)
            if isHere and .entriesOf(child) > 1 and not .isTarget(child)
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
            let node = addIndexed(ref .nodes, FlowNode{kind: .Scope, block: block, target: .frames[base + i].target})
            .frames[base + i].node = node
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
            let node   = addIndexed(ref .nodes, FlowNode{kind: .Choice, block: block, target: next, value: last.dst})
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
                return .listOf({kind: .Break, target: block, owner: frame.node})
            }
        }

        return .place(block, next)
    }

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
            for way in successorsOf(function.terminatorOf(block)) where not graph.isInLoop(way, loop)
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

            for way in successorsOf(function.terminatorOf(block)) where .rank[way] > .rank[block]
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
// Exits of loops
private impl FlowStructure
{
    // Makes each exit of a list one that leaves no loop but its own.
    mtd crossLoops(first: u32)
        where ends .nodes
        where ends .detours
    {
        var at = first
        while at != NoValue
        {
            let node = .nodes[at]
            switch node.kind
            {
            case .Choice:
                .crossLoops(node.first)
                .crossLoops(node.second)

            case .Loop, .Scope:
                .frames.add(Frame{at, node.target, node.kind == .Loop ? node.block : NoValue})
                .crossLoops(node.first)
                discard .frames.popBack()
                .addDetours(at)

            case .Break, .Continue:
                .resolveExit(at)

            default:
                break
            }

            // What the body just added after this node is walked too.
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

        if loop == NoValue
        {
            return
        }

        // Leaves the loop that is in the way, which then goes on.
        var constant = 1_u32
        var known    = .nodes[loop].detour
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

        let first = .nodes[loop].detour
        let flag  = first != NoValue ? .detours[first].flag : .newFlag()
        if known == NoValue
        {
            .addDetour(loop, FlowDetour{NoValue, node.kind, node.owner, node.target, flag, constant})
        }

        let exit = addIndexed(ref .nodes, FlowNode{kind: .Break, target: .nodes[loop].target, owner: loop, next: node.next})
        .nodes[index] = {kind: .Assign, next: exit, value: flag, constant: constant}
    }

    mtd newFlag()->u32
    {
        let index = cast(u32, .firstFlag + .flags)
        .flags += 1
        return index
    }

    mtd addDetour(node: u32, detour: FlowDetour)
    {
        .detours.add(detour)
        .detours.backPtr().next = .nodes[node].detour
        .nodes[node].detour     = cast(u32, .detours.count - 1)
    }

    // Goes on with the exits that crossed a loop.
    mtd addDetours(index: u32)
    {
        var last = index
        let rest = .nodes[index].next
        for at in chainOf(ref .detours, .nodes[index].detour)
        {
            let detour = .detours[at]
            let exit   = addIndexed(ref .nodes, FlowNode{kind: detour.kind, target: detour.target, owner: detour.owner})
            let choice = addIndexed(ref .nodes, FlowNode{kind: .Choice, block: .nodes[index].block, target: .nodes[index].target, isFlag: true, value: detour.flag, constant: detour.constant, first: exit})
            .nodes[last].next = choice
            last = choice
        }

        if last != index
        {
            .nodes[last].next = rest
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Exits of scopes

// Describes where the exits of a scope go once it is closed.
private struct ScopeEnd
{
    owner:  u32     // The scope
    target: u32     // Block that comes after the scope
    after:  u32     // Block that comes after the list being closed, for what does not leave the scope
    flag:   u32     // Value that tells an exit to what comes after the list, or `NoValue` when the scope ends with it
}

private impl FlowStructure
{
    // Puts the parts of each scope of a list in place of the scope, and returns the first part of the list.
    mtd closeScopes(first: u32)->u32
        where ends .nodes
        where ends .detours
    {
        var list: FlowList
        for at in chainOf(ref .nodes, first)
        {
            let node = .nodes[at]
            .nodes[at].next = NoValue
            if node.kind == .Scope
            {
                let inner = .closeScopes(node.first)
                .append(ref list, .closeScope(inner, ScopeEnd{at, node.target, node.target, NoValue}))
            }
            else
            {
                let inner  = .closeScopes(node.first)
                let second = .closeScopes(node.second)
                .nodes[at].first  = inner
                .nodes[at].second = second
                .append(ref list, at)
            }
        }

        return list.first
    }

    // Makes each exit of a list that leaves the scope go to the end of the list, and returns its first part.
    //
    // What such an exit skips goes to the other side of its choice. When both sides can go on, a flag tells whether to
    // run it.
    mtd closeScope(first: u32, end: ScopeEnd)->u32
        where ends .nodes
        where ends .detours
    {
        var list: FlowList
        var at = first
        while at != NoValue
        {
            let node = .nodes[at]
            .nodes[at].next = NoValue
            if node.kind == .Break and node.owner == end.owner
            {
                if end.flag != NoValue
                {
                    .nodes[at] = {kind: .Assign, value: end.flag, constant: 1}
                    .append(ref list, at)
                }

                break
            }

            if node.kind != .Choice or not .hasExit(node.first, end.owner) and not .hasExit(node.second, end.owner)
            {
                .append(ref list, at)
                at = node.next
                continue
            }

            if node.next != NoValue and .isEndReached(node.first) and .isEndReached(node.second)
            {
                var side = end
                side.after = node.target
                if side.flag == NoValue
                {
                    side.flag = .newFlag()
                    .append(ref list, addIndexed(ref .nodes, FlowNode{kind: .Assign, value: side.flag}))
                }

                .closeChoice(at, side)
                let rest  = .closeScope(node.next, end)
                let guard = addIndexed(ref .nodes, FlowNode{kind: .Choice, block: node.block, target: end.after, isFlag: true, value: side.flag, constant: 1, second: rest})
                .tellExit(guard, end)
                .append(ref list, at)
                .append(ref list, guard)
                break
            }

            if node.next != NoValue
            {
                let side = .isEndReached(node.first) ? ref .nodes[at].first : ref .nodes[at].second
                deref side = .concat(deref side, node.next)
            }

            .closeChoice(at, end)
            .append(ref list, at)
            break
        }

        return list.first
    }

    // Closes both sides of a choice that nothing follows in its list.
    mtd closeChoice(index: u32, end: ScopeEnd)
    {
        let first  = .closeScope(.nodes[index].first, end)
        let second = .closeScope(.nodes[index].second, end)
        .nodes[index].first  = first
        .nodes[index].second = second
        .nodes[index].target = end.after
        .tellExit(index, end)
    }

    // Tells that an exit can go through the end of a part.
    mtd tellExit(index: u32, end: ScopeEnd)
    {
        if end.flag != NoValue
        {
            .addDetour(index, FlowDetour{NoValue, .Break, end.owner, end.target, end.flag, 1})
        }
    }

    // Tells whether something in a list leaves a scope.
    mtd const hasExit(first, owner: u32)->bool
    {
        for at in chainOf(ref .nodes, first)
        {
            let node = .nodes[at]
            if node.kind == .Break and node.owner == owner or node.kind == .Choice and (.hasExit(node.first, owner) or .hasExit(node.second, owner))
            {
                return true
            }
        }

        return false
    }

    // Tells whether something can reach the end of a list.
    mtd const isEndReached(first: u32)->bool
    {
        if first == NoValue
        {
            return true
        }

        let last = .nodes[.lastOf(first)]
        switch last.kind
        {
        case .Break, .Continue, .Return, .Stop: return false
        case .Choice: return .isEndReached(last.first) or .isEndReached(last.second)
        default:      return true
        }
    }

    mtd const lastOf(first: u32)->u32
    {
        var last = first
        while .nodes[last].next != NoValue
        {
            last = .nodes[last].next
        }

        return last
    }

    mtd concat(first, second: u32)->u32
    {
        if first == NoValue
        {
            return second
        }

        .nodes[.lastOf(first)].next = second
        return first
    }

    // Adds a list to the end of another one.
    mtd append(list: *FlowList, first: u32)
    {
        if first != NoValue
        {
            .join(list, FlowList{first, .lastOf(first)})
        }
    }
}
