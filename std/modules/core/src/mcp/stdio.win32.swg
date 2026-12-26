#global if WINDOWS
#global namespace Mcp
#global #[Swag.StrictSafety]

using Win32

func readInput(buffer: [..] u8, polling: bool)->s32 fail
{
    var limit = cast(DWORD, buffer.count)
    if polling
    {
        var available: DWORD
        if not countAvailable(ref available)
        {
            return try endOrFail("Cannot poll MCP input")
        }

        if not available
        {
            return 0
        }

        limit = Math.min(limit, available)
    }

    var read: DWORD
    if not readBytes(buffer[until limit], ref read)
    {
        return try endOrFail("Cannot read MCP input")
    }

    return read == 0 ? -1 : cast(s32, read)
}

// Returns the end of the input when the last call found a closed pipe, and fails otherwise.
private func endOrFail(message: string)->s32 fail
{
    let error = WinApi.lastError()
    if error == ERROR_BROKEN_PIPE or error == ERROR_NO_DATA
    {
        return -1
    }

    fail Swag.SystemError{message, errorID: error}
}

// Gives the count of bytes that the standard input has ready, and returns whether the call succeeds.
private func countAvailable(count: *DWORD)->bool
{
    #[Swag.Trusted("The system writes one number")]
    {
        return cast(bool, PeekNamedPipe(GetStdHandle(STD_INPUT_HANDLE), null, 0, null, count, null))
    }
}

// Reads at most the bytes of `destination` from the standard input, and returns whether the call succeeds.
private func readBytes(destination: [..] u8, count: *DWORD)->bool
{
    #[Swag.Trusted("The system writes no more than the bytes of the slice")]
    {
        return cast(bool, ReadFile(GetStdHandle(STD_INPUT_HANDLE), destination.buffer, cast(u32, destination.count), count, null))
    }
}

func writeOutput(message: string) fail
{
    var offset: u64
    while offset < message.count
    {
        let size    = Console.writeChunkLength(message.count - offset)
        let written = try writeBytes(message[offset until offset + size])
        if not written
        {
            fail Swag.SystemError{"Cannot write MCP output"}
        }

        offset += written
    }
}

// Writes the start of `bytes` to the standard output, and gives the count of bytes written.
private func writeBytes(bytes: [..] const u8)->u32 fail
{
    var written: DWORD
    #[Swag.Trusted("The system reads no more than the bytes of the slice")]
    {
        discard try WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), bytes.buffer, cast(u32, bytes.count), ref written, null)
    }

    return written
}
