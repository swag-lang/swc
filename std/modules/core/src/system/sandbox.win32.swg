#global if WINDOWS
#global namespace Env
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

// Returns whether the process command line carries the run argument `name`, with the value after its '=' when there is one.
//
// Read straight from the operating system rather than through 'Swag.args()'. The sandbox is armed
// from a module init hook so it precedes every '#init', '#premain' and '#main' in the program,
// and the runtime has not populated its argument vector that early.
internal func findRunArgument(name: string)->struct { found: bool, value: String }
{
    // Runtime arguments are already present in a JIT run. Windows native startup still
    // needs the command-line fallback below before its argument vector is populated.
    // The command line of a process that the compiler runs is the one of the compiler, and a build that reads it at
    // compile time cannot be kept.
    var result = findRunArgumentIn(Swag.args(), name)
    if result.found or Swag.jit()
    {
        return result
    }

    var line = ""
    #[Swag.Trusted("The system ends the text with a zero, and keeps it until the process ends")]
    {
        let scan = GetCommandLineA()
        if scan
        {
            line = cast(string, cast(cstring, cast #unconst ([*] u8, scan)))
        }
    }

    var cursor = 0_u64
    while cursor < line.count
    {
        while cursor < line.count and line[cursor] == ' '
        {
            cursor += 1
        }

        if cursor == line.count
        {
            break
        }

        // Tokens are separated by spaces, and a quoted token may contain them.
        let quoted = line[cursor] == '"'
        if quoted
        {
            cursor += 1
        }

        let start = cursor
        while cursor < line.count and line[cursor] != (quoted ? '"' : ' ')
        {
            cursor += 1
        }

        let token = line[start until cursor]
        if cursor < line.count
        {
            cursor += 1
        }

        result = findRunArgumentIn([token], name)
        if result.found
        {
            return result
        }
    }

    return result
}

// Resolves `path` against the current directory and collapses '.' and '..'.
//
// The containment check is only sound on a canonical path: comparing raw text would accept
// 'root/../elsewhere' as being inside 'root'. The system canonicalizer is used rather than a
// hand-written one so the answer matches what the file system will actually open.
internal func absolutePath(path: string)->String
{
    var result: #returntype
    if not Path.isValidPathName(path)
    {
        return ""
    }

    const MaxLength = 32768_u32

    let winPath = Utf16.toZeroTerminated(path)

    var arr16: Array!{u16}

    // Only the returned length decides: the call does not clear the thread's last error, so a
    // stale one would send an otherwise successful resolution down the fallback path.
    var written: DWORD
    #[Swag.Trusted("'Utf16.toZeroTerminated' ended the path with a zero. The system writes at most this count of units, and the array only keeps the ones that it wrote")]
    {
        discard arr16.emplaceSlice(MaxLength)
        written = catch GetFullPathNameW(winPath.buffer, MaxLength, arr16.buffer, null) { return "" }
    }

    // A failed canonicalization must never become a literal prefix accepted by containment.
    if written == 0 or written >= MaxLength
    {
        return ""
    }

    arr16.truncate(written)
    result = Utf8.fromUtf16(arr16.toSlice())
    Path.normalize(ref result)
    return result
}
