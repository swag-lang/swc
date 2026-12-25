#global if #os == Swag.TargetOs.Linux
#global namespace Directory

private struct WatchedDirectory
{
    descriptor: s32
    path:       String
}

private struct PendingWatchMove
{
    cookie:    u32
    path:      String
    directory: bool
    report:    bool
    expires:   u64
}

private struct WatcherNative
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

private func watcherNative(value: maybe *void)->*WatcherNative => cast(*WatcherNative, unwrap value)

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
        discard Linux.close(state.descriptor)
    }

    for descriptor in state.cancellation
    {
        if descriptor >= 0
        {
            discard Linux.close(descriptor)
        }
    }

    let allocator = state.allocator
    Swag.drop(state, 1)
    Memory.free(state, #sizeof(WatcherNative), allocator)
}

internal impl Watcher
{
    mtd openNative() fail
    {
        let allocator = unwrap Swag.getContext().allocator
        let state     = cast(*WatcherNative, Memory.alloc(#sizeof(WatcherNative), allocator))
        Swag.init(state, 1)
        state.allocator = allocator
        defer if not .native
        {
            dropWatcherNative(state)
        }

        state.descriptor = Linux.inotify_init1(Linux.IN_NONBLOCK | Linux.IN_CLOEXEC)
        if state.descriptor < 0
        {
            try Errors.failLinuxError(Linux.errno(), .root)
        }

        if Linux.pipe2(state.cancellation.buffer, Linux.O_NONBLOCK | Linux.O_CLOEXEC) != 0
        {
            try Errors.failLinuxError(Linux.errno())
        }

        state.buffer.reserve(.options.bufferSize)
        state.buffer.count = .options.bufferSize
        state.clock.start()
        try .addWatchTree(state, .root.toString())
        state.rootDescriptor = state.directories[0].descriptor
        .native = state
    }

    private mtd addWatchTree(state: *WatcherNative, root: string) fail
    {
        var paths: Array!{String}
        paths.add(root)
        while not paths.isEmpty()
        {
            var path       = paths.popBack()
            let native     = try Path.nativePath(path)
            let mask       = watchFilterNative(.options) | Linux.IN_DONT_FOLLOW
            let descriptor = Linux.inotify_add_watch(state.descriptor, native.storage(), mask)
            if descriptor < 0
            {
                try Errors.failLinuxError(Linux.errno(), path)
            }

            // Multiple directory paths can alias one inode through bind mounts.
            // Reject ambiguity rather than overwrite a watch's path or recurse forever.
            if findWatch(state, descriptor) != Swag.U64.Max
            {
                try Errors.failLinuxError(Linux.ENOTSUP, path)
            }

            var directory: WatchedDirectory
            directory.descriptor = descriptor
            directory.path       = path
            state.directories.add(#move directory)
            if not .options.recurse
            {
                continue
            }

            let entries = try enumerateOneNative(path)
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

    mtd cancelNative()
    {
        let state = watcherNative(.native)
        if state.cancelled.exchange(1)
        {
            return
        }

        for
        {
            if Linux.write(state.cancellation[1], "x".buffer, 1) == 1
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

        let state = watcherNative(.native)
        .cancelNative()
        .native = null
        dropWatcherNative(state)
    }

    private mtd invalidateWatch()->WatchBatch
    {
        .cancelNative()
        return {status: .Overflow}
    }

    private mtd removeWatchTree(state: *WatcherNative, path: string)
    {
        var index = 0_u64
        while index < state.directories.count
        {
            if watchPathContains(path, state.directories[index].path.toString())
            {
                discard Linux.inotify_rm_watch(state.descriptor, state.directories[index].descriptor)
                state.directories.removeAt(index)
            }
            else
            {
                index += 1
            }
        }
    }

    // Returns the index of the directory that `descriptor` watches, or [[Swag.U64.Max]].
    private func findWatch(state: *WatcherNative, descriptor: s32)->u64
    {
        for ref directory, index in state.directories where directory.descriptor == descriptor
        {
            return index
        }

        return Swag.U64.Max
    }

    // Returns the index of the pending move that `cookie` identifies, or [[Swag.U64.Max]].
    private func findMove(state: *WatcherNative, cookie: u32)->u64
    {
        for ref move, index in state.moves where move.cookie == cookie
        {
            return index
        }

        return Swag.U64.Max
    }

    // Subscribes to a directory that appeared inside a recursive scope.
    //
    // Changes made before the subscription are lost, so the batch asks for a rescan.
    private mtd addNewDirectory(state: *WatcherNative, path: string, batch: *WatchBatch) fail
    {
        if .options.recurse
        {
            try .addWatchTree(state, path)
            batch.status = .Overflow
        }
    }

    // Gives the watched directories below a renamed one their new paths.
    private func renameWatchTree(state: *WatcherNative, oldPath, newPath: string)
    {
        for ref watched in state.directories where watchPathContains(oldPath, watched.path)
        {
            var renamed = String.from(newPath)
            renamed      += watched.path.toString()[oldPath.count to]
            watched.path = #move renamed
        }
    }

    // Applies every record of one native read and returns false when the stream lost its position.
    private mtd parseWatchEvents(state: *WatcherNative, count: u64, batch: *WatchBatch)->bool fail
    {
        var offset = 0_u64
        while offset < count
        {
            if count - offset < #sizeof(Linux.inotify_event)
            {
                return false
            }

            let event  = cast(*const Linux.inotify_event, state.buffer.storage() + offset)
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

            if event.wd == state.rootDescriptor and
               (event.mask & (Linux.IN_DELETE_SELF | Linux.IN_MOVE_SELF | Linux.IN_IGNORED)) != 0
            {
                return false
            }

            let watched = findWatch(state, event.wd)
            if watched == Swag.U64.Max
            {
                continue
            }

            if (event.mask & Linux.IN_IGNORED) != 0
            {
                state.directories.removeAt(watched)
                continue
            }

            if event.len == 0
            {
                continue
            }

            let bytes      = state.buffer.storage() + offset - event.len
            var nameLength = 0_u64
            while nameLength < event.len and bytes[nameLength] != 0
            {
                nameLength += 1
            }

            if nameLength == event.len
            {
                return false
            }

            let name      = cast(string, Swag.makeSlice(bytes, nameLength))
            let parent    = state.directories[watched].path
            let path      = Path.combine(parent, name)
            let directory = (event.mask & Linux.IN_ISDIR) != 0
            let report    = directory ? .options.filter.has(.DirectoryName) : .options.filter.has(.FileName)

            // A moved-out subtree can still emit events until its move is resolved.
            // Reusing a pending name would also put Added before the delayed Removed.
            // Report the gap rather than expose stale paths or reverse their event order.
            for move in state.moves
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
                move.expires   = state.clock.elapsedMilliseconds() + 50
                state.moves.add(#move move)
            }
            else if (event.mask & Linux.IN_MOVED_TO) != 0
            {
                let source = findMove(state, event.cookie)
                if source == Swag.U64.Max
                {
                    if report
                    {
                        appendWatchChange(ref batch.changes, .Added, path.toString())
                    }

                    if directory
                    {
                        try .addNewDirectory(state, path.toString(), batch)
                    }

                    continue
                }

                let move = state.moves[source]
                if directory != move.directory
                {
                    return false
                }

                if directory
                {
                    renameWatchTree(state, move.path.toString(), path.toString())
                }

                if report
                {
                    appendWatchChange(ref batch.changes, .Renamed, path.toString(), move.path.toString())
                }

                state.moves.removeAt(source)
            }
            else if (event.mask & Linux.IN_CREATE) != 0
            {
                if report or .options.filter.has(.Creation)
                {
                    appendWatchChange(ref batch.changes, .Added, path.toString())
                }

                if directory
                {
                    try .addNewDirectory(state, path.toString(), batch)
                }
            }
            else if (event.mask & Linux.IN_DELETE) != 0
            {
                if directory
                {
                    .removeWatchTree(state, path.toString())
                }

                if report
                {
                    appendWatchChange(ref batch.changes, .Removed, path.toString())
                }
            }
            else if (event.mask & (Linux.IN_MODIFY | Linux.IN_CLOSE_WRITE | Linux.IN_ATTRIB | Linux.IN_ACCESS)) != 0
            {
                let kind = .options.writeTransitions and (event.mask & Linux.IN_MODIFY) != 0 ? ChangeKind.Writing : ChangeKind.Modified
                appendWatchChange(ref batch.changes, kind, path.toString())
            }
        }

        return true
    }

    // Reports the moves whose destination never appeared as removals.
    //
    // Returns the delay before the next pending move expires, or [[Swag.U64.Max]] without one.
    private mtd expireMoves(state: *WatcherNative, now: u64, changes: *Array!{Change})->u64
    {
        var delay = Swag.U64.Max
        var index = 0_u64
        while index < state.moves.count
        {
            let move = state.moves[index]
            if now < move.expires
            {
                delay = Math.min(delay, move.expires - now)
                index += 1
                continue
            }

            if move.directory
            {
                .removeWatchTree(state, move.path.toString())
            }

            if move.report
            {
                appendWatchChange(changes, .Removed, move.path.toString())
            }

            state.moves.removeAt(index)
        }

        return delay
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
        let state    = watcherNative(.native)
        let deadline = state.clock.elapsedMilliseconds() + cast(u64, waitMilliseconds)
        var batch: WatchBatch
        batch.status = .Changes

        for
        {
            if state.cancelled.load()
            {
                return {status: .Cancelled}
            }

            let received = Linux.read(state.descriptor, state.buffer.storage(), state.buffer.count)
            if received > 0
            {
                if not try .parseWatchEvents(state, cast(u64, received), ref batch)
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

            remaining = Math.min(remaining, .expireMoves(state, now, ref batch.changes))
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
            let ready   = Linux.poll(fds.buffer, fds.count, timeout)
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
