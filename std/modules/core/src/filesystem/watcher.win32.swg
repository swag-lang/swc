#global if WINDOWS
#global public
#global namespace Directory
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

internal struct WatcherNative
{
    directory:     HANDLE
    event:         HANDLE
    overlapped:    OVERLAPPED
    buffer:        Array!{u8}
    pendingRename: String
    pending:       bool
    cancelled:     Swag.AtomicValue!{u32}
}

// Waits for the event of `state`, and returns whether it came before the end of the delay.
private func waitForRead(state: *WatcherNative, waitMilliseconds: u32)->bool fail
{
    #[Swag.Trusted("The state has its event open")]
    {
        return try WaitForSingleObject(state.event, waitMilliseconds) != WAIT_TIMEOUT
    }
}

// Gives the count of bytes that the read of `state`, which has ended, wrote in its buffer.
private func finishRead(state: *WatcherNative)->u32 fail
{
    var transferred: DWORD
    #[Swag.Trusted("The state has its directory open, and the system writes one number")]
    {
        try GetOverlappedResult(state.directory, ref state.overlapped, ref transferred, FALSE)
    }

    return transferred
}

// Asks the system to stop the read of `state`, which can have ended already.
private func cancelRead(state: *WatcherNative)
{
    #[Swag.Trusted("The state has its directory open")]
    {
        discard catch CancelIoEx(state.directory, ref state.overlapped)
    }
}

private func watchFilterNative(filter: WatchFilter)->DWORD
{
    var result: DWORD
    if filter.has(.FileName)
    {
        result |= FILE_NOTIFY_CHANGE_FILE_NAME
    }

    if filter.has(.DirectoryName)
    {
        result |= FILE_NOTIFY_CHANGE_DIR_NAME
    }

    if filter.has(.Attributes)
    {
        result |= FILE_NOTIFY_CHANGE_ATTRIBUTES
    }

    if filter.has(.Size)
    {
        result |= FILE_NOTIFY_CHANGE_SIZE
    }

    if filter.has(.LastWrite)
    {
        result |= FILE_NOTIFY_CHANGE_LAST_WRITE
    }

    if filter.has(.LastAccess)
    {
        result |= FILE_NOTIFY_CHANGE_LAST_ACCESS
    }

    if filter.has(.Creation)
    {
        result |= FILE_NOTIFY_CHANGE_CREATION
    }

    if filter.has(.Security)
    {
        result |= FILE_NOTIFY_CHANGE_SECURITY
    }

    return result
}

private func appendChange(changes: *Array!{Change}, kind: ChangeKind, root, relative: string, oldPath: maybe string = null)
{
    with var change: Change
    {
        .kind = kind
        .path = Path.combine(root, relative)
        if oldPath
        {
            .oldPath = oldPath
        }
    }

    changes.add(#move change)
}

// Ends a state whose read has ended.
private func dropWatcherNative(state: *WatcherNative)
{
    if state.event
    {
        WinApi.closeHandle(state.event)
    }

    if state.directory
    {
        WinApi.closeHandle(state.directory)
    }

    Memory.delete(state)
}

internal impl Watcher
{
    // Opens the directory `root` for the notifications of its changes.
    private func openDirectory(root: string)->HANDLE fail
        where result from nothing
    {
        let winPath = Utf16.toZeroTerminated(root)
        return try CreateFileW(winPath.buffer,
                               FILE_LIST_DIRECTORY,
                               FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                               null,
                               OPEN_EXISTING,
                               FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED,
                               null)
    }

    // Makes the event that the end of each read sets.
    private func openEvent()->HANDLE fail
        where result from nothing
    {
        return try CreateEventW(null, TRUE, FALSE, null)
    }

    mtd openNative() fail
    {
        let state = Memory.new!{WatcherNative}()
        .native = state
        var isOpened = false
        defer if not isOpened
        {
            .native = null
            dropWatcherNative(state)
        }

        state.directory = try openDirectory(.root.toString())
        state.event     = try openEvent()
        state.buffer.reserve(.options.bufferSize)
        state.buffer.count      = .options.bufferSize
        state.overlapped.hEvent = state.event
        try .issueRead()
        isOpened = true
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
        if state.pending
        {
            discard catch waitForRead(state, Swag.U32.Max)
            discard catch finishRead(state)
            state.pending = false
        }

        .native = null
        dropWatcherNative(state)
    }

    mtd cancelNative()
    {
        let state = unwrap .native
        if state.cancelled.exchange(1)
        {
            return
        }

        cancelRead(state)
    }

    private mtd issueRead() fail
    {
        let state = unwrap .native
        if state.pending
        {
            return
        }

        with state.overlapped
        {
            .Internal     = 0
            .InternalHigh = 0
            .data.Pointer = null
            .hEvent       = state.event
        }

        #[Swag.Trusted("The buffer and the request stay in the state, whose end waits for the read")]
        {
            catch ResetEvent(state.event)
            discard try ReadDirectoryChangesW(state.directory,
                                              state.buffer.buffer,
                                              cast(DWORD, state.buffer.count),
                                              .options.recurse ? TRUE : FALSE,
                                              watchFilterNative(.options.filter),
                                              null,
                                              ref state.overlapped,
                                              null)
        }

        state.pending = true

        // Cancellation can race the interval between the caller's state check and submission.
        // Rechecking after publication closes that gap without serializing the common path.
        if state.cancelled.load()
        {
            cancelRead(state)
        }
    }

    // Returns the record at `offset`, that the system wrote.
    private func recordAt(bytes: [..] const u8, offset: u64)->*const FILE_NOTIFY_INFORMATION
        where result from bytes
    {
        let record = bytes[offset until offset + #sizeof(FILE_NOTIFY_INFORMATION)]
        #[Swag.Trusted("The slice above has the bytes of the record, and the system aligns each one")]
        {
            return cast(*const FILE_NOTIFY_INFORMATION, record.buffer)
        }
    }

    // Returns the name after a record, that the system wrote.
    private func recordName(info: *const FILE_NOTIFY_INFORMATION)->[..] const u16
    {
        #[Swag.Trusted("The system writes this count of bytes after the record")]
        {
            return Swag.makeSlice(cast([*] const u16, ref info.FileName[0]), cast(u64, info.FileNameLength) / #sizeof(u16))
        }
    }

    private mtd parseChanges(transferred: u32)->WatchBatch
    {
        let state = unwrap .native
        var result: #returntype
        result.status = .Changes

        var offset = 0_u32
        for
        {
            let info = recordAt(state.buffer.toSlice(), offset)
            var name = Utf8.fromUtf16(recordName(info))
            Path.normalize(ref name)
            let relative = name.toString()

            if info.Action != FILE_ACTION_RENAMED_NEW_NAME and
               info.Action != FILE_ACTION_RENAMED_OLD_NAME and
               not state.pendingRename.isEmpty()
            {
                appendChange(ref result.changes, .Removed, .root.toString(), state.pendingRename.toString())
                state.pendingRename.clear()
            }

            switch info.Action
            {
            case FILE_ACTION_ADDED:
                appendChange(ref result.changes, .Added, .root.toString(), relative)

            case FILE_ACTION_REMOVED:
                appendChange(ref result.changes, .Removed, .root.toString(), relative)

            case FILE_ACTION_MODIFIED:
                appendChange(ref result.changes, .Modified, .root.toString(), relative)

            case FILE_ACTION_RENAMED_OLD_NAME:
                if not state.pendingRename.isEmpty()
                {
                    appendChange(ref result.changes, .Removed, .root.toString(), state.pendingRename.toString())
                }

                state.pendingRename = #move name

            case FILE_ACTION_RENAMED_NEW_NAME:
                if not state.pendingRename.isEmpty()
                {
                    let oldPath = Path.combine(.root.toString(), state.pendingRename.toString())
                    appendChange(ref result.changes, .Renamed, .root.toString(), relative, oldPath.toString())
                    state.pendingRename.clear()
                }
                else
                {
                    appendChange(ref result.changes, .Added, .root.toString(), relative)
                }

            default:
                appendChange(ref result.changes, .Modified, .root.toString(), relative)
            }

            if not info.NextEntryOffset
            {
                break
            }

            if info.NextEntryOffset > transferred - offset
            {
                break
            }

            offset += info.NextEntryOffset
        }

        return result
    }

    mtd nextNative(waitMilliseconds: u32)->WatchBatch fail
        where ends .native
    {
        let state = unwrap .native
        if state.cancelled.load()
        {
            return {status: .Cancelled}
        }

        try .issueRead()
        if not try waitForRead(state, waitMilliseconds)
        {
            return {status: .TimedOut}
        }

        var transferred: u32
        var errOutcome:  Swag.Error
        catch { transferred = try finishRead(state) } into errOutcome
        let err = errOutcome.value()
        state.pending = false
        if err != null
        {
            let systemError = assume cast (*const Swag.SystemError, err)
            if systemError.errorID == ERROR_OPERATION_ABORTED and state.cancelled.load()
            {
                return {status: .Cancelled}
            }

            try errOutcome.raise()
        }

        if not transferred
        {
            // A zero-byte completion means the native notification buffer overflowed. The
            // rename half may have lost its matching record, so do not pair it with a later batch.
            state.pendingRename.clear()
            return {status: .Overflow}
        }

        return .parseChanges(transferred)
    }
}
