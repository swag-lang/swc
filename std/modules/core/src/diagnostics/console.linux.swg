#global if #os == Swag.TargetOs.Linux
#global namespace Console
#global #[Swag.StrictSafety, Swag.NeverLocks]

private const TextColors = ["\x1b[30m", "\x1b[97m", "\x1b[37m", "\x1b[91m", "\x1b[94m", "\x1b[92m", "\x1b[96m", "\x1b[93m", "\x1b[95m", "\x1b[31m", "\x1b[34m", "\x1b[32m", "\x1b[36m", "\x1b[33m", "\x1b[35m"]
private const BackColors = ["\x1b[40m", "\x1b[107m", "\x1b[47m", "\x1b[101m", "\x1b[104m", "\x1b[102m", "\x1b[106m", "\x1b[103m", "\x1b[105m", "\x1b[41m", "\x1b[44m", "\x1b[42m", "\x1b[46m", "\x1b[43m", "\x1b[45m"]

private var g_ColorChanged: Swag.AtomicValue!{s32}

#drop
{
    if g_ColorChanged.load() != 0
    {
        resetColor()
    }
}

private func supportsColor()->bool
{
    #[Swag.Trusted("The first call takes one number. The variable ends with a zero, and is read before any other call")]
    {
        if Linux.isatty(1) != 1
        {
            return false
        }

        let term = Linux.getenv("TERM".buffer)
        if not term
        {
            return false
        }

        let kind = cast(string, cast(cstring, term))
        return kind.count != 0 and kind != "dumb"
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

// Reads at most the bytes of `destination` from the standard input, and gives the native result.
private func readBytes(destination: [..] u8)->s64
{
    #[Swag.Trusted("The system writes no more than the bytes of the slice")]
    {
        return Linux.read(0, destination.buffer, destination.count)
    }
}

internal func writeNative(message: string)
{
    var offset = 0_u64
    while offset < message.count
    {
        let count = writeBytes(message[offset to])
        if count > 0
        {
            offset += cast(u64, count)
        }
        else if count == 0 or Linux.errno() != Linux.EINTR
        {
            return
        }
    }
}

// Sets the foreground color on a terminal; redirected output receives no escape sequences.
public func setTextColor(color: Color)
{
    if supportsColor()
    {
        writeNative(TextColors[cast(u32, color)])
        g_ColorChanged.store(1)
    }
}

// Sets the background color on a terminal; redirected output receives no escape sequences.
public func setBackColor(color: Color)
{
    if supportsColor()
    {
        writeNative(BackColors[cast(u32, color)])
        g_ColorChanged.store(1)
    }
}

// Restores terminal default colors; redirected output is unchanged.
public func resetColor()
{
    if supportsColor()
    {
        writeNative("\x1b[0m")
    }

    g_ColorChanged.store(0)
}

// Reads one line of bytes from standard input, including its line ending.
//
// End of input or a read failure returns the bytes already read. Bytes after the first newline
// remain on standard input for the next call; no terminal encoding conversion is performed.
public func prompt()->String
{
    var result: #returntype
    var byte:   [1] u8
    for
    {
        let count = readBytes(byte)
        if count == 1
        {
            result += byte[0]
            if byte[0] == '\n'
            {
                return result
            }
        }
        else if count == 0 or Linux.errno() != Linux.EINTR
        {
            return result
        }
    }
}
