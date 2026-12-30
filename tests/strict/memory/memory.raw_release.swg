#global #[Swag.StrictSafety]
#global public
using Core

// Releasing a block through an allocator request needs the same clause as releasing it through a typed pointer.

func freesInSilence(address: *void)
{
    var request: Swag.AllocatorRequest
    request.address = address
    Swag.getContext().allocator!.free(ref request)     // swc-expected-error {{strict_err_missing_clause}}
}
