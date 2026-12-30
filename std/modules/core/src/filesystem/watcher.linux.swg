#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global namespace Directory

struct WatchedDirectory
{
    descriptor: s32
    path:       String
}

struct PendingWatchMove
{
    cookie:    u32
    path:      String
    directory: bool
    report:    bool
    expires:   u64
}

struct WatcherNative
{
    descriptor            = -1_s32
    cancellation: [2] s32 = [-1, -1]
    allocator:    maybe Swag.IAllocator
    buffer:       Array!{u8}
    directories:  Array!{WatchedDirectory}
    moves:        Array!{PendingWatchMove}
    clock:        Time.Stopwatch
    cancelled:    Swag.AtomicValue!{u32}
    rootDescriptor        = -1_s32
}

// Makes the queue of events of the system, and gives its descriptor or a negative number.
private func openEventQueue()->s32
{
    #[Swag.Trusted("The call only takes a number")]
    {
        return Linux.inotify_init1(Linux.IN_NONBLOCK | Linux.IN_CLOEXEC)
    }
}

// Makes the two ends of a pipe, and gives the native result.
private func openPipe(ends: [..] s32)->s32
{
    Swag.assert(ends.count == 2)
    #[Swag.Trusted("The system writes two descriptors")]
    {
        return Linux.pipe2(ends.buffer, Linux.O_NONBLOCK | Linux.O_CLOEXEC)
    }
}

// Asks for the events of the directory `path`, and gives the number of this watch or a negative one.
private func addPathWatch(queue: s32, path: *const String, mask: u32)->s32
{
    #[Swag.Trusted("The path of a String ends with a zero")]
    {
        return Linux.inotify_add_watch(queue, path.storage(), mask)
    }
}

// Asks for no more events of a watch, that the system can have removed already.
private func removePathWatch(queue, watch: s32)
{
    #[Swag.Trusted("The call only takes numbers")]
    {
        discard Linux.inotify_rm_watch(queue, watch)
    }
}

// Waits until one of `descriptors` has something, and gives the native result.
private func pollDescriptors(descriptors: [..] Linux.pollfd, timeout: s32)->s32
{
    #[Swag.Trusted("The system reads and writes this count of structures")]
    {
        return Linux.poll(descriptors.buffer, cast(u64, descriptors.count), timeout)
    }
}

private func watchPathContains(parent, path: string)->bool
{
    if parent == path
    {
        return true
    }

    return Utf8.startsWith(path, parent) and
           path.count > parent.count and
           (parent[parent.count - 1] == '/' or path[parent.count] == '/')
}

private func appendWatchChange(changes: *Array!{Change}, kind: ChangeKind, path: string, oldPath: string = "")
{
    var change: Change
    change.kind    = kind
    change.path    = String.from(path)
    change.oldPath = String.from(oldPath)
    changes.add(#move change)
}

private func watchFilterNative(options: WatchOptions)->u32
{
    let filter = options.filter
    var mask   = Linux.IN_DELETE_SELF | Linux.IN_MOVE_SELF | Linux.IN_EXCL_UNLINK | Linux.IN_ONLYDIR

    // Name events also maintain recursive subscriptions and pair moves independently of filtering.
    mask |= Linux.IN_CREATE | Linux.IN_DELETE | Linux.IN_MOVED_FROM | Linux.IN_MOVED_TO
    if filter.has(.Size) or filter.has(.LastWrite)
    {
        mask |= Linux.IN_MODIFY
        if options.writeTransitions
        {
            mask |= Linux.IN_CLOSE_WRITE
        }
    }

    if filter.has(.Attributes) or filter.has(.Security)
    {
        mask |= Linux.IN_ATTRIB
    }

    if filter.has(.LastAccess)
    {
        mask |= Linux.IN_ACCESS
    }

    return mask
}

private func dropWatcherNative(state: *WatcherNative)
{
    if state.descriptor >= 0
    {
        Posix.close(state.descriptor)
    }

    for descriptor in state.cancellation
    {
        if descriptor >= 0
        {
            Posix.close(descriptor)
        }
    }

    Memory.delete(state, #copy state.allocator)
}

internal impl WatcherNative
{
    // Watches `root`, and with `recurse` the directories below it.
    //
    // A directory below `root` can disappear while this runs, and is then left out. One that this watcher already
    // watches under the same path keeps its subscription.
    mtd addWatchTree(options: WatchOptions, root: string) fail
        where ends .directories
    {
        var paths: Array!{String}
        paths.add(root)
        while not paths.isEmpty()
        {
            var path       = paths.popBack()
            let native     = try Path.nativePath(path)
            let mask       = watchFilterNative(options) | Linux.IN_DONT_FOLLOW
            let descriptor = addPathWatch(.descriptor, ref native, mask)
            if descriptor < 0
            {
                let error = Linux.errno()
                if path != root and (error == Linux.ENOENT or error == Linux.ENOTDIR)
                {
                    continue
                }

                try Errors.failLinuxError(error, path)
            }

            let known = .findWatch(descriptor)
            if known != Swag.U64.Max
            {
                // A directory created while its parent was listed is found there and reported by an event.
                if .directories[known].path == path
                {
                    continue
                }

                // Multiple directory paths can alias one inode through bind mounts.
                // Reject ambiguity rather than overwrite a watch's path or recurse forever.
                try Errors.failLinuxError(Linux.ENOTSUP, path)
            }

            var directory: WatchedDirectory
            directory.descriptor = descriptor
            directory.path       = path
            .directories.add(#move directory)
            if not options.recurse
            {
                continue
            }

            let entries = catch enumerateOneNative(path) as error
            {
                if path != root and error is Errors.FileNotFoundError
                {
                    continue
                }

                fail error
            }

            for entry in entries
            {
                let name = Path.fileName(entry.fullName) orelse ""
                if entry.isDirectory() and
                   name != "." and
                   name != ".." and
                   not entry.attributes.has(File.FileAttributes.ReparsePoint)
                {
                    paths.add(entry.fullName)
                }
            }
        }
    }

    private mtd removeWatchTree(path: string)
        where ends .directories
    {
        var index = 0_u64
        while index < .directories.count
        {
            if watchPathContains(path, .directories[index].path.toString())
            {
                removePathWatch(.descriptor, .directories[index].descriptor)
                .directories.removeAt(index)
            }
            else
            {
                index += 1
            }
        }
    }

    // Returns the index of the directory that `descriptor` watches, or [[Swag.U64.Max]].
    private mtd const findWatch(descriptor: s32)->u64
    {
        for ref directory, index in .directories where directory.descriptor == descriptor
        {
            return index
        }

        return Swag.U64.Max
    }

    // Returns whether the directory `path` has its own subscription.
    private mtd const isWatched(path: string)->bool
    {
        for ref directory in .directories where directory.path == path
        {
            return true
        }

        return false
    }

    // Returns the index of the pending move that `cookie` identifies, or [[Swag.U64.Max]].
    private mtd const findMove(cookie: u32)->u64
    {
        for ref move, index in .moves where move.cookie == cookie
        {
            return index
        }

        return Swag.U64.Max
    }

    // Subscribes to a directory that appeared inside a recursive scope.
    //
    // Changes made before the subscription are lost, so the batch asks for a rescan. The directory can be gone
    // already: the events that follow its creation then tell where it went.
    private mtd addNewDirectory(options: WatchOptions, path: string, batch: *WatchBatch) fail
        where ends .directories
    {
        if options.recurse
        {
            batch.status = .Overflow
            catch .addWatchTree(options, path) as error
            {
                if not (error is Errors.FileNotFoundError)
                {
                    fail error
                }
            }
        }
    }

    // Gives the watched directories below a renamed one their new paths.
    private mtd renameWatchTree(oldPath, newPath: string)
    {
        for ref watched in .directories where watchPathContains(oldPath, watched.path)
        {
            var renamed = String.from(newPath)
            renamed      += watched.path.toString()[oldPath.count to]
            watched.path = #move renamed
        }
    }

    // Returns the start of the record at `offset`, without the name after it.
    private func eventAt(bytes: [..] const u8, offset: u64)->*const Linux.inotify_event
        where result from bytes
    {
        let record = bytes[offset until offset + #sizeof(Linux.inotify_event)]
        #[Swag.Trusted("The slice above has all the bytes, and the system aligns each record")]
        {
            return cast(*const Linux.inotify_event, record.buffer)
        }
    }

    // Applies every record of one native read and returns false when the stream lost its position.
    mtd parseWatchEvents(options: WatchOptions, count: u64, batch: *WatchBatch)->bool fail
        where ends .directories
        where ends .moves
        where ends batch.changes
    {
        var offset = 0_u64
        while offset < count
        {
            if count - offset < #sizeof(Linux.inotify_event)
            {
                return false
            }

            let event  = eventAt(.buffer.toSlice(), offset)
            let length = #sizeof(Linux.inotify_event) + cast(u64, event.len)
            if length > count - offset
            {
                return false
            }

            offset += length
            if (event.mask & (Linux.IN_Q_OVERFLOW | Linux.IN_UNMOUNT)) != 0
            {
                return false
            }

            if event.wd == .rootDescriptor and
               (event.mask & (Linux.IN_DELETE_SELF | Linux.IN_MOVE_SELF | Linux.IN_IGNORED)) != 0
            {
                return false
            }

            let watched = .findWatch(event.wd)
            if watched == Swag.U64.Max
            {
                continue
            }

            if (event.mask & Linux.IN_IGNORED) != 0
            {
                .directories.removeAt(watched)
                continue
            }

            if event.len == 0
            {
                continue
            }

            let bytes      = .buffer.toSlice()[offset - event.len until offset]
            let nameLength = Slice.findLinear(bytes, 0)
            if nameLength == Swag.U64.Max
            {
                return false
            }

            let name      = cast(string, bytes[until nameLength])
            let parent    = .directories[watched].path
            let path      = Path.combine(parent, name)
            let directory = (event.mask & Linux.IN_ISDIR) != 0
            let report    = directory ? options.filter.has(.DirectoryName) : options.filter.has(.FileName)

            // A moved-out subtree can still emit events until its move is resolved.
            // Reusing a pending name would also put Added before the delayed Removed.
            // Report the gap rather than expose stale paths or reverse their event order.
            for move in .moves
            {
                if move.path.toString() == path.toString() or
                   (directory and watchPathContains(path.toString(), move.path.toString())) or
                   (move.directory and watchPathContains(move.path.toString(), parent.toString()))
                {
                    return false
                }
            }

            if (event.mask & Linux.IN_MOVED_FROM) != 0
            {
                var move: PendingWatchMove
                move.cookie    = event.cookie
                move.path      = path
                move.directory = directory
                move.report    = report
                move.expires   = .clock.elapsedMilliseconds() + 50
                .moves.add(#move move)
            }
            else if (event.mask & Linux.IN_MOVED_TO) != 0
            {
                let source = .findMove(event.cookie)
                if source == Swag.U64.Max
                {
                    if report
                    {
                        appendWatchChange(ref batch.changes, .Added, path.toString())
                    }

                    if directory
                    {
                        try .addNewDirectory(options, path.toString(), batch)
                    }

                    continue
                }

                let move = .moves[source]
                if directory != move.directory
                {
                    return false
                }

                if directory
                {
                    .renameWatchTree(move.path.toString(), path.toString())

                    // A new directory can be renamed before its creation is read, which found nothing to watch.
                    if not .isWatched(path.toString())
                    {
                        try .addNewDirectory(options, path.toString(), batch)
                    }
                }

                if report
                {
                    appendWatchChange(ref batch.changes, .Renamed, path.toString(), move.path.toString())
                }

                .moves.removeAt(source)
            }
            else if (event.mask & Linux.IN_CREATE) != 0
            {
                if report or options.filter.has(.Creation)
                {
                    appendWatchChange(ref batch.changes, .Added, path.toString())
                }

                if directory
                {
                    try .addNewDirectory(options, path.toString(), batch)
                }
            }
            else if (event.mask & Linux.IN_DELETE) != 0
            {
                if directory
                {
                    .removeWatchTree(path.toString())
                }

                if report
                {
                    appendWatchChange(ref batch.changes, .Removed, path.toString())
                }
            }
            else if (event.mask & (Linux.IN_MODIFY | Linux.IN_CLOSE_WRITE | Linux.IN_ATTRIB | Linux.IN_ACCESS)) != 0
            {
                let kind = options.writeTransitions and (event.mask & Linux.IN_MODIFY) != 0 ? ChangeKind.Writing : ChangeKind.Modified
                appendWatchChange(ref batch.changes, kind, path.toString())
            }
        }

        return true
    }

    // Reports the moves whose destination never appeared as removals.
    //
    // Returns the delay before the next pending move expires, or [[Swag.U64.Max]] without one.
    mtd expireMoves(now: u64, changes: *Array!{Change})->u64
        where ends .directories
        where ends .moves
        where ends changes
    {
        var delay = Swag.U64.Max
        var index = 0_u64
        while index < .moves.count
        {
            let move = .moves[index]
            if now < move.expires
            {
                delay = Math.min(delay, move.expires - now)
                index += 1
                continue
            }

            if move.directory
            {
                .removeWatchTree(move.path.toString())
            }

            if move.report
            {
                appendWatchChange(changes, .Removed, move.path.toString())
            }

            .moves.removeAt(index)
        }

        return delay
    }
}

internal impl Watcher
{
    mtd openNative() fail
    {
        let allocator = unwrap Swag.getContext().allocator
        let state     = Memory.new!{WatcherNative}(allocator)
        state.allocator = allocator
        .native         = state
        var isOpened = false
        defer if not isOpened
        {
            .native = null
            dropWatcherNative(state)
        }

        state.descriptor = openEventQueue()
        if state.descriptor < 0
        {
            try Errors.failLinuxError(Linux.errno(), .root)
        }

        if openPipe(state.cancellation) != 0
        {
            try Errors.failLinuxError(Linux.errno())
        }

        state.buffer.resize(.options.bufferSize)
        state.clock.start()
        try state.addWatchTree(.options, .root.toString())
        state.rootDescriptor = state.directories[0].descriptor
        isOpened = true
    }

    mtd cancelNative()
    {
        let state = unwrap .native
        if state.cancelled.exchange(1)
        {
            return
        }

        for
        {
            if Posix.write(state.cancellation[1], "x") == 1
            {
                return
            }

            let error = Linux.errno()
            if error == Linux.EAGAIN
            {
                return
            }

            if error != Linux.EINTR
            {
                Swag.panic("cannot wake the directory watcher", #curlocation)
            }
        }
    }

    mtd closeNative()
        where ends .native
    {
        if not .native
        {
            return
        }

        let state = .native
        .cancelNative()
        .native = null
        dropWatcherNative(state)
    }

    private mtd invalidateWatch()->WatchBatch
    {
        .cancelNative()
        return {status: .Overflow}
    }

    mtd nextNative(waitMilliseconds: u32)->WatchBatch fail
        where ends .native
    {
        return catch .waitForChanges(waitMilliseconds) as error
        {
            // Any native failure makes the recursive subscription potentially incomplete.
            .cancelNative()
            fail error
        }
    }

    private mtd waitForChanges(waitMilliseconds: u32)->WatchBatch fail
    {
        let state    = unwrap .native
        let deadline = state.clock.elapsedMilliseconds() + cast(u64, waitMilliseconds)
        var batch: WatchBatch
        batch.status = .Changes

        for
        {
            if state.cancelled.load()
            {
                return {status: .Cancelled}
            }

            let received = Posix.read(state.descriptor, state.buffer.toSlice())
            if received > 0
            {
                if not try state.parseWatchEvents(.options, cast(u64, received), ref batch)
                {
                    return .invalidateWatch()
                }

                if batch.status == .Overflow or not batch.changes.isEmpty()
                {
                    if batch.status == .Overflow
                    {
                        batch.changes.clear()
                    }

                    return batch
                }

                if waitMilliseconds != Swag.U32.Max and state.clock.elapsedMilliseconds() >= deadline
                {
                    return {status: .TimedOut}
                }

                continue
            }

            if received == 0
            {
                return .invalidateWatch()
            }

            let error = Linux.errno()
            if error == Linux.EINTR
            {
                continue
            }

            if error != Linux.EAGAIN
            {
                try Errors.failLinuxError(error, .root)
            }

            let now       = state.clock.elapsedMilliseconds()
            var remaining = Swag.U64.Max
            if waitMilliseconds != Swag.U32.Max
            {
                remaining = deadline - Math.min(now, deadline)
            }

            remaining = Math.min(remaining, state.expireMoves(now, ref batch.changes))
            if not batch.changes.isEmpty()
            {
                return batch
            }

            if remaining == 0
            {
                return {status: .TimedOut}
            }

            var fds: [2] Linux.pollfd
            fds[0] = {fd: state.descriptor, events: Linux.POLLIN}
            fds[1] = {fd: state.cancellation[0], events: Linux.POLLIN}
            let timeout = remaining == Swag.U64.Max ? -1_s32 : cast(s32, Math.min(remaining, cast(u64, Swag.S32.Max)))
            let ready   = pollDescriptors(fds, timeout)
            if ready < 0
            {
                let pollError = Linux.errno()
                if pollError != Linux.EINTR
                {
                    try Errors.failLinuxError(pollError, .root)
                }
            }
            else
            {
                for descriptor in fds where descriptor.revents & (Linux.POLLERR | Linux.POLLHUP | Linux.POLLNVAL)
                {
                    try Errors.failLinuxError(Linux.EBADF, .root)
                }
            }
        }
    }
}
