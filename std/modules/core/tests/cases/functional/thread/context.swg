#global #[Swag.StrictSafety]
#global private

struct ContextProbe
{
    #[Swag.View]
    late parent: *Swag.Context
    isolated:    bool
}

func probeContext(thread: *const Threading.Thread)
{
    var probe: *ContextProbe
    #[Swag.Trusted("The thread was started with the address of this type, which the test keeps until it waits for the thread")]
    {
        probe = cast(*ContextProbe, unwrap thread.userParam)
    }

    let context = Swag.getContext()
    probe.isolated = context != probe.parent and
                     context.errorAllocator.block == null and
                     context.errorIndex == 0 and
                     context.curError == null and
                     context.hasError == 0
}

// Creating a worker inside a fallible call must not inherit its live error stack or storage.
func checkThreadContext() fail
{
    var thread: Threading.Thread
    let probe = Memory.new!{ContextProbe}()
    defer Memory.delete(probe)
    probe.parent = Swag.getContext()
    expect thread.init(ref probeContext, probe)
    expect thread.start()
    thread.wait()
    Swag.require(probe.isolated)
}

#test
{
    expect checkThreadContext()
}

struct ErrorProbe
{
    raises:  bool
    correct: bool
}

func forwardOnce(value: u64)->u64 fail
{
    if value == 0
    {
        fail Errors.SyntaxError{}
    }

    return value - 1
}

func forwardTwice(value: u64)->u64 fail => try forwardOnce(try forwardOnce(value))

func probeErrors(thread: *const Threading.Thread)
{
    var probe: *ErrorProbe
    #[Swag.Trusted("The thread was started with the address of this type, which the test keeps until it waits for the thread")]
    {
        probe = cast(*ErrorProbe, unwrap thread.userParam)
    }

    var correct = true
    for i in 20_000_u64
    {
        let expected = probe.raises ? Swag.U64.Max : i
        let input    = probe.raises ? 1 : i + 2
        correct = correct and (catch forwardTwice(input) orelse Swag.U64.Max) == expected
    }

    probe.correct = correct
}

// The error a 'try' tests belongs to its own thread: workers that fail on every call run beside
// workers whose forwarded calls never fail, and neither sees the other's state.
#test
{
    var probes:  [4] ErrorProbe
    var threads: [4] Threading.Thread
    for i in 4
    {
        probes[i].raises = i % 2 == 0
        expect threads[i].init(ref probeErrors, ref probes[i])
    }

    for i in 4
    {
        expect threads[i].start()
    }

    for i in 4
    {
        threads[i].wait()
        Swag.require(probes[i].correct)
    }
}

// A 'try' tests the context installed now: an error left pending in another context does not
// reach it, and one raised in an installed context stays there once the previous returns.
#test
{
    let previous = Swag.getContext()
    defer
    {
        #[Swag.Trusted("The previous context is the one of the thread, which lasts as long as the thread")]
        {
            Swag.setContext(previous)
        }
    }

    var context: Swag.Context
    context.allocator        = previous.allocator
    context.defaultAllocator = previous.defaultAllocator
    context.runtimeFlags     = previous.runtimeFlags
    defer context.releaseErrorStorage()

    #[Swag.Trusted("The context is a local of this test, and the defer above restores the previous one before it goes away")]
    {
        Swag.setContext(context)
    }

    Swag.require((catch forwardTwice(1) orelse 7) == 7)
    Swag.require((catch forwardTwice(5) orelse 7) == 3)
    #[Swag.Trusted("The previous context is the one of the thread, which lasts as long as the thread")]
    {
        Swag.setContext(previous)
    }

    context.hasError = 1
    Swag.require(assume forwardTwice(9) == 7)
    context.hasError = 0
}

func probeAllocator(thread: *const Threading.Thread)
{
    let context = Swag.getContext()
    #[Swag.Trusted("The thread was started with the address of this type, which the test keeps until it waits for the thread")]
    {
        deref cast(*bool, unwrap thread.userParam) = context.allocator == context.defaultAllocator
    }
}

// A thread can last longer than the block that starts it, so that it does not take the allocator of this block.
#test
{
    var isRight: bool
    var thread:  Threading.Thread
    #[Swag.Trusted("The temporary allocator belongs to the thread and outlives the block")]
    {
        Memory.withTemporaryAllocator()
        {
            expect thread.init(ref probeAllocator, ref isRight)
            expect thread.start()
        }
    }

    Memory.releaseTemporaryAllocations()
    thread.wait()
    Swag.require(isRight)
}
