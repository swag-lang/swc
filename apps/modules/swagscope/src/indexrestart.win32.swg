#global if #os == Swag.TargetOs.Windows
#global internal

using Core, Gui, Win32

func canLaunchIndexRestart()->bool
{
    return not Swag.jit() and not Env.isSandboxed() and IsUserAnAdmin() == 0
}

// Full volume records can include paths hidden from the normal account token.
func canPersistFileIndex()->bool => Env.isSandboxed() or IsUserAnAdmin() == 0

private func indexRestartEvent(id: string)->Array!{u16}
{
    return Utf16.toZeroTerminated(Format.toString("Local\\SwagScopeRestart-%", id))
}

impl ViewerWorkspace
{
    mtd startIndexRestart(document: *ViewerWindow) fail
        where ends any Application
    {
        if not .canRestartForNtfs()
        {
            fail Errors.BadParameterError{"administrator restart is unavailable"}
        }

        .indexRestart.launching = true
        defer .indexRestart.launching = false

        let id        = Guid128.random().toString()
        let eventName = indexRestartEvent(id)
        let ready     = try CreateEventW(null, TRUE, FALSE, eventName.buffer)
        defer #fail CloseHandle(ready)

        try .primary.saveState()
        let snapshot = indexRestartPath(id)
        var state    = .captureIndexRestart(document)
        try state.save(me, snapshot)
        var started = false
        defer if not started
        {
            discard catch File.delete(snapshot)
        }

        let executable = try Env.Process.currentExecutablePath()
        let file       = Utf16.toZeroTerminated(executable)
        let directory  = Utf16.toZeroTerminated(Path.directoryName(executable) orelse "")
        let verb       = Utf16.toZeroTerminated("runas")
        var token      = String.from(IndexRestartArgument)
        token.append(id)
        let parameter = Utf16.toZeroTerminated(token)
        var request: SHELLEXECUTEINFOW
        request.cbSize       = cast(DWORD, #sizeof(request))
        request.fMask        = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC
        request.lpVerb       = verb.buffer
        request.lpFile       = file.buffer
        request.lpParameters = parameter.buffer
        request.lpDirectory  = directory.buffer
        request.nShow        = SW_SHOWNORMAL
        catch
        {
            try ShellExecuteExW(ref request)
        } as error
        {
            if error is Swag.SystemError as native
            {
                if native.errorID == ERROR_CANCELLED
                {
                    CloseHandle(ready)
                    return
                }
            }

            fail error
        }

        // The shell returns an opaque process handle independent of the request strings.
        let processHandle = cast(ULONG_PTR, request.hProcess)
        if not processHandle
        {
            fail Swag.SystemError{"Windows did not return the restarted process"}
        }

        .indexRestart.child    = cast(HANDLE, processHandle)
        .indexRestart.ready    = ready
        .indexRestart.timer    = .addTimer(50_ms)
        .indexRestart.deadline = Time.monotonicMicroseconds() + 30_000_000
        .indexRestart.snapshot = snapshot
        started = true
    }
}

impl IndexRestart
{
    mtd poll()->IndexRestartStatus
    {
        let ready = waitForSingleObjectStatus(cast(HANDLE, .ready), 0)
        if ready.result == WAIT_OBJECT_0
        {
            return .Ready
        }

        let child = waitForSingleObjectStatus(cast(HANDLE, .child), 0)
        if ready.result != WAIT_TIMEOUT or
           child.result != WAIT_TIMEOUT or
           Time.monotonicMicroseconds() >= .deadline
        {
            return .Failed
        }

        return .Waiting
    }

    mtd clear()
    {
        if .ready
        {
            CloseHandle(cast(HANDLE, .ready))
            .ready = null
        }

        if .child
        {
            CloseHandle(cast(HANDLE, .child))
            .child = null
        }

        if not .snapshot.isEmpty()
        {
            discard catch File.delete(.snapshot)
            .snapshot.clear()
        }
    }
}

func runIndexRestart(index: #move ViewerPluginRegistry, id: string) fail
{
    var parsed: Guid128
    if not Guid128.tryParse(id, ref parsed) or IsUserAnAdmin() == 0 or Env.isSandboxed()
    {
        fail Errors.BadParameterError{"invalid administrator restart"}
    }

    let canonical      = parsed.toString()
    let state          = try IndexRestartSession.load(indexRestartPath(canonical))
    let volume: String = state.volume
    let workspace      = try createScopeWorkspace(#move index, state.bounds)
    workspace.indexRestartSession = #move state
    workspace.surface!.show()

    scope
    {
        let eventName = indexRestartEvent(canonical)
        let ready     = OpenEventW(EVENT_MODIFY_STATE, FALSE, eventName.buffer)
        if not ready
        {
            let error = GetLastError()
            workspace.surface.hide()
            try failWinError(error)
        }

        defer CloseHandle(ready)
        try SetEvent(ready)
    }

    if not volume.isEmpty()
    {
        warmFileIndex(volume, searchFallback: true)
    }

    let exitCode = g_App.run()
    if exitCode
    {
        Env.exit(exitCode)
    }
}
