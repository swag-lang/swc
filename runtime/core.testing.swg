#global if #command == Swag.CompilerCommand.Test
#global #[Swag.StrictSafety, Swag.NeverLocks]

namespace Swag
{
    // Test seam for the raw command-line splitter, whose name is reserved to the runtime.
    //
    // The arguments borrow 'commandLine' and the runtime table, which the next call overwrites.
    func testSplitCommandLine(commandLine: string)->[..] const string
    {
        __convertArgcArgv(commandLine.buffer)
        let count = __argc

        // The next request for the process arguments splits the real command line again.
        __argc = 0
        return Swag.makeSlice(ref __argv[0], cast(u64, count))
    }

    // Test seam for the Windows argument rules, whose names are reserved to the runtime.
    func testWindowsArgumentStorage(commandLine: string)->u64 => __windowsArgumentStorage(commandLine)
    func testSplitWindowsCommandLine(commandLine: string, storage: *void)->[..] const string => __splitWindowsCommandLine(commandLine, storage)
}
