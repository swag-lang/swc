#global #[Swag.StrictSafety]
#global private

using Swag

private global g_WaitUntilThreadDone: AtomicFlag

private func signalWaitUntilThread(_: *const Threading.Thread)
{
    discard g_WaitUntilThreadDone.raise()
}

// A named callback and an atomic module flag let waitUntil observe a native thread without a borrowed closure capture.
#test
{
    g_WaitUntilThreadDone.reset()
    var thread: Threading.Thread
    expect thread.init(ref signalWaitUntilThread)
    expect thread.start()
    Threading.waitUntil("the thread setting the flag", func||()->bool => g_WaitUntilThreadDone.isRaised())
    thread.wait()
    Swag.require(g_WaitUntilThreadDone.isRaised())
}
