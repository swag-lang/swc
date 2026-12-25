#global if WINDOWS
#global namespace Console

using Win32

var g_ColorToWin: [Color] u16

#[Swag.Compiler]
func colorToWin()
{
    using Color
    g_ColorToWin[Black]       = 0
    g_ColorToWin[White]       = FOREGROUND_RED | FOREGROUND_GREEN | FOREGROUND_BLUE | FOREGROUND_INTENSITY
    g_ColorToWin[Gray]        = FOREGROUND_RED | FOREGROUND_GREEN | FOREGROUND_BLUE
    g_ColorToWin[Red]         = FOREGROUND_RED | FOREGROUND_INTENSITY
    g_ColorToWin[Green]       = FOREGROUND_GREEN | FOREGROUND_INTENSITY
    g_ColorToWin[Blue]        = FOREGROUND_BLUE | FOREGROUND_INTENSITY
    g_ColorToWin[Cyan]        = FOREGROUND_BLUE | FOREGROUND_GREEN | FOREGROUND_INTENSITY
    g_ColorToWin[Magenta]     = FOREGROUND_BLUE | FOREGROUND_RED | FOREGROUND_INTENSITY
    g_ColorToWin[Yellow]      = FOREGROUND_RED | FOREGROUND_GREEN | FOREGROUND_INTENSITY
    g_ColorToWin[DarkRed]     = FOREGROUND_RED
    g_ColorToWin[DarkGreen]   = FOREGROUND_GREEN
    g_ColorToWin[DarkBlue]    = FOREGROUND_BLUE
    g_ColorToWin[DarkCyan]    = FOREGROUND_BLUE | FOREGROUND_GREEN
    g_ColorToWin[DarkMagenta] = FOREGROUND_BLUE | FOREGROUND_RED
    g_ColorToWin[DarkYellow]  = FOREGROUND_RED | FOREGROUND_GREEN
}

var g_StdOutputHandle:   HANDLE
var g_StdOutputInitAttr: u16
var g_StdOutputCurAttr:  u16
var g_AttachedConsole:   bool

#run
{
    colorToWin()
}

#init
{
    g_AttachedConsole = true
    catch AttachConsole(ATTACH_PARENT_PROCESS) { g_AttachedConsole = false }

    g_StdOutputHandle = GetStdHandle(STD_OUTPUT_HANDLE)

    var csbi: CONSOLE_SCREEN_BUFFER_INFO
    catch GetConsoleScreenBufferInfo(g_StdOutputHandle, ref csbi)
    g_StdOutputInitAttr = csbi.wAttributes
    g_StdOutputCurAttr  = g_StdOutputInitAttr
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
    let attributes = g_ColorToWin[color]
    g_StdOutputCurAttr &= BACKGROUND_MASK
    g_StdOutputCurAttr |= attributes
    catch SetConsoleTextAttribute(g_StdOutputHandle, g_StdOutputCurAttr)
}

// Sets the background color of later console output.
public func setBackColor(color: Color)
{
    let attributes = cast(u16, (g_ColorToWin[color] << 4))
    g_StdOutputCurAttr &= FOREGROUND_MASK
    g_StdOutputCurAttr |= attributes
    catch SetConsoleTextAttribute(g_StdOutputHandle, g_StdOutputCurAttr)
}

// Restores the console colors the process started with.
public func resetColor()
{
    catch SetConsoleTextAttribute(g_StdOutputHandle, g_StdOutputInitAttr)
}

internal func writeNative(message: string)
{
    var offset = 0_u64
    while offset < message.count
    {
        let length    = writeChunkLength(message.count - offset)
        var written: DWORD
        let succeeded = catch WriteFile(g_StdOutputHandle,
                                        message.buffer + offset,
                                        length,
                                        ref written,
                                        null)
        {
            return
        }

        if not succeeded or not written
        {
            return
        }

        offset += cast(u64, written)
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

    let h = GetStdHandle(STD_INPUT_HANDLE)
    for
    {
        if not ReadFile(h, ref buffer[0], BufSize, ref dwRead, null)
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
