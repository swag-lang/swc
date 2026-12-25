#global if Core.WINDOWS

using Core, Win32

namespace WinFsp
{
    // Bits of `FSP_FSCTL_VOLUME_PARAMS.Flags`, which WinFsp declares as a bitfield and therefore
    // gives no names an importer can use. The positions are the declaration order of that
    // bitfield; they are part of the driver ABI and move only with a new WinFsp version.
    const VolumeCasePreservedNames     = 1_u32 << 1
    const VolumeUnicodeOnDisk          = 1_u32 << 2
    const VolumePersistentAcls         = 1_u32 << 3
    const VolumeReadOnly               = 1_u32 << 9
    const VolumePostCleanupModified    = 1_u32 << 10
    const VolumePassDirectoryName      = 1_u32 << 13
    const VolumeFlushAndPurgeOnCleanup = 1_u32 << 14

    // One WinFsp file system serving a volume at a mount point.
    #[Swag.NoCopy]
    struct WinFspMount
    {
        fileSystem:   maybe *FspFileSystem
        context:      maybe *NativeMountContext
        holdsRuntime: bool     // Whether this mount counts towards `g_WinFsp.mountCount`.
    }

    impl WinFspMount
    {
        // Mounts `volume` at `mountPoint`: loads WinFsp, creates the file system, and starts serving
        // it. Any failure stops what was started.
        mtd start(volume: *Volume, mountPoint: string) fail
            where ends any NativeMountContext
        {
            try loadWinFsp()

            // The reference is taken the moment the runtime is up, before anything that can
            // fail: every failure below unwinds through `stop`, and that is what releases it.
            .holdsRuntime       = true
            g_WinFsp.mountCount += 1

            discard catch registerPortableWinFsp() as e
            {
                .stop()
                fail e
            }

            traceWinFspStage("portable driver registration complete")

            if not g_FspInterfaceReady
            {
                traceWinFspStage("building FSP_FILE_SYSTEM_INTERFACE")
                g_FspInterface      = makeInterface()
                g_FspInterfaceReady = true
                traceWinFspStage("FSP_FILE_SYSTEM_INTERFACE ready")
            }

            .context        = Memory.new!{NativeMountContext}()
            .context.volume = volume
            let sddl = Utf16.toZeroTerminated("O:BAG:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FA;;;WD)")
            if not ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.buffer, SddlRevisionOne, ref .context.defaultSecurity, null)
            {
                .stop()
                fail volumeError(.DriverUnavailable, GetLastError())
            }

            traceWinFspStage("default security descriptor created")

            traceWinFspStage("initializing FSP_FSCTL_VOLUME_PARAMS")
            var params: FspVolumeParams
            params.version                  = cast(u16, #sizeof(params))
            params.sectorSize               = 512
            params.sectorsPerAllocationUnit = 8
            params.maxComponentLength       = 255
            traceWinFspStage("volume geometry initialized")
            params.volumeCreationTime = volumeTimeNow()
            params.volumeSerialNumber = volumeSerialNumber(params.volumeCreationTime)
            traceWinFspStage("volume identity initialized")
            params.fileInfoTimeout = 1000

            // Cached pages can delay WinFsp's final Close after the last application handle is
            // gone. Purge them at cleanup so ordinary unmount still waits for real open files.
            params.flags = VolumeCasePreservedNames |
                           VolumeUnicodeOnDisk |
                           VolumePersistentAcls |
                           VolumePostCleanupModified |
                           VolumePassDirectoryName |
                           VolumeFlushAndPurgeOnCleanup

            // Saying it here is what makes Explorer, and every program that asks Windows before
            // it tries, treat the drive as read only. The volume refuses the write on its own
            // too — see [[Volume.open]] — but a refusal that arrives as a failed write is a
            // program reporting an error, where this one is a drive that never offered.
            if volume.readOnly
            {
                params.flags |= VolumeReadOnly
            }

            traceWinFspStage("volume flags initialized")
            let fileSystemName = Utf16.toZeroTerminated("swagvault")
            traceWinFspStage("copying filesystem name")
            Swag.memcpy(params.fileSystemName.buffer, fileSystemName.storage(), fileSystemName.count * #sizeof(u16))

            // A local DOS device alone has no volume name GetFinalPathNameByHandle can resolve.
            // A WinFsp UNC prefix supports that API without a global, privileged drive mount.
            // Each mount owns its namespace; WinFsp routes it locally without a network server.
            let prefix = Utf16.toZeroTerminated(Format.toString("\\swagvault\\%", Guid64.random()))
            Swag.memcpy(params.prefix.buffer, prefix.storage(), prefix.count * #sizeof(u16))
            traceWinFspStage("FSP_FSCTL_VOLUME_PARAMS ready")

            let deviceName = Utf16.toZeroTerminated(WinFspNetName)
            let fsCreate   = g_WinFsp.fsCreate
            traceWinFspStage("calling FspFileSystemCreate")
            let createStatus = fsCreate(deviceName.buffer, ref params, ref g_FspInterface, ref .fileSystem)
            traceWinFspStage(Format.toString("FspFileSystemCreate returned %{X}", statusBits(createStatus)))
            if createStatus != StatusSuccess
            {
                .stop()
                fail volumeError(.DriverUnavailable, statusBits(createStatus))
            }

            let fileSystem = unwrap .fileSystem
            fileSystem.userContext = .context

            // WinFsp keeps namespace mutations ordered while reads and file I/O may proceed on
            // different dispatcher threads. Volume callbacks add their own short-lived data lock.
            (g_WinFsp.setGuard)(fileSystem, 0)
            let mountPoint16 = Utf16.toZeroTerminated(mountPoint)
            traceWinFspStage("calling FspFileSystemSetMountPoint")
            var status = (g_WinFsp.setMountPoint)(fileSystem, mountPoint16.buffer)
            traceWinFspStage(Format.toString("FspFileSystemSetMountPoint returned %{X}", statusBits(status)))
            if status == StatusSuccess
            {
                traceWinFspStage("calling FspFileSystemStartDispatcher")
                status = (g_WinFsp.startDispatcher)(fileSystem, 0)
                traceWinFspStage(Format.toString("FspFileSystemStartDispatcher returned %{X}", statusBits(status)))
            }

            if status != StatusSuccess
            {
                .stop()
                fail volumeError(.DriverUnavailable, statusBits(status))
            }

            traceWinFspStage("WinFspMount initialized in place")
        }

        // Windows posts Close asynchronously after CloseHandle returns. Briefly drain these
        // already-closing descriptors while denying new opens; live handles still report busy.
        mtd prepareStop(force: bool) fail
        {
            const CloseDrainMilliseconds = 100_u32
            if .context
            {
                try .context.activity.beginStop(force, CloseDrainMilliseconds)
            }
        }

        // Stops serving, removes the mount point, and releases the runtime reference; safe to call on
        // a partly started mount.
        mtd stop()
            where ends any NativeMountContext
        {
            if .fileSystem
            {
                Swag.assert(.fileSystem != null)
                (g_WinFsp.stopDispatcher)(.fileSystem)
                (g_WinFsp.removeMountPoint)(.fileSystem)
                (g_WinFsp.destroy)(.fileSystem)
                .fileSystem = null
            }

            if .context
            {
                if .context.defaultSecurity
                {
                    discard LocalFree(.context.defaultSecurity)
                }

                Memory.delete(.context)
                .context = null
            }

            // The library, the driver registration and the staged runtime tree are shared, so
            // only the mount that turns the count to zero may take them down. Unloading them
            // under a drive that is still exposed would take that drive with them.
            if .holdsRuntime
            {
                .holdsRuntime = false
                Swag.assert(g_WinFsp.mountCount != 0)
                g_WinFsp.mountCount -= 1
                if not g_WinFsp.mountCount
                {
                    unloadWinFsp()
                }
            }
        }

        mtd opDrop() { .stop() }
    }
}
