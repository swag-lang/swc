#global private

struct UpNeedsMaybePointer
{
    #[Swag.Up]
    parent: maybe *UpNeedsMaybePointer
    #[Swag.Up]
    owner: *UpNeedsMaybePointer     // swc-expected-error {{sema_err_up_needs_maybe_pointer}}
    #[Swag.Up]
    other: maybe string     // swc-expected-error {{sema_err_up_needs_maybe_pointer}}
}
