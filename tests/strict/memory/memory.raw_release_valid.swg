#global #[Swag.StrictSafety]
#global private

using Core

func releases(address: *void, size: u64)
    where ends address
    where never writes
{
    var request: Swag.AllocatorRequest
    request.address = address
    request.size    = size
    Swag.getContext().allocator!.free(ref request)
}

#test
{
    let released = allocateBytes(#sizeof(u64))
    let kept     = Memory.new!{u64}()
    defer Memory.delete(kept)
    deref kept = 42
    releases(released, #sizeof(u64))
    Swag.require(deref kept == 42)
}
