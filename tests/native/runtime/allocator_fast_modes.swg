#global if #hastag("Swag.AllocatorDiagnostics")
#global private

using Swag

// A ready page must not bypass filling, tracking, or electric mode after reconfiguration.
#test
{
    for mode in 3
    {
        var allocator: Allocator
        allocator.setup()
        defer allocator.releaseAll()
        let itf: IAllocator = ref allocator

        var request: AllocatorRequest
        request.size = 32
        itf.alloc(ref request)
        Swag.require(request.address != null)
        itf.free(ref request)

        allocator.configure(mode == 2, true, false, mode == 1, mode == 0)
        let address = allocator.allocateFast(32, 0)
        Swag.require(address == 0)
    }
}
