#global if #command == Swag.CompilerCommand.Test
#global if WINDOWS
#global private

using Win32

const WaitManyThreadCount       = cast(u64, MAXIMUM_WAIT_OBJECTS) + 1_u64
const WaitManyExpectedDoneCount = cast(s32, WaitManyThreadCount)
const WaitManyDelayedSleepMs    = 1000_u32

struct WaitManyPayload
{
    late doneCount: *s32
    sleepMs:        u32
}

func idleThread(_: *const Threading.Thread) {}

func waitManyThread(th: *const Threading.Thread)
{
    let payload = cast(*WaitManyPayload, unwrap th.userParam)
    if payload.sleepMs != 0
    {
        Sleep(payload.sleepMs)
    }

    Atomic.add(payload.doneCount, 1)
}

func waitUntilDone(doneCount: *s32)
{
    while Atomic.get(doneCount) != WaitManyExpectedDoneCount
    {
        Sleep(10)
    }
}

func waitManyThreads(threads: [..] Threading.Thread)
{
    Threading.wait(ref threads[0], ref threads[1], ref threads[2], ref threads[3], ref threads[4], ref threads[5], ref threads[6], ref threads[7], ref threads[8], ref threads[9], ref threads[10], ref threads[11], ref threads[12], ref threads[13], ref threads[14], ref threads[15], ref threads[16], ref threads[17], ref threads[18], ref threads[19], ref threads[20], ref threads[21], ref threads[22], ref threads[23], ref threads[24], ref threads[25], ref threads[26], ref threads[27], ref threads[28], ref threads[29], ref threads[30], ref threads[31], ref threads[32], ref threads[33], ref threads[34], ref threads[35], ref threads[36], ref threads[37], ref threads[38], ref threads[39], ref threads[40], ref threads[41], ref threads[42], ref threads[43], ref threads[44], ref threads[45], ref threads[46], ref threads[47], ref threads[48], ref threads[49], ref threads[50], ref threads[51], ref threads[52], ref threads[53], ref threads[54], ref threads[55], ref threads[56], ref threads[57], ref threads[58], ref threads[59], ref threads[60], ref threads[61], ref threads[62], ref threads[63], ref threads[64])
}

#test
{
    var thread: Threading.Thread
    discard expect thread.init(ref idleThread, null, Threading.ThreadPriority.AboveNormal)
    let initPriority = expect GetThreadPriority(cast(HANDLE, thread.handle))
    discard expect thread.setPriority(Threading.ThreadPriority.Highest)
    let updatedPriority = expect GetThreadPriority(cast(HANDLE, thread.handle))
    discard expect thread.start()
    thread.wait()

    Swag.require(initPriority == THREAD_PRIORITY_ABOVE_NORMAL)
    Swag.require(updatedPriority == THREAD_PRIORITY_HIGHEST)
}

#test
{
    var doneCount: s32 = 0
    var payloads:  [WaitManyThreadCount] WaitManyPayload
    var threads:   [WaitManyThreadCount] Threading.Thread

    for i in WaitManyThreadCount
    {
        payloads[i].doneCount = ref doneCount
        payloads[i].sleepMs   = i + 1 == WaitManyThreadCount ? WaitManyDelayedSleepMs : 0

        discard expect threads[i].init(ref waitManyThread, ref payloads[i])
    }

    for i in WaitManyThreadCount
    {
        discard expect threads[i].start()
    }

    waitManyThreads(threads)

    let completedAfterWait = Atomic.get(ref doneCount)
    waitUntilDone(ref doneCount)

    Swag.require(completedAfterWait == WaitManyExpectedDoneCount)
}

// Independent owners share an auto-reset event, including a signal sent before opening.
#test
{
    let name = Format.toString("Swag.Event.é.事.%", Guid128.random().toString())
    var first, second, distinct: Sync.Event
    expect first.initNamed(name, initState: true)
    expect second.initNamed(name, manual: true)
    expect distinct.initNamed(Format.toString("%.other", name))
    Swag.require(first.isValid() and second.isValid())
    Swag.require((expect WaitForSingleObject(second.handle, 0)) == WAIT_OBJECT_0)
    Swag.require((expect WaitForSingleObject(first.handle, 0)) == WAIT_TIMEOUT)
    first.signal()
    Swag.require((expect WaitForSingleObject(distinct.handle, 0)) == WAIT_TIMEOUT)
    Swag.require((expect WaitForSingleObject(second.handle, 0)) == WAIT_OBJECT_0)
    first.release()
    first.release()
    Swag.require(not first.isValid())
    second.signal()
    Swag.require((expect WaitForSingleObject(second.handle, 0)) == WAIT_OBJECT_0)
}

#test
{
    var event: Sync.Event
    for name in ["", "invalid\\name", "invalid\0name"]
    {
        var rejected = false
        catch event.initNamed(name)
        {
            rejected = true
        }

        Swag.require(rejected and not event.isValid())
    }

    let name = Format.toString("Swag.Event.Manual.%", Guid128.random().toString())
    expect event.initNamed(name, manual: true)
    var second: Sync.Event
    expect second.initNamed(name, initState: true)
    Swag.require((expect WaitForSingleObject(event.handle, 0)) == WAIT_TIMEOUT)
    event.signal()
    Swag.require((expect WaitForSingleObject(second.handle, 0)) == WAIT_OBJECT_0)
    Swag.require((expect WaitForSingleObject(event.handle, 0)) == WAIT_OBJECT_0)
    second.reset()
    Swag.require((expect WaitForSingleObject(event.handle, 0)) == WAIT_TIMEOUT)
}

// Reusing an owner must apply its priority to the new native thread each time.
#test
{
    var thread: Threading.Thread
    for 2
    {
        expect thread.init(ref idleThread, priority: .Highest)
        let priority = expect GetThreadPriority(cast(HANDLE, thread.handle))
        expect thread.start()
        thread.wait()
        Swag.require(priority == THREAD_PRIORITY_HIGHEST)
    }
}
