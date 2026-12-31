#global #[Swag.StrictSafety]
#global private

// A strict source gives its tasks to an executor, and reaches what is bound to it there.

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
    task.submit(func() { countOnce() }, executor: ref g_Work)
    task.wait()
}

func readCount()->u32
    where waits g_Work
{
    var task: Swag.Task!{u32}
    task.submit(func()->u32 { return g_Count }, executor: ref g_Work)
    return catch task.take() orelse 0
}

#test
{
    g_Work.start()
    submitsOne()
    submitsOne()
    Swag.require(readCount() == 2)
    g_Work.close()
}
