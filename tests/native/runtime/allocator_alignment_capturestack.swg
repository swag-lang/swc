#global if #hastag("Swag.AllocatorDiagnostics")
#global private

using Swag

func makeAlignmentCaptureAllocator(alloc: *Allocator, captureStack: bool = false)->IAllocator
{
    alloc.setup()
    alloc.configure(false, false, captureStack, false, true)
    return Swag.makeInterface(alloc, #typeof(deref alloc), IAllocator)
}

#test
{
    var alloc: Allocator
    let itf = makeAlignmentCaptureAllocator(ref alloc)

    var req: AllocatorRequest
    req.size      = 257
    req.alignment = 128
    itf.alloc(ref req)
    Swag.require(req.address != null)
    Swag.require(cast(u64, req.address) % 128 == 0)

    itf.free(ref req)
    Swag.require(req.address == null)
    alloc.releaseAll()
}

#test
{
    var alignedAlloc: Allocator
    let alignedItf = makeAlignmentCaptureAllocator(ref alignedAlloc)

    var aligned: AllocatorRequest
    aligned.size      = 257
    aligned.alignment = 128
    alignedItf.alloc(ref aligned)
    Swag.require(aligned.address != null)
    Swag.require(cast(u64, aligned.address) % 128 == 0)

    alignedItf.free(ref aligned)
    Swag.require(aligned.address == null)
    alignedAlloc.releaseAll()

    var captureAlloc: Allocator
    let captureItf = makeAlignmentCaptureAllocator(ref captureAlloc, captureStack: true)

    var captured: AllocatorRequest
    captured.size = 112
    captured.hint = "alignment-then-capture"
    captureItf.alloc(ref captured)
    Swag.require(captured.address != null)

    let header   = cast(*AllocatorHeader, (cast([*] u8, captured.address) - #sizeof(AllocatorHeader)))
    let tracking = unwrap header.tracking
    Swag.require(header.magic == Allocator.MagicAlloc)
    Swag.require(tracking.stackCount <= tracking.stack.count)

    captureItf.free(ref captured)
    Swag.require(captured.address == null)
    captureAlloc.releaseAll()
}

#test
{
    var alloc: Allocator
    let itf = makeAlignmentCaptureAllocator(ref alloc, captureStack: true)

    var reqs: [6] AllocatorRequest
    for i in 6
    {
        reqs[i].size      = 64 + cast(u64, i) * 41
        reqs[i].alignment = 128
        itf.alloc(ref reqs[i])
        Swag.require(reqs[i].address != null)
        Swag.require(cast(u64, reqs[i].address) % 128 == 0)
    }

    for i in 6
    {
        itf.free(ref reqs[i])
        Swag.require(reqs[i].address == null)
    }

    alloc.releaseAll()
}
