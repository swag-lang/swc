#global internal

using Core

// Calls `body` once for each index below `count`, from at most `workers` threads.
//
// Zero stands for one thread per processor. The calling thread is one of them, and the call returns when
// every index is done. The order of the calls is not specified, so `body` only writes what belongs to its
// index.
func forEachIndex(count: u64, workers: u32, body: func||(index: u64))
{
    let threads = Math.min(cast(u64, workers ? workers : Hardware.processorCount()), count)
    if threads < 2
    {
        for i in count
        {
            body(i)
        }

        return
    }

    // Sources differ much in size, so that each thread takes the next one when it is free.
    var next: Swag.AtomicValue!{u64}
    let work: func||() = func|ref next, ref body, count|()
    {
        for
        {
            let index = next.add(1)
            if index >= count
            {
                break
            }

            body(index)
        }
    }

    var group: Swag.TaskGroup
    for _ in threads - 1
    {
        group.spawn(work)
    }

    work()
    group.wait()
}
