#global export
#global namespace Memory

using Swag

private const AllocationPanicHintMaxBytes = 512_u64

private struct AllocationPanicBufferAllocator {}

private impl IAllocator for AllocationPanicBufferAllocator
{
    mtd impl alloc(request: *AllocatorRequest) { request.address = null }
    mtd impl realloc(request: *AllocatorRequest) { request.address = null }
    mtd impl free(_: *AllocatorRequest) {}
}

internal func appendAllocationFailure(message: *ConcatBuffer,
                                      operation: string,
                                      request:   AllocatorRequest,
                                      includeOldAllocation: bool)
    where ends message.firstBucket
{
    message.addBytes(operation)
    message.addBytes(includeOldAllocation ?
                     " cannot reallocate memory: requested size " :
                     " cannot allocate memory: requested size ")
    Format.append(message, "%", request.size)
    message.addBytes(" bytes")

    if includeOldAllocation
    {
        message.addBytes(", old size ")
        Format.append(message, "%", request.oldSize)
        message.addBytes(" bytes")
    }

    message.addBytes(", alignment ")
    Format.append(message, "%", request.alignment)
    message.addBytes(" bytes")

    if includeOldAllocation
    {
        message.addBytes(", address 0x")
        Format.append(message, "%{X}", cast(u64, request.address))
    }

    let hintLength = request.hint.count
    if hintLength
    {
        let shownHintLength = Swag.min(hintLength, AllocationPanicHintMaxBytes)
        message.addBytes(" [")
        message.addBytes(Swag.makeString(request.hint.buffer, shownHintLength))
        if shownHintLength != hintLength
        {
            message.addBytes("...")
        }

        message.addBytes("]")
    }
}

// It formats numbers and text only, which runs no conversion of the program: an allocation can fail under any lock.
private func panicAllocationFailure(operation: string, request: *AllocatorRequest, includeOldAllocation: bool)
    where never locks
{
    // Allocation failures must not allocate again while constructing their panic message.
    var storage:        [1024] u8
    var stackAllocator: AllocationPanicBufferAllocator
    var message:        ConcatBuffer
    message.allocator = ref stackAllocator
    message.setFirstBucket(storage)
    appendAllocationFailure(ref message, operation, deref request, includeOldAllocation)
    Swag.panic(cast(string, unwrap message.toSlice()), request.callerLoc)
}

// Asserts that the `size` bytes at `buffer` were allocated by `allocator`.
//
// A null `allocator` selects the context allocator. A null `buffer` performs no check.
func assertIsAllocated(buffer: maybe [*] void, size: u64, allocator: maybe IAllocator = null, hint: maybe string = null, loc = #callerlocation)
    where never writes
{
    if not buffer
    {
        return
    }

    with var req: AllocatorRequest
    {
        .callerLoc = loc
        .size      = size
        .address   = buffer
        .hint      = hint
    }

    (allocator orelse Swag.getContext().allocator)!.assertAllocated(ref req)
}

// Releases the `size` bytes at `buffer` through `allocator`.
//
// A null `allocator` selects the context allocator. A null `buffer` does nothing.
#[Swag.Inline]
func free(buffer: maybe [*] void, size: u64, allocator: maybe IAllocator = null, hint: maybe string = null, loc = #callerlocation)
    where ends buffer
    where never writes
{
    if not buffer
    {
        return
    }

    with var req: AllocatorRequest
    {
        .callerLoc = loc
        .size      = size
        .address   = buffer
        .hint      = hint
    }

    (allocator orelse Swag.getContext().allocator)!.free(ref req)
}

// Releases every allocation owned by `allocator`, when the allocator supports it.
//
// A null `allocator` selects the context allocator.
func freeAll(allocator: maybe IAllocator, hint: maybe string = null, loc = #callerlocation)
{
    with var req: AllocatorRequest
    {
        .callerLoc = loc
        .hint      = hint
    }

    (allocator orelse Swag.getContext().allocator)!.freeAll(ref req)
}

// Resizes the allocation at `buffer` from `oldSize` to `newSize` bytes and returns its possibly moved address.
//
// The contents are preserved up to the smaller size. A null `allocator` selects the context
// allocator, and a zero `alignment` the default one. A zero `newSize` or an allocation failure
// raises a panic, so the result is never null.
func realloc(buffer: maybe [*] void,
             newSize:   u64,
             oldSize:   u64,
             allocator: maybe IAllocator = null,
             alignment: u32 = 0,
             hint:      maybe string     = null,
             loc = #callerlocation)->[*] void
    where result from nothing
    where ends buffer
{
    with var req: AllocatorRequest
    {
        .callerLoc = loc
        .hint      = hint
        .address   = buffer
        .size      = newSize
        .oldSize   = oldSize
        .alignment = alignment
    }

    if not newSize
    {
        panicAllocationFailure("Memory.realloc", ref req, true)
    }

    (allocator orelse Swag.getContext().allocator)!.realloc(ref req)

    if not req.address
    {
        req.address = buffer
        panicAllocationFailure("Memory.realloc", ref req, true)
    }

    return unwrap req.address
}

// Allocates `size` uninitialized bytes and returns their address.
//
// A null `allocator` selects the context allocator, and a zero `alignment` the default one. A zero
// `size` or an allocation failure raises a panic, so the result is never null.
#[Swag.Inline]
func alloc(size: u64, allocator: maybe IAllocator = null, alignment: u32 = 0, hint: maybe string = null, loc = #callerlocation)->[*] void
    where result from nothing
{
    var selected = allocator
    if size != 0
    {
        // Identity is enough to enter the runtime fast path. Other descriptors, including
        // equivalent copies from a shared library, keep the interface's normal dispatch.
        selected = unwrap (selected orelse Swag.getContext().allocator)
        let expected: typeinfo = Swag.Allocator
        if cast(*const void, Swag.kindOf(selected)) == cast(*const void, expected)
        {
            let runtime = cast(maybe *Swag.Allocator, selected.buffer)
            if runtime
            {
                let address = runtime.allocateFast(size, alignment)
                if address != 0
                {
                    return cast([*] void, address)
                }
            }
        }
    }

    with var req: AllocatorRequest
    {
        .callerLoc = loc
        .hint      = hint
        .size      = size
        .alignment = alignment
    }

    if not size
    {
        panicAllocationFailure("Memory.alloc", ref req, false)
    }

    (selected orelse Swag.getContext().allocator)!.alloc(ref req)

    if not req.address
    {
        panicAllocationFailure("Memory.alloc", ref req, false)
    }

    return unwrap req.address
}

// Allocates `size` uninitialized bytes from the context's temporary allocator and returns their address.
//
// A zero `size` or an allocation failure raises a panic, so the result is never null. The bytes
// stay allocated until [[Core.Memory.releaseTemporaryAllocations]].
func tempAlloc(size: u64, alignment: u32 = 0, hint: maybe string = null, loc = #callerlocation)->[*] void
    where result from nothing
{
    with var req: AllocatorRequest
    {
        .callerLoc = loc
        .hint      = hint
        .size      = size
        .alignment = alignment
    }

    if not size
    {
        panicAllocationFailure("Memory.tempAlloc", ref req, false)
    }

    Swag.getContext().tempAllocator.IAllocator.alloc(ref req)
    if not req.address
    {
        panicAllocationFailure("Memory.tempAlloc", ref req, false)
    }

    return unwrap req.address
}
