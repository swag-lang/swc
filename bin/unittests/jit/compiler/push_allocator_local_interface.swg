#global private
using Swag

#[Swag.Macro]
func pushAllocatorMacro(allocator: maybe IAllocator, stmt: #code)
{
    let prev = Swag.getContext()
    defer Swag.setContext(prev)

    var cxt = deref prev
    cxt.allocator = allocator
    Swag.setContext(cxt)

    #inject(stmt)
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

func pushAllocatorWithNull()->bool
{
    pushAllocatorMacro(null)
    {
        return Swag.getContext().allocator == null
    }

    return false
}

func pushAllocatorWithLocalInterface()->bool
{
    let tempAllocator = Swag.getContext().tempAllocator

    pushAllocatorMacro(tempAllocator)
    {
        return allocatorObject(Swag.getContext().allocator) != null and allocatorITable(Swag.getContext().allocator) != null
    }

    return false
}

#test
{
    Swag.require(pushAllocatorWithNull())
    Swag.require(pushAllocatorWithLocalInterface())
}
