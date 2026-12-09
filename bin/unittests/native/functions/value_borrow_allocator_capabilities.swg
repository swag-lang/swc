#global private
#global #[Swag.Safety(.ValueBorrow, true)]

struct AllocatorBorrowValue {value, padding1, padding2: u64}

#[Swag.NoInline, Swag.Sanity(.Lifecycle, false)]
func releaseBorrowedAllocation(value: AllocatorBorrowValue, request: *Swag.AllocatorRequest)->u64
{
    let observed = value.value
    Swag.getContext().allocator!.free(request)
    return observed
}

// The host allocator used by JIT and the native allocator obey the same early capability.
#test
{
    let allocator = unwrap Swag.getContext().allocator
    var request   = Swag.AllocatorRequest{size: #sizeof(AllocatorBorrowValue)}
    allocator.alloc(ref request)
    Swag.require(request.address != null)
    defer
    {
        if request.address
        {
            allocator.free(ref request)
        }
    }

    let value = cast(*AllocatorBorrowValue, request.address)
    Swag.init(value)
    value.value = 143
    var observed: u64
    let caught = Swag.catchPanic(func|value, ref request, ref observed|() {
        observed = releaseBorrowedAllocation(deref value, ref request)
    })

    // The value is read before the allocator frees it, so nothing observes the freed storage and
    // the borrow is not kept.
    Swag.require(not caught.raised)
    Swag.require(observed == 143)
}

#[Swag.NoInline, Swag.Sanity(.Lifecycle, false)]
func readAfterRelease(value: AllocatorBorrowValue, request: *Swag.AllocatorRequest)->u64
{
    Swag.getContext().allocator!.free(request)
    return value.value
}

// A read after the free keeps the borrow, and the allocator reports the freed storage.
#test
{
    let allocator = unwrap Swag.getContext().allocator
    var request   = Swag.AllocatorRequest{size: #sizeof(AllocatorBorrowValue)}
    allocator.alloc(ref request)
    Swag.require(request.address != null)
    defer
    {
        if request.address
        {
            allocator.free(ref request)
        }
    }

    let value = cast(*AllocatorBorrowValue, request.address)
    Swag.init(value)
    value.value = 143
    var observed: u64
    let caught = Swag.catchPanic(func|value, ref request, ref observed|() {
        observed = readAfterRelease(deref value, ref request)
    })
    Swag.require(caught.raised == #hastag("Swag.AllocatorSafety"))
}
