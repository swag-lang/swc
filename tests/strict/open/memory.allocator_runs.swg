#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: an allocator runs a closure that somebody stored in it, at a request that no signature shows. The object that asks an
// allocator itself is seen, and so is an allocator that ends by its own fields what the interface does not say. The allocator is now refused where it runs
// the closure, whose locks nothing tells: what is left is an allocator of a source that is not strict.

struct Loud
{
    #[Swag.View]
    call:   maybe func||()
    #[Swag.View]
    behind: maybe IAllocator
}

impl IAllocator for Loud
{
    mtd impl alloc(request: *AllocatorRequest)
    {
        if .call
        {
            .call()     // swc-expected-error {{strict_err_lock_order}}
        }

        .behind!.alloc(request)
    }

    mtd impl realloc(_: *AllocatorRequest) {}
    mtd impl free(_: *AllocatorRequest) {}
}

func direct()
{
    var name = String.from("a")
    let text = name.toString()
    var loud: Loud
    loud.call = func|ref name|() 
    {
        name.clear()
    }
    #[Swag.Trusted("'loud' lives as long as what it gives")]
    {
        Memory.withAllocator(loud)
        {
            var list: Array!{u32}
            list.add(1)
        }
    }

    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func outside()
{
    var name = String.from("a")
    let text = name.toString()
    var loud: Loud
    loud.call = func|ref name|() 
    {
        name.clear()
    }
    var allocator: maybe IAllocator
    #[Swag.Trusted("'loud' lives as long as what it gives")]
    {
        allocator = loud
    }

    Memory.withAllocator(allocator)
    {
        var list: Array!{u32}
        list.add(1)
    }

    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

struct Clearing
{
    #[Swag.View]
    name: maybe *String
}

impl IAllocator for Clearing
{
    mtd impl alloc(_: *AllocatorRequest)
    {
        .name?.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    mtd impl realloc(_: *AllocatorRequest) {}
    mtd impl free(_: *AllocatorRequest) {}
}

func asked(request: *AllocatorRequest)
{
    var name = String.from("a")
    let text = name.toString()
    var loud: Loud
    loud.call = func|ref name|() 
    {
        name.clear()
    }
    var it: maybe IAllocator
    #[Swag.Trusted("'loud' gives nothing that stays")]
    {
        it = loud
    }

    it.alloc(request)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
