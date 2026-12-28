#global private

// A unit of work runs its closure once per submission, and can be submitted again once it has
// finished.
#test
{
    var sum:  Swag.AtomicValue!{u64}
    var work: Swag.Work
    for _ in 3
    {
        work.submit(func|ref sum|() { discard sum.add(1) })
        work.wait()
        Swag.require(work.isDone() and not work.isPending())
    }

    Swag.require(sum.load() == 3)
}

// Units submitted from the body of another unit all run, at either priority.
#test
{
    var sum:   Swag.AtomicValue!{u64}
    var units: [16] Swag.Work
    var outer: Swag.Work
    outer.submit(func|ref sum, ref units|()
    {
        for i in 16
        {
            units[i].submit(func|ref sum|() { discard sum.add(2) }, i % 2 == 0 ? .Normal : .Background)
        }
    })

    outer.wait()
    for i in 16
    {
        units[i].wait()
    }

    Swag.require(sum.load() == 32)
}

// A unit given to an executor runs on that executor.
#test
{
    var ran:      Swag.AtomicValue!{u32}
    var work:     Swag.Work
    var executor: Swag.Executor
    executor.start()
    defer executor.close()

    work.submit(func|ref ran|() { discard ran.add(1) }, executor: ref executor)
    work.wait()
    Swag.require(ran.load() == 1)
}

// A thread that helps until a condition holds runs ready work and returns once it is true.
#test
{
    var count: Swag.AtomicValue!{u32}
    var units: [64] Swag.Work
    for i in 64
    {
        units[i].submit(func|ref count|() { discard count.add(1) })
    }

    Swag.helpUntil(func|ref count|()->bool => count.load() == 64)
    Swag.require(count.load() == 64)
    for i in 64
    {
        units[i].wait()
    }
}
