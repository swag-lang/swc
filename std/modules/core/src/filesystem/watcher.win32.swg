#global if WINDOWS
#global public
#global namespace Directory

using Win32

private struct WatcherNative
{
    directory:     HANDLE
    event:         HANDLE
    overlapped:    OVERLAPPED
    buffer:        Array!{u8}
    pendingRename: String
    pending:       bool
    cancelled:     Swag.AtomicValue!{u32}
}

private func watcherNative(value: maybe *void)->*WatcherNative => cast(*WatcherNative, unwrap value)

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

internal impl Watcher
{
    mtd openNative() fail
    {
        let raw   = Memory.alloc(#sizeof(WatcherNative))
        let state = cast(*WatcherNative, raw)
        Swag.init(state, 1)
        defer if not .native
        {
            Swag.drop(state, 1)
            Memory.free(raw, #sizeof(WatcherNative))
        }

        let winPath = Utf16.toZeroTerminated(.root.toString())
        state.directory = try CreateFileW(winPath.buffer,
                                          FILE_LIST_DIRECTORY,
                                          FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                          null,
                                          OPEN_EXISTING,
                                          FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED,
                                          null)
        defer if not .native and state.directory
        {
            CloseHandle(state.directory)
        }

        state.event = try CreateEventW(null, TRUE, FALSE, null)
        defer if not .native and state.event
        {
            CloseHandle(state.event)
        }

        state.buffer.reserve(.options.bufferSize)
        state.buffer.count      = .options.bufferSize
        state.overlapped.hEvent = state.event
        try .issueRead(state)
        .native = state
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
        if state.pending
        {
            discard catch WaitForSingleObject(state.event, Swag.U32.Max)
            var transferred: DWORD
            discard catch GetOverlappedResult(state.directory, ref state.overlapped, ref transferred, FALSE)
            state.pending = false
        }

        CloseHandle(state.event)
        CloseHandle(state.directory)
        Swag.drop(state, 1)
        Memory.free(cast([*] void, state), #sizeof(WatcherNative))
        .native = null
    }

    mtd cancelNative()
    {
        let state = watcherNative(.native)
        if state.cancelled.exchange(1)
        {
            return
        }

        discard catch CancelIoEx(state.directory, ref state.overlapped)
    }

    private mtd issueRead(state: *WatcherNative) fail
    {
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

        catch ResetEvent(state.event)
        discard try ReadDirectoryChangesW(state.directory,
                                          state.buffer.buffer,
                                          cast(DWORD, state.buffer.count),
                                          .options.recurse ? TRUE : FALSE,
                                          watchFilterNative(.options.filter),
                                          null,
                                          ref state.overlapped,
                                          null)
        state.pending = true

        // Cancellation can race the interval between the caller's state check and submission.
        // Rechecking after publication closes that gap without serializing the common path.
        if state.cancelled.load()
        {
            discard catch CancelIoEx(state.directory, ref state.overlapped)
        }
    }

    private mtd parseChanges(state: *WatcherNative, transferred: u32)->WatchBatch
    {
        var result: #returntype
        result.status = .Changes

        var offset = 0_u32
        for
        {
            let info      = cast(*const FILE_NOTIFY_INFORMATION, (state.buffer.storage() + offset))
            let nameData  = cast([*] const u16, ref info.FileName[0])
            let nameUnits = cast(u64, info.FileNameLength) / #sizeof(u16)
            var name      = Utf8.fromUtf16(Swag.makeSlice(nameData, nameUnits))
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
        let state = watcherNative(.native)
        if state.cancelled.load()
        {
            return {status: .Cancelled}
        }

        try .issueRead(state)
        if try WaitForSingleObject(state.event, waitMilliseconds) == WAIT_TIMEOUT
        {
            return {status: .TimedOut}
        }

        var transferred: DWORD
        var errOutcome:  Swag.Error
        catch GetOverlappedResult(state.directory, ref state.overlapped, ref transferred, FALSE) into errOutcome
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

        return .parseChanges(state, transferred)
    }
}
