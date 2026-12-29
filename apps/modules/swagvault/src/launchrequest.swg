#global #[Swag.StrictSafety]

using Core, Gui

const OpenVaultMessage = 2_u32
const McpVaultMessage  = 3_u32

// Resolves the file in the caller's working directory before handing it to another process.
func vaultLaunchFile(arguments: [..] const string)->String
{
    if arguments.count <= 1
    {
        return {}
    }

    for argument in arguments[1 to]
    {
        let runtimeSetting = argument == "swag.sandbox" or argument == "swag.test" or Utf8.startsWith(argument, "swag.") and Utf8.contains(argument, "=")
        if runtimeSetting or Utf8.startsWith(argument, "--") or not Path.isValidPathName(argument)
        {
            continue
        }

        let path = catch Path.absolute(argument) { continue }
        if File.exists(path)
        {
            return path
        }
    }

    return {}
}

enum VaultRequestKind: u32
{
    Open
    ListMounts
    Mount
    Unmount
    Operation
    ListCommands
    RunCommand
}

private const VaultRequestKinds = [VaultRequestKind.Open, .ListMounts, .Mount, .Unmount, .Operation, .ListCommands, .RunCommand]

// The mapping keeps the original launch layout so a file can reach a running Vault across
// versions. The separate MCP message prefixes its payload with the request kind and writes its
// reply into the same mapping before the sender releases it.
struct LaunchRequest
{
    size:     u32
    accepted: u32
    bytes:    [128 * 1024] u8
}

impl LaunchRequest
{
    mtd send(surfaceId: string, token: u64, kind: VaultRequestKind, payload: string)->String fail
    {
        let launch  = kind == .Open
        let message = launch ? OpenVaultMessage : McpVaultMessage
        let offset  = launch ? 0_u64 : #sizeof(u32)
        if payload.count > .bytes.count - offset
        {
            fail Core.Errors.BadParameterError{"Vault request payload exceeds 128 KiB"}
        }

        if not launch
        {
            Crypto.store32(.bytes[until offset], cast(u32, kind))
        }

        if payload.count != 0
        {
            Slice.copy(.bytes[offset until offset + payload.count], payload)
        }

        Atomic.exchange(ref .size, cast(u32, offset + payload.count))

        // The session lock can become visible before its native window is ready.
        var delivered = false
        for _ in 250
        {
            if not delivered
            {
                delivered = Surface.sendCustomMessage(surfaceId, message, token)
            }

            if Atomic.get(ref .accepted) != 0 and .size <= .bytes.count
            {
                if launch
                {
                    return String.from(#raw """{"status":"queued"}""")
                }

                return String.from(cast(string, .bytes[until .size]))
            }

            Threading.Thread.sleep(20_ms)
        }

        return {}
    }

    mtd receive(window: *MainWindow, launch: bool)
        where waits
        where ends window.mcpOperation
        where ends any Application.timersToDelete
        where ends any ConcatBuffer.firstBucket
    {
        let size = Atomic.get(ref .size)
        if size == 0 or size > .bytes.count or Atomic.get(ref .accepted) != 0
        {
            return
        }

        if launch
        {
            let path  = String.from(cast(string, .bytes[until size]))
            let reply = window.runVaultRequest(.Open, path)
            if not reply.isEmpty()
            {
                Atomic.exchange(ref .accepted, 1)
            }

            return
        }

        const HeaderSize = #sizeof(u32)
        if size < HeaderSize
        {
            return
        }

        let code = Crypto.load32(.bytes[until HeaderSize])
        if code == cast(u32, VaultRequestKind.Open) or code >= VaultRequestKinds.count
        {
            return
        }

        let payload = String.from(cast(string, .bytes[HeaderSize until size]))
        var reply   = window.runVaultRequest(VaultRequestKinds[code], payload)
        if reply.count > .bytes.count
        {
            reply = #raw """{"status":"response_too_large"}"""
        }

        if not reply.isEmpty()
        {
            Slice.copy(.bytes[until reply.count], reply.toSlice())
        }

        .size = cast(u32, reply.count)
        Atomic.exchange(ref .accepted, 1)
    }
}

func forwardVaultLaunch(surfaceId, path: string)->bool fail
    where waits
{
    let response = try forwardVaultRequest(surfaceId, .Open, path)
    return not response.isEmpty()
}

func vaultSurfaceId()->String
    => Format.toString("%.%", SurfaceId, Hash.hash64(Env.getSpecialDirectory(.UserAppData)))
