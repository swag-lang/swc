#global private

using Swag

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
    var allocator: Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()

    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Context
    context.allocator        = Swag.makeInterface(ref allocator, #typeof(allocator), IAllocator)
    context.defaultAllocator = context.allocator
    context.runtimeFlags     = previous.runtimeFlags
    context.errorAllocator.setCapacity(256, context.allocator)
    defer context.errorAllocator.release()
    Swag.setContext(context)

    let baseline = allocator.stats().countAlloc
    for _ in 32
    {
        catch failStoredScalar()
    }
    let after32 = allocator.stats().countAlloc
    for _ in 32
    {
        catch failStoredScalar()
    }
    let after64 = allocator.stats().countAlloc
    context.errorAllocator.release()
    let afterRelease = allocator.stats().countAlloc
    Swag.setContext(previous)

    Swag.require(after32 == baseline)
    Swag.require(after64 == baseline)
    Swag.require(afterRelease == baseline)
}

// Releasing a context's bump buffer and spill blocks preserves both captured messages;
// their last lexical owners reclaim the detached storage.
#test
{
    var allocator: Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()

    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Context
    context.allocator        = Swag.makeInterface(ref allocator, #typeof(allocator), IAllocator)
    context.defaultAllocator = context.allocator
    context.runtimeFlags     = previous.runtimeFlags
    context.errorAllocator.setCapacity(16, context.allocator)
    defer context.errorAllocator.release()
    Swag.setContext(context)

    let baseline = allocator.stats().countAlloc
    var shortValid, longValid: bool
    scope
    {
        var shortErrorOutcome: Swag.Error
        catch failStoredText("short") into shortErrorOutcome
        let shortError = shortErrorOutcome.value()
        var longErrorOutcome: Swag.Error
        catch failStoredText("a long retained message stored beyond the small bump buffer") into longErrorOutcome
        let longError = longErrorOutcome.value()
        context.errorAllocator.release()
        if shortError is BaseError as error
        {
            shortValid = error.message == "short"
        }
        if longError is BaseError as error
        {
            longValid = error.message == "a long retained message stored beyond the small bump buffer"
        }
    }
    let afterOwners = allocator.stats().countAlloc
    Swag.setContext(previous)

    Swag.require(shortValid and longValid)
    Swag.require(afterOwners == baseline)
}

// Each dismissed handled operation releases its message arena, without a manual release
// between failures. Small capacity exercises tracked spill blocks as well as the bump block.
#test
{
    var allocator: Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Context
    context.allocator        = Swag.makeInterface(ref allocator, #typeof(allocator), IAllocator)
    context.defaultAllocator = context.allocator
    context.runtimeFlags     = previous.runtimeFlags
    context.errorAllocator.setCapacity(32, context.allocator)
    defer context.errorAllocator.release()
    Swag.setContext(context)

    let baseline = allocator.stats().countAlloc
    for _ in 32
    {
        catch failStoredText("a copied failure message larger than the configured error buffer")
    }
    let after32 = allocator.stats().countAlloc
    for _ in 32
    {
        catch failStoredText("a copied failure message larger than the configured error buffer")
    }
    let after64 = allocator.stats().countAlloc
    Swag.setContext(previous)
    Swag.require(after32 == baseline and after64 == baseline)
}

// Successful catch/expect operands can return copied plain views. An unrelated failure
// neither consumes those views nor a pending copy made before entering any operand.
#test
{
    var allocator: Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Context
    context.allocator        = Swag.makeInterface(ref allocator, #typeof(allocator), IAllocator)
    context.defaultAllocator = context.allocator
    context.runtimeFlags     = previous.runtimeFlags
    context.errorAllocator.setCapacity(32, context.allocator)
    defer context.errorAllocator.release()
    Swag.setContext(context)

    let baseline = allocator.stats().countAlloc
    let pending  = copyStoredText("pending parent text")
    let expected = expect returnStoredText("returned by successful expect")
    let caught   = catch returnStoredText("returned by successful catch") orelse null
    catch failStoredText("an unrelated handled message")
    let valid = pending == "pending parent text" and expected == "returned by successful expect" and
                caught == "returned by successful catch"
    context.errorAllocator.release()
    let afterRelease = allocator.stats().countAlloc
    Swag.setContext(previous)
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
    var allocator: Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Context
    context.allocator        = Swag.makeInterface(ref allocator, #typeof(allocator), IAllocator)
    context.defaultAllocator = context.allocator
    context.runtimeFlags     = previous.runtimeFlags
    context.errorAllocator.setCapacity(16, context.allocator)
    defer context.errorAllocator.release()
    Swag.setContext(context)

    // Both scenarios nest deeper than the levels a context holds itself. The error stack block
    // they add belongs to the context until its error storage is released, so it is acquired
    // before the baseline.
    catch failNestedStoredText()
    catch failStoredTextWithCleanup()

    let baseline = allocator.stats().countAlloc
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
    let afterPair = allocator.stats().countAlloc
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
    let afterCleanup = allocator.stats().countAlloc
    context.releaseErrorStorage()
    Swag.setContext(previous)
    Swag.require(pairValid and cleanupValid)
    Swag.require(storedTextCleanupCount == 1)
    Swag.require(afterPair == baseline and afterCleanup == baseline)
}

// Many successful returns retain plain views until their surrounding context releases them.
// Teardown must not consume stack depth proportional to that success history.
#test
{
    var allocator: Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Context
    context.allocator        = Swag.makeInterface(ref allocator, #typeof(allocator), IAllocator)
    context.defaultAllocator = context.allocator
    context.runtimeFlags     = previous.runtimeFlags
    context.errorAllocator.setCapacity(32, context.allocator)
    defer context.errorAllocator.release()
    Swag.setContext(context)

    let baseline = allocator.stats().countAlloc
    var last: maybe string = ""
    for _ in 16384
    {
        last = expect returnStoredText("a successful copied message")
    }
    let valid = last == "a successful copied message"
    context.errorAllocator.release()
    let afterRelease = allocator.stats().countAlloc
    Swag.setContext(previous)
    Swag.require(valid)
    Swag.require(afterRelease == baseline)
}

// The parallel failure publication and receiver copies keep the message after the worker
// capture and transport owner have gone. The ordinary context can release independently.
#test
{
    var allocator: Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Context
    context.allocator        = Swag.makeInterface(ref allocator, #typeof(allocator), IAllocator)
    context.defaultAllocator = context.allocator
    context.runtimeFlags     = previous.runtimeFlags
    context.errorAllocator.setCapacity(16, context.allocator)
    defer context.errorAllocator.release()
    Swag.setContext(context)

    let baseline = allocator.stats().countAlloc
    var valid: bool
    scope
    {
        var transportedOutcome: Swag.Error
        catch parallel for || 1
        {
            try failStoredText("the copied parallel error retains its message")
        } into transportedOutcome
        let transported = transportedOutcome.value()
        context.errorAllocator.release()
        if transported is BaseError as error
        {
            valid = error.message == "the copied parallel error retains its message"
        }
    }
    let afterOwner = allocator.stats().countAlloc
    Swag.setContext(previous)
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
