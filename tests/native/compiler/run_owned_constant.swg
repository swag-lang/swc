#global private

using Swag

struct RunOwnedBytes { late buffer: *u8 }

func runMakeOwnedBytes()->RunOwnedBytes
{
    var request: AllocatorRequest
    request.size = 1
    Swag.getContext().allocator!.alloc(ref request)
    let buffer = cast(*u8, unwrap request.address)
    deref buffer = 17
    return RunOwnedBytes{buffer}
}

const RunOwned = #run runMakeOwnedBytes()

// The heap of the evaluation is gone, so the program holds a copy of the byte.
#[Swag.NoInline]
func runReadOwned()->u8 => deref RunOwned.buffer

#test { Swag.require(runReadOwned() == 17) }
