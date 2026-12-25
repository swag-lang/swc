#global private

using Swag

// Blocks of 4 KiB filling more pages than a worker keeps when short work goes on waking it.
const RestBlockCount = 1600_u64
const RestBlockSize  = 4096_u64

struct RestProbe
{
    blocks: [RestBlockCount] maybe *void
}

var g_RestProbe: RestProbe

func allocateRestBlock()->maybe *void
{
    var request: AllocatorRequest
    request.size = RestBlockSize
    (unwrap Swag.getContext().allocator).alloc(ref request)
    return request.address
}

func pause(milliseconds: u32)
{
    var mutex: Mutex
    var never: Condition
    mutex.lock()
    discard never.waitFor(ref mutex, milliseconds)
    mutex.unlock()
}

// Touches one element per slice, as the repaint of an idle window does.
func wakeWorkers()
{
    var values: [64] u32
    parallel for |ref values| index in 64
    {
        values[index] += 1
    }
}

// Lets a worker build blocks, then waits until it gave its heap up, with or without short work waking the
// pool. What it built stays valid, and once another thread frees it, any purge returns the pages: the
// worker is not needed.
func buildThenRest(waking: bool)
{
    let probe = ref g_RestProbe
    var task: Task
    task.submit(func|probe|()
    {
        for ref block in probe.blocks
        {
            deref block = allocateRestBlock()
            Swag.memset(unwrap deref block, 0x5A, RestBlockSize)
        }
    })

    // Sleeping instead of joining keeps the work on a worker: a join could run it here.
    // The waits below have no deadline: the launcher stops a test that hangs.
    while not task.isDone()
    {
        pause(10)
    }

    task.wait()

    let page = unwrap allocatorPageOf(cast(u64, probe.blocks[RestBlockCount / 2]))
    while page.state == AllocatorPageState.Owned
    {
        if waking
        {
            wakeWorkers()
        }

        pause(10)
    }
    Swag.require(page.state == AllocatorPageState.Abandoned)

    for block in probe.blocks
    {
        let bytes = cast([*] const u8, unwrap block)
        Swag.require(bytes[0] == 0x5A and bytes[RestBlockSize - 1] == 0x5A)
        var request: AllocatorRequest
        request.address = block
        (unwrap Swag.getContext().allocator).free(ref request)
    }

    // A worker going to rest at this moment may hold the abandoned pages, so one purge can miss them.
    while page.state != AllocatorPageState.Free or page.committed != 0
    {
        defaultAllocator().purgeShared(U64.Max, 1)
        pause(10)
    }
    Swag.require(page.state == AllocatorPageState.Free and page.committed == 0)
}

// A worker without work for the purge delay gives its heap up.
#test
{
    if not Swag.jit() and workerCount() != 0
    {
        buildThenRest(false)
    }
}

// Short work that keeps waking the pool does not keep the memory of an earlier large one.
#test
{
    if not Swag.jit() and workerCount() != 0
    {
        buildThenRest(true)
    }
}
