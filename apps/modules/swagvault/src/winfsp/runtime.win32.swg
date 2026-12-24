#global if WINDOWS
#global #[Swag.StrictSafety]

using Core, Win32

namespace WinFsp
{
    // The export `name` of the loaded runtime, given as a literal so it is zero-terminated. A
    // missing export means the bundled runtime is not the one Swag Vault was built against.
    func winFspExport(name: string)->*const void fail
    {
        let address = GetProcAddress(g_WinFsp.module, name.buffer)
        if not address
        {
            fail volumeError(.DriverUnavailable)
        }

        return address
    }

    // Binds every WinFsp export the mount uses, and fails when one is missing.
    #[Swag.Propagate]
    func resolveWinFspApi() fail
    {
        let setSecurity = winFspExport("FspSetSecurityDescriptor")
        g_WinFsp.fsCreate                 = cast(FspFileSystemCreateFn, winFspExport("FspFileSystemCreate"))
        g_WinFsp.destroy                  = cast(FspFileSystemDeleteFn, winFspExport("FspFileSystemDelete"))
        g_WinFsp.setMountPoint            = cast(FspFileSystemSetMountPointFn, winFspExport("FspFileSystemSetMountPoint"))
        g_WinFsp.removeMountPoint         = cast(FspFileSystemRemoveMountPointFn, winFspExport("FspFileSystemRemoveMountPoint"))
        g_WinFsp.startDispatcher          = cast(FspFileSystemStartDispatcherFn, winFspExport("FspFileSystemStartDispatcher"))
        g_WinFsp.stopDispatcher           = cast(FspFileSystemStopDispatcherFn, winFspExport("FspFileSystemStopDispatcher"))
        g_WinFsp.addDirInfo               = cast(FspFileSystemAddDirInfoFn, winFspExport("FspFileSystemAddDirInfo"))
        g_WinFsp.setGuard                 = cast(FspFileSystemSetGuardFn, winFspExport("FspFileSystemSetOperationGuardStrategyF"))
        g_WinFsp.setSecurityDescriptor    = cast(FspSetSecurityDescriptorFn, setSecurity)
        g_WinFsp.setSecurityAddress       = setSecurity
        g_WinFsp.deleteSecurityDescriptor = cast(FspDeleteSecurityDescriptorFn, winFspExport("FspDeleteSecurityDescriptor"))
        g_WinFsp.registerServer           = cast(WinFspRegistrationFn, winFspExport("DllRegisterServer"))
        g_WinFsp.unregisterServer         = cast(WinFspRegistrationFn, winFspExport("DllUnregisterServer"))
        g_WinFsp.setDebugLogHandle        = cast(FspDebugLogSetHandleFn, winFspExport("FspDebugLogSetHandle"))
        g_WinFsp.startService             = cast(FspFsctlStartServiceFn, winFspExport("FspFsctlStartService"))
    }

    // A log file of the temporary directory, or of the working directory when Windows gives none.
    func tempLogPath(name: string)->String
    {
        let temp = Env.getSpecialDirectory(.Temp)
        return temp.isEmpty() ? name : Path.combine(temp, name)
    }

    // The WinFsp debug log, and the trace of the loading stages kept by integration builds.
    func winFspLogPath()->String      => tempLogPath("vault-WinFsp.log")
    func winFspStageLogPath()->String => tempLogPath("vault-WinFsp-stage.log")

    // Appends a loading stage to the trace; only integration builds keep one.
    func traceWinFspStage(message: string)
    {
        #static if not #hastag("vault.integration")
        {
            return
        }

        var stream = catch File.open(winFspStageLogPath(), .Append, .Write, .Read)
        {
            return
        }

        discard catch stream.write(message.buffer, message.count)
        discard catch stream.write(("\n").buffer, 1)
        stream.close()
    }

    // Sends the WinFsp debug output to its log file for the registration that follows.
    func beginWinFspLog()->NativeHandle
    {
        let logPath16 = Utf16.toZeroTerminated(winFspLogPath())
        let handle    = catch CreateFileW(logPath16.buffer, GenericWrite, ShareRead, null, 2, NormalFile, null) { return InvalidHandle }
        if handle != InvalidHandle
        {
            (g_WinFsp.setDebugLogHandle)(handle)
        }

        return handle
    }

    // Stops the WinFsp debug output and closes its log file.
    func endWinFspLog(handle: NativeHandle)
    {
        if handle == InvalidHandle
        {
            return
        }

        (g_WinFsp.setDebugLogHandle)(InvalidHandle)
        CloseHandle(handle)
    }

    // What the WinFsp debug log says, or where to find it when it cannot be read.
    func winFspLogDetail()->String
    {
        var detail = catch File.readAllText(winFspLogPath()) { return Format.toString("Diagnostic log: %", winFspLogPath()) }
        detail.trim()
        return detail.isEmpty() ? Format.toString("Diagnostic log: %", winFspLogPath()) : detail
    }

    // Removes the runtime this process staged; a runtime staged by the guardian is its own to remove.
    func discardStagedRuntime()
    {
        if g_WinFsp.guardianManaged
        {
            return
        }

        removeRuntimeTree(g_WinFsp.runtimeRoot)
        g_WinFsp.runtimeRoot.clear()
    }

    // Loads WinFsp once: the installed runtime when there is one, otherwise the signed portable
    // runtime shipped next to the executable, registered by the elevated guardian.
    func loadWinFsp() fail
    {
        if g_WinFsp.module
        {
            return
        }

        g_WinFsp.portable = false

        #static if #hastag("vault.integration")
        {
            discard catch File.writeAllBytes(winFspStageLogPath(), Swag.makeSlice(cast([*] const u8, ("load requested\n").buffer), ("load requested\n").count))
        }

        let installedPath = g_WinFsp.guardianProcess ? String{} : installedLibrary()
        if not installedPath.isEmpty()
        {
            g_WinFsp.module = loadLibrary(installedPath)
            if not g_WinFsp.module
            {
                fail volumeError(.DriverUnavailable, GetLastError())
            }
        }
        else
        {
            if g_WinFsp.guardianProcess
            {
                traceWinFspStage("staging portable runtime")
                g_WinFsp.dllPath = try stagePortableWinFsp()
                traceWinFspStage("portable runtime staged")
            }
            else
            {
                try ensurePortableGuardian()
                g_WinFsp.dllPath = g_WinFsp.guardianDllPath
            }

            g_WinFsp.module = loadLibrary(g_WinFsp.dllPath)
            traceWinFspStage("LoadLibraryW returned")
            g_WinFsp.portable = true
        }

        if not g_WinFsp.module
        {
            discardStagedRuntime()

            fail volumeError(.DriverUnavailable, GetLastError())
        }

        traceWinFspStage("resolving WinFsp exports")
        discard catch resolveWinFspApi() as e
        {
            discard FreeLibrary(g_WinFsp.module)
            g_WinFsp.module = null
            discardStagedRuntime()

            fail e
        }

        traceWinFspStage("WinFsp exports resolved")

        if g_WinFsp.portable
        {
            traceWinFspStage("portable SxS runtime ready")
        }
    }

    // Releases WinFsp: unregisters the portable driver this process registered, unloads the
    // library, and removes the staged runtime once nothing holds it.
    func unloadWinFsp()
    {
        if g_WinFsp.portable and g_WinFsp.guardianManaged
        {
            if g_WinFsp.module
            {
                discard FreeLibrary(g_WinFsp.module)
                g_WinFsp.module = null
            }

            g_WinFsp.portable = false
            return
        }

        var canRemoveRuntime = true
        if g_WinFsp.portable and g_WinFsp.registered
        {
            if (g_WinFsp.unregisterServer)() < 0
            {
                canRemoveRuntime = false
            }
            else
            {
                g_WinFsp.registered = false
            }
        }

        if g_WinFsp.module
        {
            discard FreeLibrary(g_WinFsp.module)
            g_WinFsp.module = null
        }

        if canRemoveRuntime
        {
            removeRuntimeTree(g_WinFsp.runtimeRoot)
        }

        g_WinFsp.runtimeRoot.clear()
        g_WinFsp.dllPath.clear()
        g_WinFsp.portable = false
    }
}
