#global private

// A task that a thread runs while it waits must not keep the allocator of this thread: what it allocates can last
// longer than the block that installed it.

func hasDefault()->bool
{
    let context = Swag.getContext()
    return context.allocator == context.defaultAllocator
}

#[Swag.Macro]
func withScratch(stmt: #code)
{
    let context  = Swag.getContext()
    let previous = context.allocator
    defer context.allocator = previous
    context.allocator = context.tempAllocator

    #inject(stmt)
}

struct LateError {}

func failLate() fail
{
    Swag.getContext().allocator = null
    fail LateError{}
}

// An executor without a thread runs the work inside `submit`, on this thread.
#test
{
    withScratch()
    {
        let installed = Swag.getContext().allocator
        var isRight, isNestedRight, isBack: bool
        var inner:    Swag.Executor
        var task:     Swag.Task!{void}
        var executor: Swag.Executor
        task.submit(func|ref isRight, ref isNestedRight, ref isBack, ref inner|()
        {
            isRight = hasDefault()
            withScratch()
            {
                let own = Swag.getContext().allocator
                var nested: Swag.Work
                nested.submit(func|ref isNestedRight|() { isNestedRight = hasDefault() }, executor: ref inner)
                isBack = Swag.getContext().allocator == own
            }
        },
                    executor: ref executor)
        task.wait()
        Swag.require(isRight and isNestedRight and isBack)
        Swag.require(Swag.getContext().allocator == installed)
    }

    Swag.require(hasDefault())
}

// The tasks of a group start alike, whatever thread takes them.
#test
{
    var wrong: Swag.AtomicValue!{u32}
    withScratch()
    {
        let installed = Swag.getContext().allocator
        for _ in 200
        {
            var group: Swag.TaskGroup
            for _ in 3
            {
                group.spawn(func|ref wrong|()
                {
                    if not hasDefault()
                    {
                        wrong.add(1)
                    }
                })
            }

            group.wait()
            Swag.require(Swag.getContext().allocator == installed)
        }
    }

    Swag.require(wrong.load() == 0)
}

// The allocator of the thread comes back after a task that fails, even one that left another allocator.
#test
{
    withScratch()
    {
        let installed = Swag.getContext().allocator
        var task:     Swag.Task!{void}
        var executor: Swag.Executor
        task.submit(func() fail { try failLate() }, executor: ref executor)
        var failed: bool
        catch task.take() as e
        {
            failed = Swag.kindOf(e) == LateError
        }

        Swag.require(failed)
        Swag.require(Swag.getContext().allocator == installed)
    }
}

// It also comes back when a panic leaves the task.
#test
{
    withScratch()
    {
        let installed = Swag.getContext().allocator
        var work:     Swag.Work
        var executor: Swag.Executor
        let caught    = Swag.catchPanic(func|ref work, ref executor|()
        {
            work.submit(func()
            {
                Swag.getContext().allocator = null
                Swag.panic("in the task", #curlocation)
            },
                        executor: ref executor)
        })

        Swag.require(caught.raised and caught.message() == "in the task")
        Swag.require(Swag.getContext().allocator == installed)
        Swag.require(not Swag.isCancelled())

        // The work stays claimed by the frame that the panic left.
        Swag.init(ref work, 1)
    }
}

// The turns of a loop start alike too, those of the thread that waits included.
#test
{
    var wrong: Swag.AtomicValue!{u32}
    withScratch()
    {
        let installed = Swag.getContext().allocator
        for count in [1_u64, 2, 500]
        {
            for _ in 20
            {
                parallel for |ref wrong| _ in count
                {
                    if not hasDefault()
                    {
                        wrong.add(1)
                    }
                }
            }

            Swag.require(Swag.getContext().allocator == installed)
        }

        // A loop that fails gives it back too.
        catch
        {
            try parallel for |ref wrong| index in 50_u64
            {
                if not hasDefault()
                {
                    wrong.add(1)
                }

                if index == 20
                {
                    fail LateError{}
                }
            }
        }

        Swag.require(Swag.getContext().allocator == installed)
    }

    Swag.require(wrong.load() == 0)
}

func countsWrongTurns()->u32
{
    var wrong: u32
    withScratch()
    {
        parallel for |ref wrong| _ in 4_u64
        {
            if not hasDefault()
            {
                wrong += 1
            }
        }

        wrong += hasDefault() ? 1 : 0
    }

    return wrong
}

// The compiler gives the same answer when it runs the loop.
#assert(countsWrongTurns() == 0)
