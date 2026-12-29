#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux

using Core, Gui

private func launchRequestName(token: u64)->String
{
    var user: u32
    #[Swag.Trusted("The call takes nothing and gives a number")]
    {
        user = Linux.getuid()
    }

    return Format.toString("/swag.vault.launch.%.%", user, token)
}

private func sharedMemoryError()->Swag.SystemError
{
    return {"cannot allocate shared memory for the Swag Vault launch", errorID: cast(u64, Linux.errno())}
}

private func closeDescriptor(fd: s32)
{
    #[Swag.Trusted("The call takes one number")]
    {
        discard Linux.close(fd)
    }
}

private func unlinkSharedMemory(name: string)
{
    let native = String.from(name)
    #[Swag.Trusted("A String ends with a zero, and the system keeps no address of it")]
    {
        discard Linux.shm_unlink(native.storage())
    }
}

// Opens a shared memory object, and returns a negative number when the system refuses.
private func openSharedMemory(name: string, flags: s32, mode: u32)->s32
{
    let native = String.from(name)
    #[Swag.Trusted("A String ends with a zero, and the system keeps no address of it")]
    {
        return Linux.shm_open(native.storage(), flags, mode)
    }
}

// Maps the request that a descriptor holds, for 'unmapRequest' to release.
private func mapRequest(fd: s32)->maybe *LaunchRequest
    where result from nothing
{
    #[Swag.Trusted("The object has the size of a request, which is all integers, and 'mmap' gives a whole mapping or -1")]
    {
        let view = Linux.mmap(null, #sizeof(LaunchRequest), Linux.PROT_READ | Linux.PROT_WRITE, Linux.MAP_SHARED, fd, 0)
        if not view or cast(s64, view) == -1
        {
            return null
        }

        return cast(*LaunchRequest, view)
    }
}

private func unmapRequest(request: *LaunchRequest)
    where ends request
{
    #[Swag.Trusted("The address is the one 'mapRequest' gave, with the length it mapped")]
    {
        discard Linux.munmap(request, #sizeof(LaunchRequest))
    }
}

func forwardVaultRequest(surfaceId: string, kind: VaultRequestKind, payload: string)->String fail
    where waits
{
    let token = Guid64.random().value
    let name  = launchRequestName(token)
    let flags = Linux.O_RDWR | Linux.O_CREAT | Linux.O_EXCL | Linux.O_CLOEXEC
    let fd    = openSharedMemory(name, flags, 0x180)
    if fd < 0
    {
        fail sharedMemoryError()
    }

    defer
    {
        unlinkSharedMemory(name)
        closeDescriptor(fd)
    }

    var sized: s32
    #[Swag.Trusted("The call takes two numbers")]
    {
        sized = Linux.ftruncate(fd, #sizeof(LaunchRequest))
    }

    if sized != 0
    {
        fail sharedMemoryError()
    }

    let request = mapRequest(fd)
    if not request
    {
        fail sharedMemoryError()
    }

    let mapped: *LaunchRequest = request
    defer unmapRequest(mapped)
    return try mapped.send(surfaceId, token, kind, payload)
}

func receiveVaultRequest(window: *MainWindow, token: u64, launch: bool)
    where waits
    where ends window.mcpOperation
    where ends any Application.timersToDelete
    where ends any ConcatBuffer.firstBucket
{
    let name = launchRequestName(token)
    let fd   = openSharedMemory(name, Linux.O_RDWR | Linux.O_CLOEXEC, 0)
    if fd < 0
    {
        return
    }

    defer closeDescriptor(fd)

    // The object has to be one of the same user, closed to the others, and of the size of a request.
    var owned: bool
    #[Swag.Trusted("'fstat' writes one 'stat', and 'getuid' takes nothing")]
    {
        var info: Linux.stat
        owned = Linux.fstat(fd, ref info) == 0 and
                info.st_uid == Linux.getuid() and
                (info.st_mode & 0x3F) == 0 and
                info.st_size == #sizeof(LaunchRequest)
    }

    if not owned
    {
        return
    }

    let request = mapRequest(fd)
    if not request
    {
        return
    }

    let mapped: *LaunchRequest = request
    defer unmapRequest(mapped)
    unlinkSharedMemory(name)
    mapped.receive(window, launch)
}
