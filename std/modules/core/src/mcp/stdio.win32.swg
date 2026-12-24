#global if WINDOWS
#global namespace Mcp

using Win32

func readInput(buffer: [..] u8, polling: bool)->s32 fail
{
    let input = GetStdHandle(STD_INPUT_HANDLE)
    var limit = cast(DWORD, buffer.count)
    if polling
    {
        var available: DWORD
        if not PeekNamedPipe(input, null, 0, null, ref available, null)
        {
            let error = GetLastError()
            if error == ERROR_BROKEN_PIPE or error == ERROR_NO_DATA
            {
                return -1
            }

            fail Swag.SystemError{"Cannot poll MCP input", errorID: error}
        }

        if not available
        {
            return 0
        }

        limit = Math.min(limit, available)
    }

    var read: DWORD
    if not ReadFile(input, buffer.buffer, limit, ref read, null)
    {
        let error = GetLastError()
        if error == ERROR_BROKEN_PIPE or error == ERROR_NO_DATA
        {
            return -1
        }

        fail Swag.SystemError{"Cannot read MCP input", errorID: error}
    }

    return read == 0 ? -1 : cast(s32, read)
}

func writeOutput(message: string) fail
{
    let output = GetStdHandle(STD_OUTPUT_HANDLE)
    var offset: u64
    while offset < message.count
    {
        let size = Console.writeChunkLength(message.count - offset)
        var written: DWORD
        discard try WriteFile(output, message.buffer + offset, size, ref written, null)
        if not written
        {
            fail Swag.SystemError{"Cannot write MCP output"}
        }

        offset += written
    }
}
