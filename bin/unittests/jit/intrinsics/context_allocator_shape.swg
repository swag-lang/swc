#global private
using Swag

func contextPointerIsPresent()->bool
{
    return Swag.getContext() != null
}

func contextAllocatorFieldHasRuntimeShape()->bool
{
    let context    = Swag.getContext()
    let runtimeItf = cast(*const Swag.Interface, ref context.allocator)
    return runtimeItf != null and runtimeItf.obj != null and runtimeItf.itable != null
}

func copiedContextAllocatorHasRuntimeShape()->bool
{
    let allocator  = Swag.getContext().allocator
    let runtimeItf = cast(*const Swag.Interface, ref allocator)
    return runtimeItf != null and runtimeItf.obj != null and runtimeItf.itable != null
}

func allocatorObject(allocator: maybe IAllocator)->maybe *void
{
    let runtimeItf = cast(*const Swag.Interface, ref allocator)
    return runtimeItf.obj
}

func allocatorITable(allocator: maybe IAllocator)->maybe *const void
{
    let runtimeItf = cast(*const Swag.Interface, ref allocator)
    return cast(maybe *const void, runtimeItf.itable)
}

struct ContextTempAllocatorHolder
{
    allocator: maybe IAllocator
}

func contextTempAllocatorObject()->*void
{
    return cast(*void, ref Swag.getContext().tempAllocator)
}

func makeContextTempAllocatorHolder()->ContextTempAllocatorHolder
{
    var result: ContextTempAllocatorHolder
    result.allocator = Swag.getContext().tempAllocator
    return result
}

func returnedContextTempAllocatorPreservesObject()->bool
{
    let holder = makeContextTempAllocatorHolder()
    return allocatorObject(holder.allocator) == contextTempAllocatorObject() and allocatorITable(holder.allocator) != null
}

func directContextAllocatorRoundtrip()->bool
{
    var req: AllocatorRequest
    req.size = 16

    let directItf = unwrap Swag.getContext().allocator
    directItf.alloc(ref req)
    if not req.address
    {
        return false
    }

    directItf.free(ref req)
    return true
}

func copiedContextAllocatorRoundtrip()->bool
{
    var req: AllocatorRequest
    req.size = 16

    let allocator = unwrap Swag.getContext().allocator
    allocator.alloc(ref req)
    if not req.address
    {
        return false
    }

    allocator.free(ref req)
    return true
}

func coalescedContextAllocatorRoundtrip()->bool
{
    var req: AllocatorRequest
    req.size = 16

    let allocator  = unwrap (cast(maybe IAllocator, null) orelse Swag.getContext().allocator)
    let runtimeItf = cast(*const Swag.Interface, ref allocator)
    if runtimeItf == null or runtimeItf.obj == null or runtimeItf.itable == null
    {
        return false
    }

    allocator.alloc(ref req)
    if not req.address
    {
        return false
    }

    allocator.free(ref req)
    return true
}

#test
{
    Swag.require(contextPointerIsPresent())
    Swag.require(contextAllocatorFieldHasRuntimeShape())
    Swag.require(copiedContextAllocatorHasRuntimeShape())
    Swag.require(returnedContextTempAllocatorPreservesObject())
    Swag.require(directContextAllocatorRoundtrip())
    Swag.require(copiedContextAllocatorRoundtrip())
    Swag.require(coalescedContextAllocatorRoundtrip())
}
