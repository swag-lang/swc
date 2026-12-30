#global private

using Swag

#static if #os == Swag.TargetOs.Windows
{
    const InvalidEventError = 6
}
else
{
    const InvalidEventError = 22
}

var eventStatusPanicCount:     u32
var eventStatusBorrowLive:     bool
var eventStatusObservedBorrow: bool

func observeEventStatusPanic(_: maybe string, _: SourceCodeLocation)
{
    eventStatusPanicCount     += 1
    eventStatusObservedBorrow = eventStatusObservedBorrow or eventStatusBorrowLive
}

// A genuine invalid-handle failure stays inert until the caller explicitly reports it.
// Error code zero still represents failure; catching a status releases its error storage.
#[Swag.Safety(.Expect, true)]
#test
{
    var allocator: Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Context
    let allocatorInterface = Swag.makeInterface(ref allocator, #typeof(allocator), IAllocator)
    context.allocator        = allocatorInterface
    context.defaultAllocator = allocatorInterface
    context.errorAllocator.setCapacity(32, allocatorInterface)
    context.runtimeFlags = previous.runtimeFlags
    context.panic        = ref observeEventStatusPanic
    Swag.setContext(context)
    defer context.releaseErrorStorage()

    eventStatusPanicCount     = 0
    eventStatusBorrowLive     = true
    eventStatusObservedBorrow = false
    let baseline          = allocator.stats().countAlloc
    var event: Sync.Event
    let signal            = event.signalStatus()
    let reset             = event.resetStatus()
    let wait              = event.waitStatus()
    let beforeReport      = allocator.stats().countAlloc
    let hooksBeforeReport = eventStatusPanicCount
    eventStatusBorrowLive = false

    var validCodes = true
    scope
    {
        var errorOutcome: Swag.Error
        catch signal.raise() into errorOutcome
        let error = errorOutcome.value()
        if error is SystemError as value
        {
            validCodes = validCodes and value.errorID == InvalidEventError
        }
        else
        {
            validCodes = false
        }
    }

    let afterSignalCatch = allocator.stats().countAlloc

    scope
    {
        var errorOutcome: Swag.Error
        catch reset.raise() into errorOutcome
        let error = errorOutcome.value()
        if error is SystemError as value
        {
            validCodes = validCodes and value.errorID == InvalidEventError
        }
        else
        {
            validCodes = false
        }
    }

    let afterResetCatch = allocator.stats().countAlloc

    scope
    {
        var errorOutcome: Swag.Error
        catch wait.raise() into errorOutcome
        let error = errorOutcome.value()
        if error is SystemError as value
        {
            validCodes = validCodes and value.errorID == InvalidEventError
        }
        else
        {
            validCodes = false
        }
    }

    let afterWaitCatch = allocator.stats().countAlloc

    scope
    {
        let noDetail = Sync.EventStatus{succeeded: false, errorCode: 0}
        var errorOutcome: Swag.Error
        catch noDetail.raise() into errorOutcome
        let error = errorOutcome.value()
        if error is SystemError as value
        {
            validCodes = validCodes and value.errorID == 0 and value.message != null
        }
        else
        {
            validCodes = false
        }
    }

    let afterNoDetailCatch = allocator.stats().countAlloc

    context.panic = previous.panic

    Swag.require(not signal.isSuccess() and not reset.isSuccess() and not wait.isSuccess())
    Swag.require(beforeReport == baseline and hooksBeforeReport == 0)
    Swag.require(validCodes, "event status must preserve the native failure codes")
    Swag.require(afterSignalCatch == baseline and
                 afterResetCatch == baseline and
                 afterWaitCatch == baseline and
                 afterNoDetailCatch == baseline,
                 "caught event failures must release their storage")
    Swag.require(eventStatusPanicCount == 0 and not eventStatusObservedBorrow)
}
