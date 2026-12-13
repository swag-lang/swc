#global if #os == Swag.TargetOs.Linux
#global namespace Mcp

func readInput(buffer: [..] u8, polling: bool)->s32 fail
{
    if polling
    {
        var input = Linux.pollfd{fd: 0, events: Linux.POLLIN}
        let ready = Linux.poll(ref input, 1, 0)
        if ready == 0 or ready < 0 and Linux.errno() == Linux.EINTR
        {
            return 0
        }

        if ready < 0
        {
            fail Swag.SystemError{"Cannot poll MCP input", errorID: cast(u64, Linux.errno())}
        }
    }

    for
    {
        let count = Linux.read(0, buffer.buffer, buffer.count)
        if count >= 0
        {
            return count == 0 ? -1 : cast(s32, count)
        }

        if Linux.errno() != Linux.EINTR
        {
            fail Swag.SystemError{"Cannot read MCP input", errorID: cast(u64, Linux.errno())}
        }
    }
}

func writeOutput(message: string) fail
{
    var offset: u64
    while offset < message.count
    {
        let count = Linux.write(1, message.buffer + offset, message.count - offset)
        if count > 0
        {
            offset += cast(u64, count)
        }
        else if count == 0 or Linux.errno() != Linux.EINTR
        {
            fail Swag.SystemError{"Cannot write MCP output", errorID: cast(u64, Linux.errno())}
        }
    }
}
