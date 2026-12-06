#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// An error family two levels deep: the base state still sits at offset zero.
struct DeepError
{
    using base: Errors.BadParameterError     // Embedded base state.
}

// A base error embedded after unrelated state is not the leading error contract.
struct NonLeadingBaseError
{
    marker:     u64
    using base: Swag.BaseError
}

func failWithMessage() fail
{
    fail Errors.BadParameterError{"the message text"}
}

func failWithoutMessage() fail
{
    fail Errors.BadParameterError{}
}

func failWithoutBase() fail
{
    fail Errors.InvalidVersion{wantedVersion: 1, foundVersion: 2}
}

func failDeep() fail
{
    fail DeepError{Errors.BadParameterError{"the deep text"}}
}

#test
{
    var errOutcome: Swag.Error
    catch failWithMessage() into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(Errors.message(err) == "the message text")
}

#test
{
    var errOutcome: Swag.Error
    catch failWithoutMessage() into errOutcome
    let err = errOutcome.value()
    Swag.require(Errors.message(err) == "BadParameterError")
}

#test
{
    var errOutcome: Swag.Error
    catch failWithoutBase() into errOutcome
    let err = errOutcome.value()
    Swag.require(Errors.message(err) == "InvalidVersion")
}

#test
{
    var errOutcome: Swag.Error
    catch failDeep() into errOutcome
    let err = errOutcome.value()
    Swag.require(Errors.message(err) == "the deep text")
}

#test
{
    let error = NonLeadingBaseError{1, Swag.BaseError{"must not be read as the message"}}
    Swag.require(Errors.message(error) == "NonLeadingBaseError")
}

#test
{
    Swag.require(Errors.message(null) == "")
}

#test
{
    // Native callbacks can build an error message before their first 'fail' initializes storage.
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Swag.Context
    context.allocator        = previous.allocator
    context.defaultAllocator = previous.defaultAllocator
    context.runtimeFlags     = previous.runtimeFlags
    Swag.setContext(context)
    defer context.errorAllocator.release()

    Swag.require(Errors.mkString(null) == null)
    Swag.require(Errors.mkString("") == "")
    var text       = String.from("a name collision")
    let persistent = Errors.mkString(text.toString())
    text.clear()
    Swag.require(persistent == "a name collision")

    var errOutcome: Swag.Error
    catch failWithMessage() into errOutcome
    let err = errOutcome.value()
    Swag.require(Errors.message(err) == "the message text")
}

// Message copies that are never raised still belong to the context and are reclaimed there.
#test
{
    var allocator: Swag.Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()

    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Swag.Context
    context.allocator        = Swag.makeInterface(ref allocator, #typeof(allocator), Swag.IAllocator)
    context.defaultAllocator = context.allocator
    context.runtimeFlags     = previous.runtimeFlags
    context.errorAllocator.setCapacity(256, context.allocator)
    defer context.errorAllocator.release()
    Swag.setContext(context)

    let baseline = allocator.stats().countAlloc
    var copied: maybe string
    for 32
    {
        copied = Errors.mkString("dynamic error message")
    }

    let valid = copied == "dynamic error message"
    context.errorAllocator.release()
    let afterRelease = allocator.stats().countAlloc
    Swag.setContext(previous)

    Swag.require(valid)
    Swag.require(afterRelease == baseline)
}

func failCopiedMessage(text: string) fail
{
    fail Errors.BadParameterError{Errors.mkString(text)}
}

// A copied message is not consumed by an unrelated failure. A rethrow then retains it even
// when the context releases the buffer while the outer capture is still alive.
#test
{
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Swag.Context
    context.allocator        = previous.allocator
    context.defaultAllocator = previous.defaultAllocator
    context.runtimeFlags     = previous.runtimeFlags
    context.errorAllocator.setCapacity(16, unwrap context.allocator)
    defer context.errorAllocator.release()
    Swag.setContext(context)

    let pending = Errors.mkString("a pending message survives an unrelated handled failure")
    catch failWithoutBase()
    Swag.require(pending == "a pending message survives an unrelated handled failure")

    var outerOutcome: Swag.Error
    catch {
        catch failCopiedMessage("a copied message survives rethrow and allocator release") as e { fail e }
    } into outerOutcome

    let outer = outerOutcome.value()
    context.errorAllocator.release()
    Swag.require(Errors.message(outer) == "a copied message survives rethrow and allocator release")
}

// The producer's handled frame has released its message arena before parallel publication.
// Its capture and the transport copy both leave before this caller examines the final error.
#test
{
    var errorOutcome: Swag.Error
    catch parallel for || 257
    {
        try failCopiedMessage("the parallel error retains its producer's copied text")
    } into errorOutcome

    let error = errorOutcome.value()
    Swag.require(Errors.message(error) == "the parallel error retains its producer's copied text")
}

var copiedThreadMessagesValid: Swag.AtomicFlag

func consumeThreadMessages(_: *const Threading.Thread)
{
    let pending = Errors.mkString("an unraised thread message is reclaimed on exit")
    var valid   = true
    for 32
    {
        var errorOutcome: Swag.Error
        catch failCopiedMessage("a handled thread message") into errorOutcome
        let error = errorOutcome.value()
        valid = valid and Errors.message(error) == "a handled thread message"
    }

    if valid and pending == "an unraised thread message is reclaimed on exit"
    {
        discard copiedThreadMessagesValid.raise()
    }
}

// A real thread exits with an unraised copied view after handling its own errors. Its public
// lifecycle releases that root storage, while its allocator interface still belongs to us.
#test
{
    if Swag.jit()
    {
        return
    }

    var allocator: Swag.Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Swag.Context
    context.allocator        = Swag.makeInterface(ref allocator, #typeof(allocator), Swag.IAllocator)
    context.defaultAllocator = context.allocator
    context.runtimeFlags     = previous.runtimeFlags
    Swag.setContext(context)
    defer context.errorAllocator.release()

    let baseline = allocator.stats().countAlloc
    copiedThreadMessagesValid.reset()
    scope
    {
        var thread: Threading.Thread
        expect thread.init(ref consumeThreadMessages)
        expect thread.start()
        thread.wait()
    }

    let afterThread = allocator.stats().countAlloc
    Swag.setContext(previous)
    Swag.require(copiedThreadMessagesValid.isRaised())
    Swag.require(afterThread == baseline)
}

struct OwnedThreadError
{
    error: Swag.Error
}

func publishOwnedThreadError(thread: *const Threading.Thread)
{
    let state = cast(*OwnedThreadError, unwrap thread.userParam)

    // The text is allocated in the producer's root storage, before its catch frame begins.
    let message = Errors.mkString("the public error owner retains text beyond producer exit")
    catch {
        fail Errors.BadParameterError{message}
    } as e
    {
        state.error.capture(e)
    }
}

// Public ownership crosses an actual joined thread and preserves arbitrary dynamic types.
// Resetting each transport copy leaves the final lexical capture alive until its own exit.
#test
{
    if Swag.jit()
    {
        return
    }

    var allocator: Swag.Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Swag.Context
    context.allocator        = Swag.makeInterface(ref allocator, #typeof(allocator), Swag.IAllocator)
    context.defaultAllocator = context.allocator
    context.runtimeFlags     = previous.runtimeFlags
    Swag.setContext(context)
    defer context.releaseErrorStorage()

    let baseline = allocator.stats().countAlloc
    var state: OwnedThreadError
    scope
    {
        var thread: Threading.Thread
        expect thread.init(ref publishOwnedThreadError, ref state)
        expect thread.start()
        thread.wait()
    }

    var copied = state.error
    state.error.reset()
    var valid: bool
    scope
    {
        var errorOutcome: Swag.Error
        catch copied.raise() into errorOutcome
        let error = errorOutcome.value()
        copied.reset()
        valid = (error is Errors.BadParameterError) and Errors.message(error) == "the public error owner retains text beyond producer exit"
    }

    let afterOwner = allocator.stats().countAlloc
    Swag.require(valid)
    Swag.require(afterOwner == baseline)
}
