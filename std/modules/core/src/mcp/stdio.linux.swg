#global if #os == Swag.TargetOs.Linux
#global namespace Mcp
#global #[Swag.StrictSafety]

func readInput(buffer: [..] u8, polling: bool)->s32 fail
{
    if polling
    {
        var input = Linux.pollfd{fd: 0, events: Linux.POLLIN}
        let ready = pollOne(ref input)
        if ready == 0 or ready < 0 and Linux.errno() == Linux.EINTR
        {
            return 0
        }

        if ready < 0
        {
            fail Swag.SystemError{"Cannot poll MCP input", errorID: cast(u64, Linux.errno())}
        }
    }

    let count = try Errors.callLinux(null, readBytes(buffer))
    return count == 0 ? -1 : cast(s32, count)
}

func writeOutput(message: string) fail
{
    var offset: u64
    while offset < message.count
    {
        let count = try Errors.callLinux(null, writeBytes(message[offset to]))
        if count == 0
        {
            fail Swag.SystemError{"Cannot write MCP output"}
        }

        offset += cast(u64, count)
    }
}

// Asks what `input` has ready, without waiting.
private func pollOne(input: *Linux.pollfd)->s32
{
    #[Swag.Trusted("The system reads and writes one description")]
    {
        return Linux.poll(input, 1, 0)
    }
}

// Reads at most the bytes of `destination` from the standard input, and gives the native result.
private func readBytes(destination: [..] u8)->s64
{
    #[Swag.Trusted("The system writes no more than the bytes of the slice")]
    {
        return Linux.read(0, destination.buffer, destination.count)
    }
}

// Writes the start of `bytes` to the standard output, and gives the native result.
private func writeBytes(bytes: [..] const u8)->s64
{
    #[Swag.Trusted("The system reads no more than the bytes of the slice")]
    {
        return Linux.write(1, bytes.buffer, bytes.count)
    }
}
