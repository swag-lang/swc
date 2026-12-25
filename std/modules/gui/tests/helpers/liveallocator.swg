using Swag, Core

// Forwards to the default allocator and counts the blocks that were not given back.
struct LiveAllocator
{
    inner: Swag.IAllocator
    live:  s64
}

impl Swag.IAllocator for LiveAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        .live += 1
        .inner.alloc(request)
    }

    mtd impl realloc(request: *Swag.AllocatorRequest)
    {
        if not request.address
        {
            .live += 1
        }

        .inner.realloc(request)
    }

    mtd impl free(request: *Swag.AllocatorRequest)
    {
        if request.address
        {
            .live -= 1
        }

        .inner.free(request)
    }
}
