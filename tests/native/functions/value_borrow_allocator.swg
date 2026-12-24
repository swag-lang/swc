#global private
// The caller needs value-borrow guards and the allocator needs its early safety capability.
// An attribute on a test cannot add allocator instrumentation after bootstrap.
#global if #hastag("Swag.AllocatorSafety") and #safety(Swag.SafetyWhat.ValueBorrow)

struct Thing { value, padding1, padding2: u64 }

func mustReject(action: func||())
{
    let caught = Swag.catchPanic(action)
    Swag.assert(caught.raised)
    Swag.assert(isBorrowReport(caught.message()))
}

#[Swag.NoInline]
func invalidateAllocation(value: Thing, address: *void, operation: u32)->u64
{
    let allocator = unwrap Swag.getContext().allocator
    var request: Swag.AllocatorRequest
    request.address = address
    switch operation
    {
    case 0: allocator.free(ref request)     // No caller size: the allocator must recover the extent.
    case 1:
        // A stricter alignment forces relocation even when a cached larger block could grow in place.
        request.size      = 262144
        request.alignment = 128
        allocator.realloc(ref request)
    }
    return value.value
}

// Borrowing an interior element must prevent freeing or moving the whole allocation.
#test
{
    let allocator = unwrap Swag.getContext().allocator

    // Reuse of a larger reservation must not turn the relocation check into an in-place growth check.
    var cached: Swag.AllocatorRequest
    cached.size = 262144
    allocator.alloc(ref cached)
    Swag.require(cached.address != null)
    allocator.free(ref cached)

    for size in [3 * #sizeof(Thing), 131072_u64]
    {
        var request: Swag.AllocatorRequest
        request.size = size
        allocator.alloc(ref request)
        let address = unwrap request.address
        defer
        {
            request.address = address
            allocator.free(ref request)
        }
        let elements = cast([*] Thing, address)
        Swag.init(elements, 3)
        elements[1].value = 113
        for operation in 2_u32
        {
            mustReject(func|elements, address, operation|() {
                discard invalidateAllocation(elements[1], address, operation)
            })
            Swag.require(elements[1].value == 113)
        }
    }
}

// The report starts with the write and the borrow: 'catchPanic' keeps 256 bytes of it.
func isBorrowReport(message: string)->bool
{
    const Prefix = "write of "
    const Middle = " bytes borrowed by "
    if message.count < Prefix.count or Swag.memcmp(message.buffer, Prefix.buffer, Prefix.count) != 0
    {
        return false
    }

    for i in message.count - Middle.count + 1
    {
        if Swag.memcmp(message.buffer + i, Middle.buffer, Middle.count) == 0
        {
            return true
        }
    }

    return false
}
