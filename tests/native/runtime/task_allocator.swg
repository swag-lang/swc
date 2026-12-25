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
        for 200
        {
            var group: Swag.TaskGroup
            for 3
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
