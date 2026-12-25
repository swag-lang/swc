#global if Core.WINDOWS

using Core, Win32

namespace WinFsp
{
    // An open container served as a Windows drive.
    #[Swag.NoCopy]
    struct MountedVolume
    {
        volume:     Volume
        volumeOpen: bool
        mount:      WinFspMount
    }

    impl MountedVolume
    {
        // Opens the container and exposes it on `mountPoint`.
        //
        // `readOnly` travels no further than [[Volume.open]] and the volume parameters WinFsp is
        // given: the drive is what carries the state, so nothing here has to remember it.
        mtd open(path: string, password: [..] const u8, mountPoint: string, readOnly = false, protectionPassword: [..] const u8 = "") fail
            where ends any NativeMountContext
        {
            .volume     = try Volume.open(path, password, readOnly, protectionPassword)
            .volumeOpen = true
            traceWinFspStage("calling WinFspMount.start from MountedVolume.open")
            discard catch .mount.start(ref .volume, mountPoint) as e
            {
                discard catch .close(force: true)
                fail e
            }

            traceWinFspStage("WinFspMount.start returned to MountedVolume.open")
            traceWinFspStage("MountedVolume initialized in place")
        }

        // Unmounts, then commits and closes the volume; the volume closes even when the commit fails.
        mtd close(force = false) fail
            where ends .volume
            where ends any NativeMountContext
        {
            try .mount.prepareStop(force)
            .mount.stop()
            if .volumeOpen
            {
                defer
                {
                    .volume.close()
                    .volumeOpen = false
                }

                if .volume.dirty and not .volume.readOnly
                {
                    try .volume.commit()
                }
            }
        }

        mtd opDrop() { discard catch .close(force: true) }
    }
}

// Creates the Windows mount behind the platform-neutral application handle.
func mountVaultNative(path: string, password: [..] const u8, destination: string, readOnly: bool, protectionPassword: [..] const u8)->*void fail
    where result from nothing
{
    let mounted = Memory.new!{WinFsp.MountedVolume}()
    discard catch mounted.open(path, password, destination, readOnly, protectionPassword) as e
    {
        Memory.delete(mounted)
        fail e
    }

    return mounted
}

// Stops and releases the Windows mount even when flushing it reports a failure.
func unmountVaultNative(handle: *maybe *void, force: bool) fail
{
    let mounted = cast(*WinFsp.MountedVolume, unwrap deref handle)
    try mounted.mount.prepareStop(force)
    deref handle = null
    var unmountErrorOutcome: Swag.Error
    discard catch mounted.close(force: true) into unmountErrorOutcome
    Memory.delete(mounted)
    try unmountErrorOutcome.raise()
}

func mountedVaultSpaceNative(handle: *void)->MountedVaultSpace
{
    let mounted = cast(*WinFsp.MountedVolume, handle)
    mounted.volume.accessLock.lockShared()
    defer mounted.volume.accessLock.unlockShared()
    return MountedVaultSpace{mounted.volume.totalBytes(), mounted.volume.freeBytes()}
}
