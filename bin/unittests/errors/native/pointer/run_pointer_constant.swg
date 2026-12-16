#global private

using Swag

func runAllocateByte()->*u8
{
    var request: AllocatorRequest
    request.size = 1
    Swag.getContext().allocator!.alloc(ref request)
    let buffer = cast(*u8, unwrap request.address)
    deref buffer = 17
    return buffer
}

const RunPointer = #run runAllocateByte()

#main {}

#[Swag.NoInline]
func runReadPointer(_: s32)->u8 => deref RunPointer     // swc-expected-error {{sema_err_constant_storage_not_static}}

// The argument is a runtime value, so the call is emitted instead of being folded away.
#test
{
    var zero = 0
    Swag.require(runReadPointer(zero) == 17)
}
