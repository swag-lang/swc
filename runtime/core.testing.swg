#global if #command == Swag.CompilerCommand.Test

namespace Swag
{
    #[Swag.CallingConvention(.C)]
    alias TestThreadEntry = func(maybe *void)->u32

    // Starts a thread that the runtime does not know, as a foreign library makes one: it has no context
    // of its own until it installs one, and no pool or executor owns it.
    func testStartThread(entry: TestThreadEntry, param: *void)->*void
    {
        let thread = __hostThreadCreate(entry, param)
        Swag.require(thread != null, "the host refused a thread")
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
