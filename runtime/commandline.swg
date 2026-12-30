#global #[Swag.StrictSafety, Swag.NeverLocks]

// Splitting a Windows command line into arguments, by the rules of 'CommandLineToArgvW'.
//
// The rules only look at ASCII characters, so they apply unchanged to the UTF-8 form of the line, and
// keeping them here lets every host test them.

// Capacities for the argument table and the null-terminated text that it shows.
internal func __windowsArgumentStorage(commandLine: string)->struct {argumentCount: u64, textBytes: u64}
{
    // Each argument after the program name takes a character and the space before it, except
    // the one that may touch the quote closing the program name.
    let argumentCount = commandLine.count / 2 + 2
    return {argumentCount, commandLine.count + argumentCount}
}

// Splits 'commandLine' into 'arguments' and 'text', using the capacities from '__windowsArgumentStorage'.
// The result borrows the table, and its strings borrow the null-terminated text.
// Returns an empty slice without writing when either destination is too short.
//
// The program name comes first and knows no escape: it ends at the quote closing the one it starts
// with, or at the first blank. In the arguments after it, a double quote opens or closes a run where
// blanks do not separate; two of them inside a run give one quote and close the run. Backslashes are
// literal unless a quote follows them: each pair then gives one, and an odd one makes the quote literal.
internal func __splitWindowsCommandLine(commandLine: string, arguments: [..] string, text: [..] u8)->[..] const string
    where arguments keeps text
    where result from arguments
{
    func isBlank(c: u8)->bool => c == ' ' or c == '\t'

    let storage = __windowsArgumentStorage(commandLine)
    if arguments.count < storage.argumentCount or text.count < storage.textBytes
    {
        return []
    }

    let size   = commandLine.count
    var offset = 0_u64
    var target = 0_u64
    var count  = 0_u64

    // The program name.
    let quotedName = size != 0 and commandLine[0] == '"'
    var start      = target
    if quotedName
    {
        offset = 1
    }

    while offset < size and (quotedName ? commandLine[offset] != '"' : not isBlank(commandLine[offset]))
    {
        text[target] = commandLine[offset]
        target       += 1
        offset       += 1
    }

    if quotedName and offset < size
    {
        offset += 1
    }

    for
    {
        // Close the argument just read, then look for the next one.
        arguments[count] = cast(string, text[start until target])
        text[target]     = 0
        target           += 1
        count            += 1
        while offset < size and isBlank(commandLine[offset])
        {
            offset += 1
        }

        if offset == size
        {
            break
        }

        start = target
        var inQuotes: bool
        while offset < size and (inQuotes or not isBlank(commandLine[offset]))
        {
            var backslashes = 0_u64
            while offset < size and commandLine[offset] == '\\'
            {
                backslashes += 1
                offset      += 1
            }

            let atQuote = offset < size and commandLine[offset] == '"'
            for _ in atQuote ? backslashes / 2 : backslashes
            {
                text[target] = '\\'
                target       += 1
            }

            if not atQuote
            {
                // The character ending a run of backslashes may be a blank that ends the argument.
                if not backslashes
                {
                    text[target] = commandLine[offset]
                    target       += 1
                    offset       += 1
                }

                continue
            }

            offset += 1
            if backslashes % 2
            {
                text[target] = '"'
                target       += 1
                continue
            }

            if inQuotes and offset < size and commandLine[offset] == '"'
            {
                text[target] = '"'
                target       += 1
                offset       += 1
            }

            inQuotes = not inQuotes
        }
    }

    return arguments[until count]
}

// Splits a legacy command line at spaces, keeping a double-quoted run as one argument.
// A zero byte ends the line. The written arguments borrow the source bytes and fill at most
// the table's capacity. The returned slice is the part of the table that was filled.
internal func __splitLegacyCommandLine(commandLine: string, arguments: [..] string)->[..] const string
    where arguments keeps commandLine
    where result from arguments
{
    let size   = commandLine.count
    var offset = 0_u64
    var count  = 0_u64
    while count < arguments.count
    {
        while offset < size and commandLine[offset] == ' '
        {
            offset += 1
        }

        if offset == size or not commandLine[offset]
        {
            break
        }

        let quoted = commandLine[offset] == '"'
        if quoted
        {
            offset += 1
        }

        let start      = offset
        let terminator = quoted ? '"' : ' '
        while offset < size and commandLine[offset] and commandLine[offset] != terminator
        {
            offset += 1
        }

        arguments[count] = commandLine[start until offset]
        count += 1
        if quoted and offset < size and commandLine[offset] == '"'
        {
            offset += 1
        }
    }

    return arguments[until count]
}
