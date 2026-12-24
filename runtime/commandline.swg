// Splitting a Windows command line into arguments, by the rules of 'CommandLineToArgvW'.
//
// The rules only look at ASCII characters, so they apply unchanged to the UTF-8 form of the line, and
// keeping them here lets every host test them.

// Most arguments 'commandLine' can hold: each one after the program name takes at least a character
// and the space before it, except the one that may touch the quote closing the program name.
func __maxWindowsArguments(commandLine: string)->u64 => commandLine.count / 2 + 2

// Bytes '__splitWindowsCommandLine' may write: the argument table, then the text of the arguments,
// each ended by a zero.
func __windowsArgumentStorage(commandLine: string)->u64
{
    let maxArguments = __maxWindowsArguments(commandLine)
    return maxArguments * #sizeof(string) + commandLine.count + maxArguments
}

// Splits 'commandLine' into 'storage', which the returned slice and its strings borrow.
//
// The program name comes first and knows no escape: it ends at the quote closing the one it starts
// with, or at the first blank. In the arguments after it, a double quote opens or closes a run where
// blanks do not separate; two of them inside a run give one quote and close the run. Backslashes are
// literal unless a quote follows them: each pair then gives one, and an odd one makes the quote literal.
#[Swag.Safety(.ValueBorrow, false)]
func __splitWindowsCommandLine(commandLine: string, storage: *void)->[..] const string
{
    func isBlank(c: u8)->bool => c == ' ' or c == '\t'

    let arguments = cast([*] string, storage)
    var target    = cast([*] u8, storage) + __maxWindowsArguments(commandLine) * #sizeof(string)
    let source    = commandLine.buffer
    let size      = commandLine.count
    var offset    = 0_u64
    var count     = 0_u64

    // The program name.
    let quotedName = size != 0 and source[0] == '"'
    var start      = target
    if quotedName
    {
        offset = 1
    }

    while offset < size and (quotedName ? source[offset] != '"' : not isBlank(source[offset]))
    {
        target[0] = source[offset]
        target    += 1
        offset    += 1
    }

    if quotedName and offset < size
    {
        offset += 1
    }

    while true
    {
        // Close the argument just read, then look for the next one.
        arguments[count] = Swag.makeString(start, cast(u64, target - start))
        target[0]        = 0
        target           += 1
        count            += 1
        while offset < size and isBlank(source[offset])
        {
            offset += 1
        }

        if offset == size
        {
            break
        }

        start = target
        var inQuotes: bool
        while offset < size and (inQuotes or not isBlank(source[offset]))
        {
            var backslashes = 0_u64
            while offset < size and source[offset] == '\\'
            {
                backslashes += 1
                offset      += 1
            }

            let atQuote = offset < size and source[offset] == '"'
            for atQuote ? backslashes / 2 : backslashes
            {
                target[0] = '\\'
                target    += 1
            }

            if not atQuote
            {
                // The character ending a run of backslashes may be a blank that ends the argument.
                if not backslashes
                {
                    target[0] = source[offset]
                    target    += 1
                    offset    += 1
                }

                continue
            }

            offset += 1
            if backslashes % 2
            {
                target[0] = '"'
                target    += 1
                continue
            }

            if inQuotes and offset < size and source[offset] == '"'
            {
                target[0] = '"'
                target    += 1
                offset    += 1
            }

            inQuotes = not inQuotes
        }
    }

    return Swag.makeSlice(arguments, count)
}
