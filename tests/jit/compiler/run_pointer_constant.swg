#global private

using Swag

func runAllocateJitByte()->*u8
{
    var request: AllocatorRequest
    request.size = 1
    Swag.getContext().allocator!.alloc(ref request)
    let buffer = cast(*u8, unwrap request.address)
    deref buffer = 17
    return buffer
}

const RunJitPointer = #run runAllocateJitByte()

#[Swag.NoInline]
func runReadJitPointer()->u8 => deref RunJitPointer

#test { Swag.require(runReadJitPointer() == 17) }
