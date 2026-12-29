#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

func observeUntracedWorker(thread: *const Threading.Thread)
{
    #[Swag.Trusted("Only 'Thread.init' of a flag runs this function, and the test waits for the thread before the value ends")]
    {
        let traced = cast(*bool, unwrap thread.userParam)
        deref traced = Debugger.isAttached()
    }
}

// Select only when the test process has no attached debugger or syscall tracer.
#[Swag.TestTag("integration.debugger.unattached")]
#test
{
    let attached = Debugger.isAttached()
    Swag.require(not attached)
    var workerAttached = true
    var worker: Threading.Thread
    expect worker.init(ref observeUntracedWorker, ref workerAttached)
    expect worker.start()
    worker.wait()
    Swag.require(not workerAttached)
}

// Run the native test executable under a tracer that follows only its initial thread and
// resumes SIGTRAP without forwarding it. A debugger that follows every new thread changes
// the worker's expected state and is not the harness for this contract.
#[Swag.TestTag("integration.debugger.attached")]
#test
{
    let attached = Debugger.isAttached()
    Swag.require(attached)
    var workerAttached = true
    var worker: Threading.Thread
    expect worker.init(ref observeUntracedWorker, ref workerAttached)
    expect worker.start()
    worker.wait()
    Swag.require(not workerAttached)
    Debugger.debugBreak()
    Swag.require(Debugger.isAttached())
}
