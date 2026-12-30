#global if #command == Swag.CompilerCommand.Test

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

    #[Swag.CallingConvention(.C)]
    alias TestThreadEntry = func(maybe *void)->u32

    // Starts a thread that the runtime does not know, as a foreign library makes one: it has no context
    // of its own until it installs one, and no pool or executor owns it.
    func testStartThread(entry: TestThreadEntry, param: *void)->*void
    {
        let thread = __hostThreadCreate(entry, param)
        Swag.assert(thread != null, "the host refused a thread")
        return thread
    }

    // Waits for the end of a thread, then releases its handle.
    func testJoinThread(thread: *void)
    {
        __hostThreadJoin(thread)
    }

    // Runs `entry` on a thread of its own, up to its end.
    func testRunThread(entry: TestThreadEntry, param: *void)
    {
        testJoinThread(testStartThread(entry, param))
    }

    // Suspends the calling thread, which runs no ready work meanwhile.
    func testSleep(milliseconds: u32)
    {
        __hostThreadSleep(milliseconds)
    }

    // Gives the rest of the time slice of the calling thread to another one.
    func testYield()
    {
        __hostThreadYield()
    }
}
