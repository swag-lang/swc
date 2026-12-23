#global internal

using Core

// Gives the functions of a module to several threads, each one after all those it can reach.
//
// Functions that reach each other are given together, as a cycle. What a thread reads of the functions
// that it calls is then their final code, as when one thread handles them all in order.
struct CycleQueue
{
    private
    {
        links:     maybe *const CallOrder
        pending:   Array!{u32}     // Number of calls of each cycle to those that are not finished
        firstUser: Array!{u32}     // Calls to each cycle, as linked lists
        users:     Array!{CycleUser}
        ready:     Array!{u32}
        left:      u32     // Cycles that are not finished
        waiting:   u32     // Threads without a cycle
        mutex:     Swag.Mutex
        condition: Swag.Condition
    }
}

private struct CycleUser
{
    cycle: u32     // Cycle that has the call
    next:  u32
}

impl CycleQueue
{
    // Prepares the cycles of `links`, which must stay as it is until the last one is finished.
    mtd start(links: *const CallOrder)
    {
        .links = links
        .left  = cast(u32, links.cycles.count - 1)
        .ready.clear()
        .users.clear()
        reset(ref .pending, .left, 0)
        reset(ref .firstUser, .left, NoValue)

        var cycleOf: Array!{u32}
        reset(ref cycleOf, links.order.count, 0)
        for cycle in .left
        {
            for function in .functionsOf(cycle)
            {
                cycleOf[function] = cycle
            }
        }

        for cycle in .left
        {
            for function in .functionsOf(cycle)
            {
                for callee in links.callsOf(function) where cycleOf[callee] != cycle
                {
                    let used = cycleOf[callee]
                    .users.add(CycleUser{cycle, .firstUser[used]})
                    .firstUser[used] = cast(u32, .users.count - 1)
                    .pending[cycle] += 1
                }
            }
        }

        // The last one added is given first.
        for i in .left
        {
            let cycle = .left - 1 - i
            if .pending[cycle] == 0
            {
                .ready.add(cycle)
            }
        }
    }

    // Returns the functions of a cycle, in the order to handle them.
    mtd const functionsOf(cycle: u32)->[..] const u32
    {
        let links = unwrap .links
        return links.order.toSlice()[links.cycles[cycle] until links.cycles[cycle + 1]]
    }

    // Finishes cycle `done`, unless it is [[Compiler.NoValue]], then waits for another one.
    //
    // Returns [[Compiler.NoValue]] when all of them are finished.
    mtd next(done: u32)->u32
    {
        .mutex.lock()
        defer .mutex.unlock()
        if done != NoValue
        {
            .finish(done)
        }

        while .ready.count == 0 and .left != 0
        {
            .waiting += 1
            .condition.wait(ref .mutex)
            .waiting -= 1
        }

        return .ready.count == 0 ? NoValue : .ready.popBack()
    }
}

private impl CycleQueue
{
    mtd finish(done: u32)
    {
        .left -= 1
        var user = .firstUser[done]
        while user != NoValue
        {
            let it = .users[user]
            .pending[it.cycle] -= 1
            if .pending[it.cycle] == 0
            {
                .ready.add(it.cycle)
            }

            user = it.next
        }

        // This thread takes one of them itself.
        if .left == 0 or .ready.count > 1 and .waiting != 0
        {
            .condition.wakeAll()
        }
    }
}
