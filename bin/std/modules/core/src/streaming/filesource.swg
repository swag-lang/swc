#global public
#global namespace Streaming

using Swag

// Reads byte ranges of files, the resource name being the path.
//
// Each batch is spread over a few I/O threads of the source's own, so that no worker of the
// runtime pool blocks on the disk; each thread keeps the files it read last open. Completions are
// pushed in batches, one per thread and pass over its queue. It decompresses no codec. The
// threads start with the first batch and stop when the source is destroyed, after the reads it
// was given.
//
// The batch interface is the one of `io_uring` and of the Windows I/O rings: either can replace
// the threads without a change for the loader.
#[Swag.NoCopy]
struct FileSource
{
    lanes:     Array!{*FileLane}
    laneCount: u32 = 2
    next:      u32
}

// One I/O thread of a [[Core.Streaming.FileSource]] and the reads waiting for it.
#[Swag.NoDoc]
#[Swag.NoCopy]
struct FileLane
{
    executor:    Executor
    work:        Work
    mutex:   Mutex
    pending: Array!{FileLaneRead}
    running: bool
    files:   Array!{FileLaneFile}
}

// A read waiting on a [[Core.Streaming.FileLane]], with the queue that receives it: batches of
// several owners, such as several pack sources, can share a lane.
#[Swag.NoDoc]
struct FileLaneRead
{
    read:        *Read
    completions: *CompletionQueue
}

#[Swag.NoDoc]
struct FileLaneFile
{
    name:   String
    stream: File.FileStream
}

impl FileSource
{
    // Creates a file source reading on `threads` I/O threads, at least one.
    func create(threads: u32 = 2)->FileSource => {laneCount: Math.max(threads, 1)}

    // Stops the I/O threads once they have completed the reads they were given.
    mtd opDrop()
    {
        for lane in .lanes
        {
            lane.work.wait()
            lane.executor.close()
            Memory.delete(lane)
        }
    }
}

impl ISource for FileSource
{
    mtd impl decompresses(_: Codec)->bool => false

    mtd impl submit(reads: [..] *Read, completions: *CompletionQueue)
    {
        if not .lanes.count
        {
            for .laneCount
            {
                let lane = Memory.new!{FileLane}()
                lane.executor.start(.Background)
                .lanes.add(lane)
            }
        }

        // Consecutive reads of one batch go to one lane, so a file read in ranges stays on one
        // thread and keeps its handle open.
        let share = (reads.count + .lanes.count - 1) / .lanes.count
        var first = 0_u64
        while first < reads.count
        {
            let last = Math.min(first + share, reads.count)
            let lane = .lanes[.next % .lanes.count]
            .next += 1
            lane.post(reads[first until last], completions)
            first = last
        }
    }
}

private impl FileLane
{
    // Queues reads on the lane and wakes its thread when it sleeps.
    mtd post(reads: [..] *Read, completions: *CompletionQueue)
    {
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            for read in reads
            {
                .pending.add(FileLaneRead{read, completions})
            }
            if .running
            {
                return
            }

            .running = true
        }

        // The previous pass ends just after it cleared `running`.
        .work.wait()
        let lane = me
        .work.submit(func|lane|() { lane.drain() }, .Background, ref .executor)
    }

    // Reads until the queue is empty, pushing each pass as one batch of completions per run of
    // reads bound for the same queue.
    mtd drain()
    {
        for
        {
            var pending: Array!{FileLaneRead}
            scope
            {
                .mutex.lock()
                defer .mutex.unlock()
                if .pending.isEmpty()
                {
                    .running = false
                    return
                }

                pending = #move .pending
            }

            var batch: Array!{*Read}
            for i in pending.count
            {
                let entry = pending[i]
                .perform(entry.read)
                batch.add(entry.read)
                if i + 1 == pending.count or pending[i + 1].completions != entry.completions
                {
                    entry.completions.push(batch.toSlice())
                    batch.clear()
                }
            }
        }
    }

    // Reads one range into its destination.
    mtd perform(read: *Read)
    {
        let stream = catch .open(read.resource) as e
        {
            read.setFailed(Errors.message(e))
            return
        }

        let complete = catch stream.readExactAt(read.offset, read.destination[0 until read.size]) as e
        {
            read.setFailed(Errors.message(e))
            return
        }

        if not complete
        {
            read.setFailed("the range is outside the file")
        }
    }

    // Returns an open stream on `name`, keeping the last few open.
    mtd open(name: String)->*File.FileStream fail
    {
        const Kept = 8_u64
        for ref file in .files where file.name == name
        {
            return ref file.stream
        }

        if .files.count == Kept
        {
            .files.removeAtOrdered(0)
        }

        var stream = try File.openRead(name)
        .files.add(FileLaneFile{String.from(name), #move stream})
        return ref .files.backPtr().stream
    }
}
