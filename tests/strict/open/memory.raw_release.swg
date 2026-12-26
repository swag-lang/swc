#global #[Swag.StrictSafety]
#global public
using Core

// Wrong code that is accepted: a function gives an address that it received to an allocator, and does not say that it ends it. A caller then
// reads what is gone.

func freesInSilence(address: *void)
{
    var request: Swag.AllocatorRequest
    request.address = address
    Swag.getContext().allocator!.free(ref request)     // swc-expected-error {{strict_err_missing_clause}}
}
