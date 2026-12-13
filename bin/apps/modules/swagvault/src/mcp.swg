using Core, Core.Errors, Gui

private const PathInput = #raw """{"type":"object","properties":{"path":{"type":"string"}},"required":["path"],"additionalProperties":false}"""

struct VaultMcpOperation
{
    id:     String
    kind:   VaultRequestKind = .Open
    path:   String
    status: string = ""
}

private struct VaultPathRequest
{
    path: String
}

private struct VaultOperationQuery
{
    requestId: String
}

private struct VaultRequestStatus
{
    status:    String
    requestId: String
}

private struct MountEntry
{
    path:     String
    mount:    String
    readOnly: bool
}

private struct MountList
{
    status:      String
    privateMode: bool
    mounts:      Array!{MountEntry}
}

func runVaultMcp() fail
{
    let tools: [6] Mcp.Tool = [
        {"list_mounts", "List the active Swag Vault mounts. Privacy mode hides container and destination paths.",
         #raw """{"type":"object","additionalProperties":false}""",
         func(_: string)->String fail => try sendMcpRequest(.ListMounts, "")},
        {"request_mount", "Ask the running Vault application to mount a local container. Enter any required access details in Vault.",
         PathInput, func(args: string)->String fail => try requestMcpPath(.Mount, args)},
        {"request_unmount", "Ask Vault to unmount a container normally. Open handles can cause Vault to refuse.",
         PathInput, func(args: string)->String fail => try requestMcpPath(.Unmount, args)},
        {"get_operation", "Read the status of the latest MCP mount or unmount request.",
         #raw """{"type":"object","properties":{"requestId":{"type":"string","minLength":1}},"required":["requestId"],"additionalProperties":false}""",
         ref queryMcpOperation},
        {"list_commands", "Discover the running Vault GUI's named commands, with help and arguments.",
         Lens.ListCommandSchema, func(args: string)->String fail => try sendMcpRequest(.ListCommands, args)},
        {"run_command", "Queue a named GUI command in the running Vault application.",
         Lens.RunCommandSchema, func(args: string)->String fail => try sendMcpRequest(.RunCommand, args)}
    ]
    try Mcp.serve("swagvault", tools)
}

private func requestMcpPath(kind: VaultRequestKind, arguments: string)->String fail
{
    let input = try Mcp.decode!{VaultPathRequest}(arguments)
    defer Memory.delete(input)
    if input.path.isEmpty() or not Path.isValidPathName(input.path)
    {
        fail BadParameterError{"Vault operations need a local container path"}
    }

    let path = try Path.absolute(input.path)
    return try sendMcpRequest(kind, path)
}

private func queryMcpOperation(arguments: string)->String fail
{
    let input = try Mcp.decode!{VaultOperationQuery}(arguments)
    defer Memory.delete(input)
    if input.requestId.isEmpty()
    {
        fail BadParameterError{"An operation query needs a request identifier"}
    }

    return try sendMcpRequest(.Operation, input.requestId)
}

private func sendMcpRequest(kind: VaultRequestKind, payload: string)->String fail
{
    var instance: Env.SessionInstance
    if try instance.acquire(ApplicationId)
    {
        if kind == .ListMounts
        {
            return try Mcp.encode(MountList{status: "not_running"})
        }

        fail SystemError{"Start Swag Vault before requesting a GUI or mount operation"}
    }

    let reply = try forwardVaultRequest(vaultSurfaceId(), kind, payload)
    if reply.isEmpty()
    {
        fail SystemError{"The running Swag Vault instance did not respond"}
    }

    return reply
}

impl MainWindow
{
    mtd runVaultRequest(kind: VaultRequestKind, payload: string)->String
    {
        return catch .dispatchVaultRequest(kind, payload) { return String.from(#raw """{"status":"failed"}""") }
    }

    private mtd dispatchVaultRequest(kind: VaultRequestKind, payload: string)->String fail
    {
        if kind == .ListCommands
        {
            return try .lens.listMcpCommands(payload, examples: not .privacyMode)
        }

        if kind == .RunCommand
        {
            return try .lens.runMcpCommand(payload)
        }

        if kind == .ListMounts
        {
            var result = MountList{status: "ready", privateMode: .privacyMode}
            for drive in .mountedDrives.drives
            {
                result.mounts.add({
                    path: .privacyMode ? String{} : drive.path,
                    mount: .privacyMode ? String{} : drive.mountLabel,
                    readOnly: drive.readOnly})
            }

            return try Mcp.encode(result)
        }

        .refreshMcpOperation()
        if kind == .Operation
        {
            let known = payload.count != 0 and payload == .mcpOperation.id
            return try Mcp.encode(VaultRequestStatus{status: known ? .mcpOperation.status : "unknown", requestId: payload})
        }

        if payload.count == 0 or not Path.isValidPathName(payload) or not Path.isRooted(payload)
        {
            return {}
        }

        if kind == .Open
        {
            .queueAutomaticMount(payload)
            .resident.activate()
            return String.from(#raw """{"status":"queued"}""")
        }

        if .shuttingDown or
           .resident.batch or
           .surface!.isDisabled or
           .operation.kind != .None or
           not .pendingMountPath.isEmpty() or
           .mcpOperation.status == "waiting_for_access"
        {
            return try Mcp.encode(VaultRequestStatus{status: "busy"})
        }

        if .isMounted(payload) == (kind == .Mount)
        {
            let status = kind == .Mount ? "already_mounted" : "not_mounted"
            return try Mcp.encode(VaultRequestStatus{status: status})
        }

        if kind == .Mount and not File.exists(payload)
        {
            return try Mcp.encode(VaultRequestStatus{status: "file_missing"})
        }

        .mcpOperation = {id: Guid64.random().toString(), kind: kind, path: payload, status: "queued"}
        if kind == .Mount
        {
            .queueAutomaticMount(payload)
            .resident.activate()
        }
        else
        {
            .unmountVault(payload)
        }

        return try Mcp.encode(VaultRequestStatus{status: .mcpOperation.status, requestId: .mcpOperation.id})
    }

    private mtd refreshMcpOperation()
    {
        if .mcpOperation.kind != .Mount or
           (.mcpOperation.status != "queued" and .mcpOperation.status != "waiting_for_access")
        {
            return
        }

        let path = .mcpOperation.path
        if .isMounted(path)
        {
            .mcpOperation.status = "mounted"
        }
        else if .operation.path != path and .pendingMountPath != path
        {
            .mcpOperation.status = .chosenPath == path ? "waiting_for_access" : "canceled"
        }
    }

    mtd reportMcpAccessCheck(error: maybe any)
    {
        if .mcpOperation.status != "queued" or
           .mcpOperation.kind != .Mount or
           .mcpOperation.path != .operation.path
        {
            return
        }

        if error is Error as volumeError where volumeError.kind == .PasswordOrDamaged
        {
            .mcpOperation.status = "waiting_for_access"
        }
        else if error != null
        {
            .mcpOperation.status = isCanceledError(error) ? "canceled" : "failed"
        }
    }

    mtd reportMcpOutcome(error: maybe any)
    {
        if (.mcpOperation.status != "queued" and .mcpOperation.status != "waiting_for_access") or
           .mcpOperation.path != .operation.path or
           not (.mcpOperation.kind == .Mount and (.operation.kind == .Mount or .operation.kind == .InstallDriver) or .mcpOperation.kind == .Unmount and .operation.kind == .Unmount)
        {
            return
        }

        if error != null
        {
            .mcpOperation.status = isBusyError(error) ? "busy" : (isCanceledError(error) ? "canceled" : "failed")
        }
        else if .operation.kind == .Mount
        {
            .mcpOperation.status = .isMounted(.operation.path) ? "mounted" : "canceled"
        }
        else if .operation.kind == .Unmount
        {
            .mcpOperation.status = "unmounted"
        }
    }
}
