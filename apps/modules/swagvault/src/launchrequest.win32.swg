#global #[Swag.StrictSafety]
#global if Core.WINDOWS

using Core, Gui, Win32

private func launchRequestName(token: u64)->Array!{u16}
{
    return Utf16.toZeroTerminated(Format.toString("Local\\Swag.Vault.Launch.%", token))
}

// Creates the mapping of a request, or returns the one that has this name. 'alreadyExists' tells the two apart.
private func createRequestMapping(name: [..] const u16, alreadyExists: *bool)->HANDLE fail
{
    #[Swag.Trusted("The name ends with a zero and the system copies it, and no address of the caller is kept")]
    {
        let handle = try CreateFileMappingW(INVALID_HANDLE_VALUE, null, PAGE_READWRITE, 0, #sizeof(LaunchRequest), name.buffer)
        deref alreadyExists = GetLastError() == ERROR_ALREADY_EXISTS
        return handle
    }
}

private func openRequestMapping(name: [..] const u16)->HANDLE fail
{
    #[Swag.Trusted("The name ends with a zero, and the system keeps no address of it")]
    {
        return try OpenFileMappingW(FILE_MAP_WRITE, FALSE, name.buffer)
    }
}

private func closeRequestMapping(handle: HANDLE)
{
    #[Swag.Trusted("The system only reads the number of the handle")]
    {
        CloseHandle(handle)
    }
}

// Maps the request of a mapping, for 'unmapRequest' to release.
private func mapRequest(handle: HANDLE)->*LaunchRequest fail
    where result from nothing
{
    #[Swag.Trusted("The system fails when the mapping is smaller than the size of a request, which is all integers")]
    {
        let view = try MapViewOfFile(handle, FILE_MAP_WRITE, 0, 0, #sizeof(LaunchRequest))
        return assume cast(*LaunchRequest, view)
    }
}

private func unmapRequest(request: *LaunchRequest)
    where ends request
{
    #[Swag.Trusted("The address is the one 'mapRequest' gave")]
    {
        discard catch UnmapViewOfFile(request)
    }
}

func forwardVaultRequest(surfaceId: string, kind: VaultRequestKind, payload: string)->String fail
    where waits
{
    let token = Guid64.random().value
    let name  = launchRequestName(token)
    var alreadyExists: bool
    let handle = try createRequestMapping(name.toSlice(), ref alreadyExists)
    defer closeRequestMapping(handle)
    if alreadyExists
    {
        return {}
    }

    let request = try mapRequest(handle)
    defer unmapRequest(request)
    return try request.send(surfaceId, token, kind, payload)
}

func receiveVaultRequest(window: *MainWindow, token: u64, launch: bool)
    where waits
    where ends window.mcpOperation
    where ends any Application.timersToDelete
    where ends any ConcatBuffer.firstBucket
{
    let name   = launchRequestName(token)
    let handle = catch openRequestMapping(name.toSlice())
    {
        return
    }

    defer closeRequestMapping(handle)
    let request = catch mapRequest(handle)
    {
        return
    }

    defer unmapRequest(request)
    request.receive(window, launch)
}
