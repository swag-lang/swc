#global private

func requireArguments(commandLine: string, expected: [..] const string)
{
    let found = Swag.testSplitCommandLine(commandLine)
    Swag.require(found.count == expected.count)
    for argument, index in found
    {
        Swag.require(argument == expected[index])
    }
}

#test
{
    requireArguments("", [])
    requireArguments("   ", [])
    requireArguments("program", ["program"])
    requireArguments("  program  one   two ", ["program", "one", "two"])
    requireArguments("\"C:\\Program Files\\app.exe\" -x \"a b\"", ["C:\\Program Files\\app.exe", "-x", "a b"])

    // An unterminated quote runs to the end of the line, and an empty one is an empty argument.
    requireArguments("run \"a b", ["run", "a b"])
    requireArguments("run \"\" end", ["run", "", "end"])
}

// The arguments land in a buffer of exactly the size the runtime asks for, between guard bytes.
func requireWindowsArguments(commandLine: string, expected: [..] const string)
{
    const Guard = 0xA5_u8
    var buffer: [1024] u64
    let bytes = cast([*] u8, ref buffer)
    Swag.memset(bytes, Guard, #sizeof(buffer))

    let storage = Swag.testWindowsArgumentStorage(commandLine)
    Swag.require(storage < #sizeof(buffer) - 8)
    let found = Swag.testSplitWindowsCommandLine(commandLine, cast(*void, bytes + 8))
    Swag.require(found.count == expected.count)
    for argument, index in found
    {
        Swag.require(argument == expected[index])
        Swag.require(argument.buffer[argument.count] == 0)
    }

    Swag.require(bytes[7] == Guard and bytes[8 + storage] == Guard)
}

#test
{
    // The program name: no escape, no doubled quote, and it is there even when the line is blank.
    requireWindowsArguments("", [""])
    requireWindowsArguments("program", ["program"])
    requireWindowsArguments("  one", ["", "one"])
    requireWindowsArguments("\"C:\\Program Files\\\" -x", ["C:\\Program Files\\", "-x"])
    requireWindowsArguments("C:\\a\"b c", ["C:\\a\"b", "c"])
    requireWindowsArguments("\"a b\"c d", ["a b", "c", "d"])
    requireWindowsArguments("\"a b", ["a b"])

    // Blanks separate outside quotes only, and an empty pair of quotes is an empty argument.
    requireWindowsArguments("p one \t two\t", ["p", "one", "two"])
    requireWindowsArguments("p \"a b\" \"\" c\"d e\"f", ["p", "a b", "", "cd ef"])
    requireWindowsArguments("p \"open end ", ["p", "open end "])
    requireWindowsArguments("p café \"é è\"", ["p", "café", "é è"])

    // Backslashes matter only in front of a quote.
    requireWindowsArguments("p a\\\\b c\\ \\", ["p", "a\\\\b", "c\\", "\\"])
    requireWindowsArguments("p \\\"a \\\\\"b c\" d", ["p", "\"a", "\\b c", "d"])
    requireWindowsArguments("p \"tail\\\\\" \"in\\\"side x\"", ["p", "tail\\", "in\"side x"])

    // A doubled quote inside a run is a quote, and it closes the run.
    requireWindowsArguments("p \"a\"\"b c\"", ["p", "a\"b", "c"])
    requireWindowsArguments("p \"\"\" \"\"\"\" x", ["p", "\"", "\" x"])
    requireWindowsArguments("p a\"\"b", ["p", "ab"])

    // One character per argument is what fills the table.
    requireWindowsArguments("\"\"a b c d e f g h", ["", "a", "b", "c", "d", "e", "f", "g", "h"])
}
