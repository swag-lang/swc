#global if #command == Swag.CompilerCommand.Test
#global if #os == Swag.TargetOs.Linux
#global private

struct LinuxThreadProbe
{
    ran: Swag.AtomicFlag
    id:  u64
}

func linuxThreadBody(thread: *const Threading.Thread)
{
    let probe = cast(*LinuxThreadProbe, unwrap thread.userParam)
    probe.id = Env.Process.currentThreadId()
    probe.ran.raise()
}

func linuxCountedThreadBody(thread: *const Threading.Thread)
{
    let completed = cast(*Swag.AtomicValue!{u32}, unwrap thread.userParam)
    discard completed.add(1)
}

// A rejected second start must leave the original owner joinable and run its body only once.
#[Swag.TestTag("integration.thread")]
#test
{
    var completed: Swag.AtomicValue!{u32}
    var thread:    Threading.Thread
    for cycle in 64_u32
    {
        expect thread.init(ref linuxCountedThreadBody, ref completed)
        Swag.require(thread.isValid())
        expect thread.start()
        var rejected = false
        catch thread.start() as e
        {
            if e is Errors.BadParameterError
            {
                rejected = true
            }
            else
            {
                Swag.require(false, "second start returned a different error type")
            }
        }

        Swag.require(rejected and thread.isValid())
        thread.wait()
        Swag.require(not thread.isValid() and completed.load() == cycle + 1)
    }
}

#[Swag.TestTag("integration.thread")]
#test
{
    var probe:  LinuxThreadProbe
    var thread: Threading.Thread
    for 3
    {
        probe.ran.reset()
        expect thread.init(ref linuxThreadBody, ref probe)
        Swag.require(thread.isValid() and thread.id > 0)
        let premature = thread.isDone()
        Swag.require(not premature and not probe.ran.isRaised())
        expect thread.start()
        thread.wait()
        Swag.require(not thread.isValid() and probe.ran.isRaised())
        Swag.require(thread.id == probe.id)
    }
}

#[Swag.TestTag("integration.thread")]
#test
{
    var probe:  LinuxThreadProbe
    var thread: Threading.Thread
    expect thread.init(ref linuxThreadBody, ref probe)
    expect thread.start()

    // isDone may reap the pthread, but wait must still release the owner exactly once.
    while not thread.isDone()
    {
        Threading.Thread.yield()
    }

    let stillDone = thread.isDone()
    Swag.require(stillDone and probe.ran.isRaised())
    thread.wait()
    Swag.require(not thread.isValid())
}

#[Swag.TestTag("integration.thread")]
#test
{
    var firstProbe, secondProbe: LinuxThreadProbe
    var first, second: Threading.Thread
    expect first.init(ref linuxThreadBody, ref firstProbe)
    expect second.init(ref linuxThreadBody, ref secondProbe)
    expect first.start()
    expect second.start()
    Threading.wait(ref first, ref second)
    Swag.require(not first.isValid() and not second.isValid())
    Swag.require(firstProbe.ran.isRaised() and secondProbe.ran.isRaised())
}
