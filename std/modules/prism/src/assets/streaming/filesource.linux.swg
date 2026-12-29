#global if #os == Swag.TargetOs.Linux
#global namespace Streaming

using Swag, Core

// The `io_uring` ring of a [[Prism.Streaming.FileSource]], and the I/O thread that drives it.
//
// Posting reads only queues them and wakes the thread: an eventfd read stays armed in the ring,
// so the thread sleeps in one place, `io_uring_enter`, whether it waits for reads or for work.
// The thread opens the files, fills the submission queue, harvests the completion queue and
// pushes each pass of completions as one batch. A short read continues from where it stopped;
// the end of the file fails the read. With `FileSourceOptions.direct`, an aligned read goes
// through a second descriptor of its file opened with `O_DIRECT`, rounded up to whole blocks; a
// file system that refuses it reads the file through the page cache instead.
#[Swag.NoCopy]
struct FileRing
{
    // Descriptors and mappings, set up by `create`.
    ringFd:   s32 = -1
    wakeFd:   s32 = -1
    rings:    maybe [*] u8     // One mapping of both queues.
    ringSize: u64
    sqes:     maybe [*] Linux.io_uring_sqe
    sqesSize: u64

    // Byte offsets of the shared words of the queues in `rings`, and their masks. The head of the
    // submission queue is not read: the thread never queues more entries than the ring holds.
    sqTailAt: u32
    cqHeadAt: u32
    cqTailAt: u32
    cqesAt:   u32
    sqMask:   u32
    cqMask:   u32

    maxReadBytes: u64
    direct:       bool

    // Reads posted and not yet taken by the thread, guarded by `mutex`.
    mutex:    Mutex
    posted:   Array!{FileRingPost}
    reopened: Array!{String}     // Files to open again before the next reads start.
    started:  bool
    stopping: bool

    // State of the I/O thread.
    executor:    Executor
    work:        Work
    queued:      Array!{FileRingPost}
    cursor:      u64     // First read of `queued` not started.
    slots:       Array!{FileRingSlot}     // Reads in the ring, indexed by their completion tag minus one.
    free:        Array!{u32}
    tail:        u32     // Submission tail, published before each enter.
    unsubmitted: u32
    wakeValue:   u64
    files:       Array!{*FileRingFile}
    deliveries:  Array!{FileRingDelivery}
}

struct FileRingPost
{
    read:  *Read
    queue: *CompletionQueue
}

struct FileRingSlot
{
    read:   maybe *Read
    queue:  maybe *CompletionQueue
    file:   maybe *FileRingFile
    done:   u64      // Bytes already read.
    direct: bool     // Read past the page cache, in whole blocks.
}

struct FileRingFile
{
    name:     String
    stream:   File.FileStream
    fd:       s32
    inflight: u32      // Reads of the file in the ring; it is not closed before they end.
    retired:  bool     // Named by `FileRing.reopen` while read: closed when its reads end, never read again.

    // The file opened again for direct reads, once one is asked for.
    directStream: File.FileStream
    directFd:     s32 = -1
    directFailed: bool     // The file system refuses direct reads of the file.
}

struct FileRingDelivery
{
    queue: maybe *CompletionQueue
    reads: Array!{*Read}
}

impl FileRing
{
    const WakeTag    = 0_u64        // Completion tag of the eventfd read.
    const KeptFiles  = 64_u64       // Files kept open between reads, unless more are in the ring.
    const DirectUnit = 4096_u64     // Alignment of the offset, length and memory of a direct read.

    // Creates a ring of `options.queueDepth` entries, or fails where the kernel refuses one.
    func create(options: FileSourceOptions)->*FileRing fail
    {
        var params: Linux.io_uring_params
        let ringFd = Linux.io_uring_setup(options.queueDepth, ref params)
        if ringFd < 0
        {
            try Errors.failLinuxError(Linux.errno())
        }

        let ring = Memory.new!{FileRing}()
        ring.ringFd       = ringFd
        ring.maxReadBytes = Math.max(options.maxReadBytes, 1)
        ring.direct       = options.direct
        if ring.direct
        {
            ring.maxReadBytes = Math.max(ring.maxReadBytes & ~(DirectUnit - 1), DirectUnit)
        }

        defer #fail Memory.delete(ring)

        // Kernels from 5.6 map both queues at once, never drop a completion and read at an offset.
        const Required = Linux.IORING_FEAT_SINGLE_MMAP |
                         Linux.IORING_FEAT_NODROP |
                         Linux.IORING_FEAT_SUBMIT_STABLE |
                         Linux.IORING_FEAT_RW_CUR_POS
        if (params.features & Required) != Required
        {
            fail Swag.SystemError{"the kernel's io_uring predates Linux 5.6"}
        }

        // Map the queues.
        let sqSize = cast(u64, params.sq_off.array) + cast(u64, params.sq_entries) * #sizeof(u32)
        let cqSize = cast(u64, params.cq_off.cqes) + cast(u64, params.cq_entries) * #sizeof(Linux.io_uring_cqe)
        ring.ringSize = Math.max(sqSize, cqSize)
        ring.sqesSize = cast(u64, params.sq_entries) * #sizeof(Linux.io_uring_sqe)
        const Access  = Linux.PROT_READ | Linux.PROT_WRITE
        const Sharing = Linux.MAP_SHARED | Linux.MAP_POPULATE
        let rings = Linux.mmap(null, ring.ringSize, Access, Sharing, ringFd, Linux.IORING_OFF_SQ_RING)
        if cast(s64, rings) == -1
        {
            try Errors.failLinuxError(Linux.errno())
        }

        ring.rings = cast(maybe [*] u8, rings)
        let sqes = Linux.mmap(null, ring.sqesSize, Access, Sharing, ringFd, Linux.IORING_OFF_SQES)
        if cast(s64, sqes) == -1
        {
            try Errors.failLinuxError(Linux.errno())
        }

        ring.sqes = cast(maybe [*] Linux.io_uring_sqe, sqes)

        // Locate the shared words. Submission entry i always sits in slot i of the index array.
        ring.sqTailAt = params.sq_off.tail
        ring.sqMask   = deref ring.word(params.sq_off.ring_mask)
        ring.cqHeadAt = params.cq_off.head
        ring.cqTailAt = params.cq_off.tail
        ring.cqMask   = deref ring.word(params.cq_off.ring_mask)
        ring.cqesAt   = params.cq_off.cqes
        ring.tail     = Swag.atomicLoad(ring.word(ring.sqTailAt))
        let indices = cast([*] u32, ring.word(params.sq_off.array))
        for i in params.sq_entries
        {
            indices[i] = i
        }

        // One entry stays for the eventfd read, and the completion queue holds every read in flight.
        let reads = Math.min(params.sq_entries - 1, params.cq_entries - 1)
        ring.slots.resize(reads)
        for i in reads
        {
            ring.free.add(reads - 1 - i)
        }

        ring.wakeFd = Linux.eventfd(0, Linux.EFD_CLOEXEC)
        if ring.wakeFd < 0
        {
            try Errors.failLinuxError(Linux.errno())
        }

        return ring
    }

    // Stops the thread once the reads it was given have completed, then releases the ring.
    mtd opDrop()
    {
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            .stopping = true
        }

        if .started
        {
            .wake()
            .work.wait()
            .executor.close()
        }

        for file in .files
        {
            Memory.delete(file)
        }

        if let sqes = .sqes
        {
            discard Linux.munmap(sqes, .sqesSize)
        }

        if let rings = .rings
        {
            discard Linux.munmap(rings, .ringSize)
        }

        if .wakeFd >= 0
        {
            discard Linux.close(.wakeFd)
        }

        if .ringFd >= 0
        {
            discard Linux.close(.ringFd)
        }
    }

    // Queues reads for the thread, which pushes each to `completions` once it has completed.
    mtd post(reads: [..] const (*Read), completions: *CompletionQueue)
        where .posted keeps completions
        where .posted keeps reads
        where ends .posted
    {
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            for read in reads
            {
                .posted.add({read, completions})
            }

            if not .started
            {
                .started = true
                .executor.start("Prism File Ring", .Background)
                let ring = me
                .work.submit(func|ring|() { ring.run() }, .Background, ref .executor)
            }
        }

        .wake()
    }

    // Closes the file `name` before the reads posted from now on start, once its reads in the
    // ring have ended.
    mtd reopen(name: string)
        where ends .reopened
    {
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            if not .started or .reopened.contains(name)
            {
                return
            }

            .reopened.add(String.from(name))
        }

        // The ring may be idle, with no future read to wake it.
        .wake()
    }
}

private impl FileRing
{
    // Returns the shared word at byte `offset` of the queue mapping.
    #[Swag.Inline]
    mtd word(offset: u32)->*u32 => cast(*u32, unwrap .rings + offset)

    // Makes the eventfd read complete, which wakes the thread.
    mtd wake()
    {
        var one = 1_u64
        discard Linux.write(.wakeFd, ref one, #sizeof(u64))
    }

    // Drives the ring until the source stops and its reads have completed.
    mtd run()
    {
        .armWake()
        for
        {
            // Take the reads posted since the last pass.
            var stopping: bool
            var reopened: Array!{String}
            scope
            {
                .mutex.lock()
                defer .mutex.unlock()
                .queued.add(.posted.toSlice())
                .posted.clear()
                reopened = #move .reopened
                stopping = .stopping
            }

            for name in reopened
            {
                .retire(name)
            }

            // Start those the ring has room for, oldest first.
            while .cursor < .queued.count and .free.count
            {
                let post = .queued[.cursor]
                .cursor += 1
                .start(post.read, post.queue)
            }

            if .cursor == .queued.count
            {
                .queued.clear()
                .cursor = 0
            }

            .deliver()
            if stopping and not .queued.count and .free.count == .slots.count
            {
                return
            }

            // The eventfd read is always armed, so waiting for one completion always ends.
            .enter()
            .reap()
        }
    }

    // Submits the queued entries and waits for at least one completion.
    mtd enter()
    {
        Swag.atomicStore(.word(.sqTailAt), .tail)
        let submitted = Linux.io_uring_enter(.ringFd, .unsubmitted, 1, Linux.IORING_ENTER_GETEVENTS, null, 0)
        if submitted >= 0
        {
            .unsubmitted -= cast(u32, submitted)
            return
        }

        // An interrupted wait, or a kernel short of memory for a moment, retries on the next pass.
        let error = Linux.errno()
        if error != Linux.EINTR and error != Linux.EAGAIN and error != Linux.EBUSY
        {
            Swag.panic("io_uring_enter failed on a ring the file source owns", #curlocation)
        }
    }

    // Handles every completion the kernel has posted.
    mtd reap()
    {
        let cqes = cast([*] Linux.io_uring_cqe, .word(.cqesAt))
        var head = deref .word(.cqHeadAt)
        let tail = Swag.atomicLoad(.word(.cqTailAt))
        while head != tail
        {
            let cqe = cqes[head & .cqMask]
            .complete(cqe.user_data, cqe.res)
            head += 1
        }

        Swag.atomicStore(.word(.cqHeadAt), head)
    }

    // Returns the next submission entry, cleared.
    mtd nextEntry()->*Linux.io_uring_sqe
    {
        let sqe = ref (unwrap .sqes)[.tail & .sqMask]
        deref sqe    = {}
        .tail        += 1
        .unsubmitted += 1
        return sqe
    }

    // Arms the eventfd read that `wake` completes.
    mtd armWake()
    {
        let sqe = .nextEntry()
        sqe.opcode    = Linux.IORING_OP_READ
        sqe.fd        = .wakeFd
        sqe.addr      = cast(u64, ref .wakeValue)
        sqe.len       = #sizeof(u64)
        sqe.user_data = WakeTag
    }

    // Opens the file of `read` and places the read in the ring, or completes it at once.
    mtd start(read: *Read, queue: *CompletionQueue)
    {
        let span = read.beginProfile("Queue streaming file read")
        defer span.finish()
        if read.size > read.destination.count
        {
            read.setFailed("the destination is smaller than the range")
            .finish(read, queue)
            return
        }

        if not read.size
        {
            .finish(read, queue)
            return
        }

        let file = catch .open(read.resource, read.transientFile or read.stampFile) as e
        {
            read.setFailed(Errors.message(e))
            .finish(read, queue)
            return
        }

        read.observeFile(ref file.stream)
        let index = .free.popBack()
        .slots[index] = {read, queue, file, 0, .readsDirect(read, file)}
        file.inflight += 1
        .submitRead(index)
    }

    // Returns whether `read` goes past the page cache, opening its file for that the first time.
    mtd readsDirect(read: *Read, file: *FileRingFile)->bool
    {
        let rounded = (read.size + DirectUnit - 1) & ~(DirectUnit - 1)
        if not .direct or
           file.directFailed or
           read.offset % DirectUnit or
           cast(u64, read.destination.buffer) % DirectUnit or
           rounded > read.destination.count
        {
            return false
        }

        if file.directFd >= 0
        {
            return true
        }

        // A second open description of the file, switched to direct reads; the first one keeps
        // the ranges that are not aligned in the page cache.
        file.directStream = catch File.openRead(file.name)
        {
            file.directFailed = true
            return false
        }

        let fd = catch file.directStream.nativeFileDescriptor()
        {
            file.directFailed = true
            return false
        }

        // The path can have been replaced between opening the buffered and direct descriptors.
        let buffered = catch file.stream.version() orelse File.Version{}
        let direct   = catch file.directStream.version() orelse File.Version{}
        if not buffered.sameFile(direct)
        {
            file.directStream.close()
            file.directFailed = true
            return false
        }

        let flags = Linux.fcntl(fd, Linux.F_GETFL)
        if flags < 0 or Linux.fcntl(fd, Linux.F_SETFL, flags | Linux.O_DIRECT) < 0
        {
            file.directFailed = true
            return false
        }

        file.directFd = fd
        return true
    }

    // Queues the operation that reads what remains of the read in `slots[index]`.
    mtd submitRead(index: u32)
    {
        let slot = ref .slots[index]
        let read = unwrap slot.read
        let file = unwrap slot.file
        let sqe  = .nextEntry()
        var size = read.size - slot.done
        sqe.opcode = Linux.IORING_OP_READ
        sqe.fd     = file.fd
        if slot.direct
        {
            size   = (size + DirectUnit - 1) & ~(DirectUnit - 1)
            sqe.fd = file.directFd
        }

        sqe.off       = read.offset + slot.done
        sqe.addr      = cast(u64, read.destination.buffer + slot.done)
        sqe.len       = cast(u32, Math.min(size, .maxReadBytes))
        sqe.user_data = index + 1
    }

    // Handles the completion tagged `tag`, whose result is a byte count or a negated errno.
    mtd complete(tag: u64, result: s32)
    {
        if tag == WakeTag
        {
            .armWake()
            return
        }

        let index = cast(u32, tag - 1)
        let slot  = ref .slots[index]
        let read  = unwrap slot.read
        var span  = read.beginProfile("Complete streaming file read")
        span.bytes = result > 0 ? cast(u64, result) : 0
        defer span.finish()
        if result > 0
        {
            // A direct read stops short only at the end of the file; the page cache reads on.
            slot.done += cast(u64, result)
            if slot.done < read.size
            {
                slot.direct = slot.direct and slot.done % DirectUnit == 0
                .submitRead(index)
                return
            }
        }
        else if result == -Linux.EINVAL and slot.direct
        {
            // The file system refuses direct reads of the file: it is read through the page cache.
            slot.file!.directFailed = true
            slot.direct = false
            .submitRead(index)
            return
        }
        else if result == 0
        {
            read.setFailed("the range is outside the file")
        }
        else if result == -Linux.EINTR or result == -Linux.EAGAIN
        {
            .submitRead(index)
            return
        }
        else
        {
            read.setFailed(cast(string, cast(cstring, Linux.strerror(-result))))
        }

        let file = unwrap slot.file
        file.inflight -= 1
        if file.retired and not file.inflight
        {
            .close(file)
        }

        .finish(read, unwrap slot.queue)
        deref slot = {}
        .free.add(index)
    }

    // Adds a completed read to the batch of its queue.
    mtd finish(read: *Read, queue: *CompletionQueue)
    {
        for ref delivery in .deliveries where delivery.queue == queue
        {
            delivery.reads.add(read)
            return
        }

        with var delivery = FileRingDelivery{queue: queue}
        {
            .reads.add(read)
        }

        .deliveries.add(#move delivery)
    }

    // Pushes the reads completed in this pass, one batch per queue, and forgets the queues.
    mtd deliver()
    {
        for ref delivery in .deliveries
        {
            delivery.queue!.push(delivery.reads.toSlice())
        }

        .deliveries.clear()
    }

    // Retires `name`, or every cached file when the name is empty, keeping in-flight reads alive.
    mtd retire(name: String)
    {
        let all = name.isEmpty()
        for index in reversed(.files.count)
        {
            let file = .files[index]
            if file.retired or (not all and file.name != name)
            {
                continue
            }

            file.retired = true
            if not file.inflight
            {
                .close(file)
            }

            if not all
            {
                return
            }
        }
    }

    // Closes `file` and forgets it.
    mtd close(file: *FileRingFile)
    {
        for i in .files.count where .files[i] == file
        {
            .files.removeAtOrdered(i)
            break
        }

        Memory.delete(file)
    }

    // Returns the open file `name`, opening it, and closing the oldest idle one when too many are open.
    mtd open(name: String, transient = false)->*FileRingFile fail
    {
        for file in .files where not transient and file.name == name and not file.retired
        {
            return file
        }

        if .files.count >= KeptFiles
        {
            for i in .files.count where not .files[i].inflight
            {
                Memory.delete(.files[i])
                .files.removeAtOrdered(i)
                break
            }
        }

        var stream = try File.openRead(name)
        let file   = Memory.new!{FileRingFile}()
        file.name   = name
        file.retired = transient
        file.fd     = try stream.nativeFileDescriptor()
        file.stream = #move stream
        .files.add(file)
        return file
    }
}
