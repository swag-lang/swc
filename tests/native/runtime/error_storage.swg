#global private

using Swag

// Installs a context whose messages come from an allocator of its own, which counts what they keep.
internal struct ErrorStorageProbe
{
    allocator:     Allocator
    context:       Context
    late previous: *Context
}

impl ErrorStorageProbe
{
    // Installs the context, with `capacity` bytes for its messages before they take blocks of their own.
    internal mtd open(capacity: u64)
    {
        .allocator.setup()
        .allocator.configure(false, false, false, false, false)
        .previous = Swag.getContext()
        .context.allocator        = Swag.makeInterface(ref .allocator, Allocator, IAllocator)
        .context.defaultAllocator = .context.allocator
        .context.runtimeFlags     = .previous.runtimeFlags
        .context.errorAllocator.setCapacity(capacity, .context.allocator)
        Swag.setContext(ref .context)
    }

    // Puts the context of the thread back, then releases what the messages keep.
    internal mtd close()
    {
        Swag.setContext(.previous)
        .context.releaseErrorStorage()
        .allocator.release()
    }
}

func failStoredScalar() fail
{
    fail 7_s64
}

func copyStoredText(text: string)->string
{
    let context   = Swag.getContext()
    let allocator = Swag.makeInterface(ref context.errorAllocator, ScratchAllocator, IAllocator)
    var request: AllocatorRequest
    request.size = text.count
    allocator.alloc(ref request)
    let bytes = cast([*] u8, unwrap request.address)
    Swag.memcpy(bytes, text.buffer, text.count)
    return Swag.makeString(bytes, text.count)
}

func failStoredText(text: string) fail
{
    fail BaseError{copyStoredText(text)}
}

func returnStoredText(text: string)->maybe string fail
{
    return copyStoredText(text)
}

// Dismissing a scalar failure releases its payload, without waiting for context teardown.
#test
{
    var probe: ErrorStorageProbe
    probe.open(256)
    defer probe.close()

    let baseline = probe.allocator.stats().countAlloc
    for _ in 32
    {
        catch failStoredScalar()
    }
    let after32 = probe.allocator.stats().countAlloc
    for _ in 32
    {
        catch failStoredScalar()
    }
    let after64 = probe.allocator.stats().countAlloc
    probe.context.errorAllocator.release()
    let afterRelease = probe.allocator.stats().countAlloc
    Swag.setContext(probe.previous)

    Swag.require(after32 == baseline)
    Swag.require(after64 == baseline)
    Swag.require(afterRelease == baseline)
}

// Releasing a context's bump buffer and spill blocks preserves both captured messages;
// their last lexical owners reclaim the detached storage.
#test
{
    var probe: ErrorStorageProbe
    probe.open(16)
    defer probe.close()

    let baseline = probe.allocator.stats().countAlloc
    var shortValid, longValid: bool
    scope
    {
        var shortErrorOutcome: Swag.Error
        catch failStoredText("short") into shortErrorOutcome
        let shortError = shortErrorOutcome.value()
        var longErrorOutcome: Swag.Error
        catch failStoredText("a long retained message stored beyond the small bump buffer") into longErrorOutcome
        let longError = longErrorOutcome.value()
        probe.context.errorAllocator.release()
        if shortError is BaseError as error
        {
            shortValid = error.message == "short"
        }
        if longError is BaseError as error
        {
            longValid = error.message == "a long retained message stored beyond the small bump buffer"
        }
    }
    let afterOwners = probe.allocator.stats().countAlloc
    Swag.setContext(probe.previous)

    Swag.require(shortValid and longValid)
    Swag.require(afterOwners == baseline)
}

// Each dismissed handled operation releases its message arena, without a manual release
// between failures. Small capacity exercises tracked spill blocks as well as the bump block.
#test
{
    var probe: ErrorStorageProbe
    probe.open(32)
    defer probe.close()

    let baseline = probe.allocator.stats().countAlloc
    for _ in 32
    {
        catch failStoredText("a copied failure message larger than the configured error buffer")
    }
    let after32 = probe.allocator.stats().countAlloc
    for _ in 32
    {
        catch failStoredText("a copied failure message larger than the configured error buffer")
    }
    let after64 = probe.allocator.stats().countAlloc
    Swag.setContext(probe.previous)
    Swag.require(after32 == baseline and after64 == baseline)
}

// Successful catch/expect operands can return copied plain views. An unrelated failure
// neither consumes those views nor a pending copy made before entering any operand.
#test
{
    var probe: ErrorStorageProbe
    probe.open(32)
    defer probe.close()

    let baseline = probe.allocator.stats().countAlloc
    let pending  = copyStoredText("pending parent text")
    let expected = expect returnStoredText("returned by successful expect")
    let caught   = catch returnStoredText("returned by successful catch") orelse null
    catch failStoredText("an unrelated handled message")
    let valid = pending == "pending parent text" and expected == "returned by successful expect" and
                caught == "returned by successful catch"
    probe.context.errorAllocator.release()
    let afterRelease = probe.allocator.stats().countAlloc
    Swag.setContext(probe.previous)
    Swag.require(valid)
    Swag.require(afterRelease == baseline)
}

struct PairedStoredError
{
    using base: BaseError
    second:     maybe string
}

func failNestedStoredText() fail
{
    let first  = copyStoredText("before the successful child")
    let second = expect returnStoredText("returned from the successful child")
    fail PairedStoredError{base: BaseError{first}, second: second}
}

var storedTextCleanupCount: u32

func failStoredTextWithCleanup() fail
{
    defer #fail
    {
        discard copyStoredText("cleanup can also make an unraised message")
        catch failStoredText("cleanup dismisses this separate failure")
        storedTextCleanupCount += 1
    }
    try failStoredText("the original failure survives cleanup")
}

// Nested successful storage merges into the failing parent. Failure cleanup can allocate
// and dismiss errors without losing the original message or leaking any of the frame arenas.
#test
{
    var probe: ErrorStorageProbe
    probe.open(16)
    defer probe.close()

    // Both scenarios nest deeper than the levels a context holds itself. The error stack block
    // they add belongs to the context until its error storage is released, so it is acquired
    // before the baseline.
    catch failNestedStoredText()
    catch failStoredTextWithCleanup()

    let baseline = probe.allocator.stats().countAlloc
    var pairValid, cleanupValid: bool
    scope
    {
        var pairedOutcome: Swag.Error
        catch failNestedStoredText() into pairedOutcome
        let paired = pairedOutcome.value()
        if paired is PairedStoredError as error
        {
            pairValid = error.message == "before the successful child" and
                        error.second == "returned from the successful child"
        }
    }
    let afterPair = probe.allocator.stats().countAlloc
    storedTextCleanupCount = 0
    scope
    {
        var originalOutcome: Swag.Error
        catch failStoredTextWithCleanup() into originalOutcome
        let original = originalOutcome.value()
        if original is BaseError as error
        {
            cleanupValid = error.message == "the original failure survives cleanup"
        }
    }
    let afterCleanup = probe.allocator.stats().countAlloc
    probe.context.releaseErrorStorage()
    Swag.setContext(probe.previous)
    Swag.require(pairValid and cleanupValid)
    Swag.require(storedTextCleanupCount == 1)
    Swag.require(afterPair == baseline and afterCleanup == baseline)
}

// Many successful returns retain plain views until their surrounding context releases them.
// Teardown must not consume stack depth proportional to that success history.
#test
{
    var probe: ErrorStorageProbe
    probe.open(32)
    defer probe.close()

    let baseline = probe.allocator.stats().countAlloc
    var last: maybe string = ""
    for _ in 16384
    {
        last = expect returnStoredText("a successful copied message")
    }
    let valid = last == "a successful copied message"
    probe.context.errorAllocator.release()
    let afterRelease = probe.allocator.stats().countAlloc
    Swag.setContext(probe.previous)
    Swag.require(valid)
    Swag.require(afterRelease == baseline)
}

// The parallel failure publication and receiver copies keep the message after the worker
// capture and transport owner have gone. The ordinary context can release independently.
#test
{
    var probe: ErrorStorageProbe
    probe.open(16)
    defer probe.close()

    let baseline = probe.allocator.stats().countAlloc
    var valid: bool
    scope
    {
        var transportedOutcome: Swag.Error
        catch parallel for || 1
        {
            try failStoredText("the copied parallel error retains its message")
        } into transportedOutcome
        let transported = transportedOutcome.value()
        probe.context.errorAllocator.release()
        if transported is BaseError as error
        {
            valid = error.message == "the copied parallel error retains its message"
        }
    }
    let afterOwner = probe.allocator.stats().countAlloc
    Swag.setContext(probe.previous)
    Swag.require(valid)
    Swag.require(afterOwner == baseline)
}

// The bootstrap-only seam publishes on a different OS thread, releases that producer's root
// message allocator, joins it, then re-raises and drops every generation on this thread.
#test
{
    if not Swag.jit()
    {
        Swag.require(Swag.testErrorTransportAfterThreadExit())
    }
}
