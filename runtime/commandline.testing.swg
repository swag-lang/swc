#global if #command == Swag.CompilerCommand.Test
#global #[Swag.StrictSafety, Swag.NeverLocks]
#global namespace Swag

func testSplitCommandLine(commandLine: string, arguments: [..] string)->[..] const string
    where arguments keeps commandLine
    where result from arguments
{
    return __splitLegacyCommandLine(commandLine, arguments)
}

func testWindowsArgumentStorage(commandLine: string)->struct {argumentCount: u64, textBytes: u64}
{
    let storage = __windowsArgumentStorage(commandLine)
    return {storage.argumentCount, storage.textBytes}
}

func testSplitWindowsCommandLine(commandLine: string, arguments: [..] string, text: [..] u8)->[..] const string
    where arguments keeps text
    where result from arguments
{
    return __splitWindowsCommandLine(commandLine, arguments, text)
}
