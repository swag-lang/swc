#global if #command == Swag.CompilerCommand.Test
#global namespace Swag
#global #[Swag.StrictSafety, Swag.NeverLocks]

// This test seam uses the public owner across a real producer-thread teardown. Its caller
// receives only the outcome, never native handles or a shutdown of the process worker pool.
private struct ErrorTransportTestState
{
    context:        Context
    owned:          Error
    drops:          [16] AtomicValue!{u32}
    generation:     u32
    producerThread: u64
    released:       bool
}

private struct ErrorTransportTestPayload
{
    using base: BaseError
    drops:      [*] AtomicValue!{u32}
    generation: u32
}

impl ErrorTransportTestPayload
{
    mtd opPostCopy() { .generation += 1 }
    mtd opDrop() { .drops[.generation].add(1) }
}

private func copyTransportTestMessage(text: string)->string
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

private func failTransportTestMessage(message: string, drops: [*] AtomicValue!{u32}) fail
{
    fail ErrorTransportTestPayload{base: BaseError{message}, drops: drops}
}

#[Swag.CallingConvention(.C)]
private func errorTransportTestThread(param: maybe *void)->u32
{
    let state = cast(*ErrorTransportTestState, unwrap param)
    Swag.setContext(state.context)
    state.producerThread = __hostCurrentThreadId()
    scope
    {
        // Allocate outside the catch frame, so the producer's root allocator still owns a
        // lease until thread teardown. The published record must retain that same arena.
        let message = copyTransportTestMessage("the joined producer's pending copied message")
        catch failTransportTestMessage(message, state.drops.buffer) as e
        {
            if e is ErrorTransportTestPayload as value
            {
                state.generation = value.generation
                state.owned.capture(e)
            }
        }
    }

    state.context.releaseErrorStorage()
    releaseAllocatorThreadCache()
    state.released = true
    return 0
}

#[Swag.NoDoc]
public func testErrorTransportAfterThreadExit()->bool
{
    if Swag.jit()
    {
        return true
    }

    var allocator: Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    let allocatorInterface = Swag.makeInterface(ref allocator, #typeof(allocator), IAllocator)
    var context: Context
    context.allocator        = allocatorInterface
    context.defaultAllocator = allocatorInterface
    context.runtimeFlags     = previous.runtimeFlags
    context.errorAllocator.setCapacity(16, allocatorInterface)
    Swag.setContext(context)
    defer context.releaseErrorStorage()

    var state: ErrorTransportTestState
    state.context.allocator        = allocatorInterface
    state.context.defaultAllocator = allocatorInterface
    state.context.runtimeFlags     = previous.runtimeFlags
    state.context.errorAllocator.setCapacity(16, allocatorInterface)
    let baseline     = allocator.stats().countAlloc
    let callerThread = __hostCurrentThreadId()
    let thread       = __hostThreadCreate(ref errorTransportTestThread, ref state)
    if not thread
    {
        return false
    }

    __hostThreadJoin(thread)

    var valid = state.released and state.producerThread != callerThread and not state.owned.isEmpty()
    if not valid
    {
        return false
    }

    let generation = state.generation
    valid = valid and state.drops[generation].load() == 1
    var copied = state.owned
    state.owned.reset()
    valid = valid and state.drops[generation + 1].load() == 0
    scope
    {
        var errorOutcome: Swag.Error
        catch copied.raise() into errorOutcome
        let error = errorOutcome.value()
        copied.reset()
        if error is ErrorTransportTestPayload as value
        {
            valid = valid and
                    value.message == "the joined producer's pending copied message" and
                    value.generation == generation + 2
        }
        else
        {
            valid = false
        }

        valid = valid and
                state.drops[generation + 1].load() == 1 and
                state.drops[generation + 2].load() == 0
    }

    return valid and state.drops[generation + 2].load() == 1 and allocator.stats().countAlloc == baseline
}
