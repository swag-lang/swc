#global private

struct ViewNeedsReference
{
    #[Swag.View]
    text: string
    #[Swag.View]
    values: maybe [..] const u8
    #[Swag.View]
    count: u64     // swc-expected-error {{sema_err_view_needs_reference}}
}
