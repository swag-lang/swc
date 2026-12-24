#global #[Swag.StrictSafety]
#global private

// A strict source gives a task only to an executor that runs: the task would run beside what is bound to it otherwise.

#[Swag.Level("Work")]
var g_Work: Swag.Executor

#[Swag.BoundTo("g_Work")]
var g_Count: u32

func countOnce()
    where on g_Work
{
    g_Count += #wrap 1
}

func submitsOne()
    where waits g_Work
{
    var task: Swag.Task
    task.submit(func() { countOnce(); }, executor: ref g_Work)
    task.wait()
}

func readCount()->u32
    where waits g_Work
{
    var task: Swag.Task!{u32}
    task.submit(func()->u32 { return g_Count; }, executor: ref g_Work)
    return catch task.take() orelse 0
}

#test
{
    // It has not started.
    let early = Swag.catchPanic(func() { submitsOne(); })
    Swag.require(early.raised)
    Swag.require(early.message() == "executor 'g_Work' is not started")

    g_Work.start()
    submitsOne()
    submitsOne()
    Swag.require(readCount() == 2)
    g_Work.close()

    let closed = Swag.catchPanic(func() { submitsOne(); })
    Swag.require(closed.raised)
}
