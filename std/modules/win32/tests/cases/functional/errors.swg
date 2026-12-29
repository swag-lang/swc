#global if #os == Swag.TargetOs.Windows
#global private
#global #[Swag.StrictSafety]

using Swag

// A checked native sentinel remains a failure even when GetLastError supplies no detail.
#test
{
    var missingCodeOutcome: Swag.Error
    catch failWinError(0) into missingCodeOutcome
    let missingCode = missingCodeOutcome.value()
    Swag.require((missingCode is SystemError))
    let missing = assume cast (*SystemError, missingCode)
    Swag.require(missing.errorID == 0)
    Swag.require(missing.message == "the Windows operation failed without an error code")

    const InvalidHandleError = 6_u32
    var invalidHandleOutcome: Swag.Error
    catch failWinError(InvalidHandleError) into invalidHandleOutcome
    let invalidHandle = invalidHandleOutcome.value()
    Swag.require((invalidHandle is SystemError))
    let invalid = assume cast (*SystemError, invalidHandle)
    Swag.require(invalid.errorID == InvalidHandleError)
    Swag.require(invalid.message != null and invalid.message.count != 0)
}

// Native formatted messages use tracked storage, including spills, which a `catch` gives back. A captured
// error keeps its message when the originating context releases that storage.
#[Swag.Trusted("The context shows the allocator of the test, and the previous one comes back before the allocator ends")]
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

    const InvalidHandleError = 6_u32
    let baseline      = allocator.stats().countAlloc
    var messagesValid = true
    for _ in 32
    {
        var errorOutcome: Swag.Error
        catch failWinError(InvalidHandleError) into errorOutcome
        let error = errorOutcome.value()
        if error is SystemError as value
        {
            messagesValid = messagesValid and value.message != null and value.message.count != 0
        }
        else
        {
            messagesValid = false
        }
    }

    let afterHandled = allocator.stats().countAlloc
    context.errorAllocator.release()
    let afterRepeated = allocator.stats().countAlloc

    context.errorAllocator.setCapacity(16, context.allocator)
    var retainedValid: bool
    scope
    {
        var retainedOutcome: Swag.Error
        catch failWinError(InvalidHandleError) into retainedOutcome
        let retained = retainedOutcome.value()
        context.errorAllocator.release()
        if retained is SystemError as value
        {
            retainedValid = value.message != null and value.message.count != 0
        }
    }

    let afterOwner = allocator.stats().countAlloc
    Swag.setContext(previous)

    Swag.require(messagesValid and retainedValid)
    Swag.require(afterHandled == baseline)
    Swag.require(afterRepeated == baseline)
    Swag.require(afterOwner == baseline)
}
