#global #[Swag.StrictSafety]
#global private

var g_Publications: Swag.AtomicValue!{u32}

func countPublishedCallback(_: *const Threading.Thread)
{
    discard g_Publications.add(1)
}

// The owner retains the callback while the native thread is suspended. Start publishes it once.
#test
{
    g_Publications.store(0)
    var thread: Threading.Thread
    expect thread.init(ref countPublishedCallback)
    Swag.require(thread.userLambda != null and thread.published!.userLambda == null)
    Swag.require(g_Publications.load() == 0)

    expect thread.start()
    thread.wait()
    Swag.require(g_Publications.load() == 1)
}
