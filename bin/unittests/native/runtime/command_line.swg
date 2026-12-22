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
