#global if #hastag("Swag.AllocatorDiagnostics")
#global private

using Swag

func makeCaptureAllocator(alloc: *Allocator)->IAllocator
{
    alloc.setup()
    alloc.configure(false, true, true, false, true)
    return Swag.makeInterface(alloc, #typeof(deref alloc), IAllocator)
}

#test
{
    var alloc: Allocator
    let itf = makeCaptureAllocator(ref alloc)
    Swag.require(alloc.captureAllocStack)
    Swag.require(alloc.detectLeaks)
    Swag.require(not alloc.trackAllocations)
    Swag.require(alloc.fillAlloc)

    var req: AllocatorRequest
    itf.freeAll(ref req)
    Swag.require(req.address == null)
    alloc.releaseAll()
}

#test
{
    var alloc: Allocator
    let itf = makeCaptureAllocator(ref alloc)

    var req: AllocatorRequest
    req.size = 0
    itf.alloc(ref req)
    Swag.require(req.address == null)
    alloc.releaseAll()
}

#test
{
    var alloc: Allocator
    let itf = makeCaptureAllocator(ref alloc)

    var req: AllocatorRequest
    req.size = 1
    itf.alloc(ref req)
    Swag.require(req.address != null)

    itf.free(ref req)
    Swag.require(req.address == null)
    alloc.releaseAll()
}

#test
{
    var alloc: Allocator
    let itf = makeCaptureAllocator(ref alloc)

    var req: AllocatorRequest
    req.size = 112
    req.hint = "capture-stack-minimal"
    itf.alloc(ref req)
    Swag.require(req.address != null)

    let header   = cast(*AllocatorHeader, (cast([*] u8, req.address) - #sizeof(AllocatorHeader)))
    let tracking = unwrap header.tracking
    Swag.require(header.magic == Allocator.MagicAlloc)
    Swag.require(tracking.stackCount <= tracking.stack.count)

    itf.free(ref req)
    Swag.require(req.address == null)
    alloc.releaseAll()
}
