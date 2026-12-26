#global #[Swag.StrictSafety]
#global public
using Core

// The context of the thread and the state of an allocator are nothing that a caller sees.

var g_Freed: Swag.AtomicValue!{u32}

func freesAndCounts(address: *void)
    where ends address
    where never writes
{
    var request: Swag.AllocatorRequest
    request.address = address
    Swag.getContext().allocator!.free(ref request)
    discard g_Freed.add(1)     // swc-expected-error {{strict_err_effect}}
}

func changesTheContext(allocator: maybe Swag.IAllocator)
    where never writes
{
    Swag.getContext().allocator = allocator     // swc-expected-error {{strict_err_effect}}
}

// Right.
func frees(address: *void)
    where ends address
    where never writes
{
    var request: Swag.AllocatorRequest
    request.address = address
    Swag.getContext().allocator!.free(ref request)
}

// Right.
func asksTheContext()->bool
    where never locks
    where never writes => Swag.getContext().allocator != null
