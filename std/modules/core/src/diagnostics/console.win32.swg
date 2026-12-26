#global if WINDOWS
#global namespace Console
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

private const ColorToWin: [Color] u16 = #run {
    using Color
    var result: [Color] u16
    result[Black]       = 0
    result[White]       = FOREGROUND_RED | FOREGROUND_GREEN | FOREGROUND_BLUE | FOREGROUND_INTENSITY
    result[Gray]        = FOREGROUND_RED | FOREGROUND_GREEN | FOREGROUND_BLUE
    result[Red]         = FOREGROUND_RED | FOREGROUND_INTENSITY
    result[Green]       = FOREGROUND_GREEN | FOREGROUND_INTENSITY
    result[Blue]        = FOREGROUND_BLUE | FOREGROUND_INTENSITY
    result[Cyan]        = FOREGROUND_BLUE | FOREGROUND_GREEN | FOREGROUND_INTENSITY
    result[Magenta]     = FOREGROUND_BLUE | FOREGROUND_RED | FOREGROUND_INTENSITY
    result[Yellow]      = FOREGROUND_RED | FOREGROUND_GREEN | FOREGROUND_INTENSITY
    result[DarkRed]     = FOREGROUND_RED
    result[DarkGreen]   = FOREGROUND_GREEN
    result[DarkBlue]    = FOREGROUND_BLUE
    result[DarkCyan]    = FOREGROUND_BLUE | FOREGROUND_GREEN
    result[DarkMagenta] = FOREGROUND_BLUE | FOREGROUND_RED
    result[DarkYellow]  = FOREGROUND_RED | FOREGROUND_GREEN
    return result
}

var g_StdOutputHandle:   HANDLE
var g_StdOutputInitAttr: u16
var g_StdOutputCurAttr:  Swag.AtomicValue!{u32}
var g_AttachedConsole:   bool

#init
{
    g_AttachedConsole = true
    catch AttachConsole(ATTACH_PARENT_PROCESS) { g_AttachedConsole = false }

    var csbi: CONSOLE_SCREEN_BUFFER_INFO
    #[Swag.Trusted("The first call takes one number, and the second one writes one description")]
    {
        g_StdOutputHandle = GetStdHandle(STD_OUTPUT_HANDLE)
        catch GetConsoleScreenBufferInfo(g_StdOutputHandle, ref csbi)
    }

    g_StdOutputInitAttr = csbi.wAttributes
    g_StdOutputCurAttr.store(g_StdOutputInitAttr)
}

#drop
{
    resetColor()

    // A program that runs inside another one, as the compiler runs a test in memory, must not take away the console
    // that it did not attach.
    if g_AttachedConsole
    {
        catch FreeConsole()
    }
}

// Sets the foreground color of later console output.
public func setTextColor(color: Color)
{
    changeAttributes(BACKGROUND_MASK, ColorToWin[color])
}

// Sets the background color of later console output.
public func setBackColor(color: Color)
{
    changeAttributes(FOREGROUND_MASK, cast(u16, ColorToWin[color] << 4))
}

// Restores the console colors the process started with.
public func resetColor()
{
    setAttributes(g_StdOutputInitAttr)
}

// Keeps the current attributes of `mask`, gives the others the value of `bits`, and shows the result.
private func changeAttributes(mask, bits: u16)
{
    var former = g_StdOutputCurAttr.load()
    for
    {
        let attributes = (former & mask) | bits
        let seen       = g_StdOutputCurAttr.compareExchange(former, attributes)
        if seen == former
        {
            setAttributes(cast(u16, attributes))
            return
        }

        former = seen
    }
}

private func setAttributes(attributes: u16)
{
    #[Swag.Trusted("The call takes the handle of the standard output and one number")]
    {
        catch SetConsoleTextAttribute(g_StdOutputHandle, attributes)
    }
}

// Writes the start of `bytes` to the standard output, and gives the count of bytes written, or zero on failure.
private func writeBytes(bytes: [..] const u8)->u32
{
    var written: DWORD
    #[Swag.Trusted("The system reads no more than the bytes of the slice")]
    {
        let succeeded = catch WriteFile(g_StdOutputHandle, bytes.buffer, cast(u32, bytes.count), ref written, null) { return 0 }
        return succeeded ? written : 0
    }
}

// Reads at most the bytes of `destination` from the standard input, and returns whether the read succeeds.
private func readBytes(destination: [..] u8, count: *DWORD)->bool
{
    #[Swag.Trusted("The system writes no more than the bytes of the slice")]
    {
        return cast(bool, ReadFile(GetStdHandle(STD_INPUT_HANDLE), destination.buffer, cast(u32, destination.count), count, null))
    }
}

internal func writeNative(message: string)
{
    var offset = 0_u64
    while offset < message.count
    {
        let length  = writeChunkLength(message.count - offset)
        let written = writeBytes(message[offset until offset + length])
        if not written
        {
            return
        }

        offset += written
    }
}

internal func writeChunkLength(remaining: u64)->u32
    => cast(u32, Swag.min(remaining, cast(u64, Swag.U32.Max)))

// Waits for the user to enter a line on standard input and returns it, line ending included.
public func prompt()->String
{
    const BufSize = 1024_u32

    var result: #returntype
    var buffer: [BufSize] u8
    var dwRead: DWORD

    for
    {
        if not readBytes(buffer, ref dwRead)
        {
            break
        }

        result.append(cast(string, buffer[until dwRead]))
        if dwRead < BufSize
        {
            break
        }

        if buffer[BufSize - 1] == '\n'
        {
            break
        }
    }

    return result
}
