#global internal

using Core

// Gives the functions of a module to several threads, each one after those whose final code it reads.
//
// Functions that reach each other form a cycle, and none of them can come after all the others. There, a
// function only waits for the ones that it can copy, neither recursive nor kept, and the passes must not
// read the code of the others. A function waits for the whole of every other cycle that it can reach, also through
// the first code of a function of its cycle, which it copies.
struct FunctionQueue
{
    private
    {
        links:     maybe *const CallOrder
        pending:   Array!{u32}     // Functions and cycles that each function waits for
        waiting:   WaitList        // Functions that wait for each function
        outside:   WaitList        // Functions that wait for each cycle
        members:   Array!{u32}     // Functions of each cycle that are not finished
        priority:  Array!{u64}     // Work that only starts after each function, with its own
        ready:     PriorityQueue!{ReadyFunction}
        left:      u32     // Functions that are not finished
        idle:      u32     // Threads without a function
        mutex:     Swag.Mutex
        condition: Swag.Condition
    }
}

private struct ReadyFunction
{
    priority: u64
    function: u32
}

// Holds linked lists of functions, by index.
private struct WaitList
{
    first: Array!{u32}
    nodes: Array!{WaitNode}
}

private struct WaitNode
{
    function: u32
    next:     u32
}

private impl WaitList
{
    mtd start(count: u64)
    {
        reset(ref .first, count, NoValue)
        .nodes.clear()
    }

    mtd add(list, function: u32)
    {
        .nodes.add(WaitNode{function, .first[list]})
        .first[list] = cast(u32, .nodes.count - 1)
    }

    #[Swag.Macro]
    mtd const visit(list: u32, stmt: #code(waiter: u32))
    {
        var at = .first[list]
        while at != NoValue
        {
            let node = .nodes[at]
            at = node.next
            #inject(stmt, waiter = node.function)
        }
    }
}

impl FunctionQueue
{
    // Prepares the functions of `module`.
    //
    // `calls` holds its direct calls, `links` the functions whose address is taken too, and `copies` the first code
    // of functions that call each other. They must stay as they are until the last function is finished. `isDone` tells
    // the functions that are finished already, or is empty.
    mtd start(module: *const IrModule, calls, links: *const CallOrder, copies: *CycleCopies, isDone: [..] const bool = [])
    {
        let count = cast(u32, module.functions.count)
        .links = links
        .left  = count
        .waiting.start(count)
        .outside.start(links.cycles.count)
        reset(ref .pending, count, 0)
        reset(ref .members, links.cycles.count, 0)
        for function in count
        {
            let isLeft = isDone.count == 0 or not isDone[function]
            .left -= isLeft ? 0 : 1
            .members[links.cycleOf[function]] += isLeft ? 1 : 0
        }

        for function in count where isDone.count == 0 or not isDone[function]
        {
            let cycle = links.cycleOf[function]
            .waitForCycles(links, function, function)
            for callee in calls.callsOf(function) where links.cycleOf[callee] == cycle and
                                                        not calls.isRecursive[callee] and
                                                        not module.functions[callee].isKept and
                                                        (isDone.count == 0 or not isDone[callee])
            {
                .waiting.add(callee, function)
                .pending[function] += 1
            }

            // The calls of a copy become its own.
            for copied in calls.callsOf(function) where links.cycleOf[copied] == cycle and copies.copyOf(copied) != null
            {
                .waitForCycles(links, function, copied)
            }
        }

        .findPriorities(module, calls, links)
        .ready = PriorityQueue!{ReadyFunction}.create(func(left, right) => left.priority > right.priority ? -1 : left.priority < right.priority ? 1 : 0)
        for function in count where .pending[function] == 0 and (isDone.count == 0 or not isDone[function])
        {
            .addReady(function)
        }
    }

    // Makes `function` wait for the cycles that `caller`, which is of its own, calls and that have functions left.
    private mtd waitForCycles(links: *const CallOrder, function, caller: u32)
    {
        let cycle = links.cycleOf[caller]
        for callee in links.callsOf(caller) where links.cycleOf[callee] != cycle and .members[links.cycleOf[callee]] != 0
        {
            .outside.add(links.cycleOf[callee], function)
            .pending[function] += 1
        }
    }

    // Finishes function `done`, unless it is [[Compiler.NoValue]], then waits for another one.
    //
    // Returns [[Compiler.NoValue]] when all of them are finished.
    mtd next(done: u32)->u32
        where ends .ready
    {
        .mutex.lock()
        defer .mutex.unlock()
        if done != NoValue
        {
            .finish(done)
        }

        while .ready.isEmpty() and .left != 0
        {
            .idle += 1
            .condition.wait(ref .mutex)
            .idle -= 1
        }

        return .ready.isEmpty() ? NoValue : .ready.pop().function
    }
}

private impl FunctionQueue
{
    mtd addReady(function: u32) { .ready.push(ReadyFunction{.priority[function], function}) }

    // The longest chain of functions comes first: it is what the last thread would wait for.
    mtd findPriorities(module: *const IrModule, calls, links: *const CallOrder)
    {
        // Sort the functions by cycle, then callees first: each one comes after those it waits for.
        var place: Array!{u32} = links.cycles
        var order: Array!{u32}
        let count = cast(u32, module.functions.count)
        reset(ref order, count, 0)
        for function in calls.order
        {
            let cycle = links.cycleOf[function]
            order[place[cycle]] = function
            place[cycle]        += 1
        }

        reset(ref .priority, count, 0)
        for i in count
        {
            let function = order[count - 1 - i]
            var after    = 0_u64
            .waiting.visit(function)
            {
                after = Math.max(after, .priority[waiter])
            }

            .outside.visit(links.cycleOf[function])
            {
                after = Math.max(after, .priority[waiter])
            }

            .priority[function] = after + module.functions[function].code.count
        }
    }

    mtd finish(done: u32)
    {
        .left -= 1
        .waiting.visit(done)
        {
            .release(waiter)
        }

        let cycle = .links!.cycleOf[done]
        .members[cycle] -= 1
        if .members[cycle] == 0
        {
            .outside.visit(cycle)
            {
                .release(waiter)
            }
        }

        // This thread takes one of them itself.
        if .left == 0 or .ready.count > 1 and .idle != 0
        {
            .condition.wakeAll()
        }
    }

    mtd release(function: u32)
    {
        .pending[function] -= 1
        if .pending[function] == 0
        {
            .addReady(function)
        }
    }
}
