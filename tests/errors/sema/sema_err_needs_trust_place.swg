#global private

// The language calls an operator without its name, and an interface hides which function it calls: nobody would see the mark.

interface IGo
{
    mtd goes()->u64;

    #[Swag.NeedsTrust("the count is not tested")]
    mtd stops()->u64;
}

struct Bell
{
    count: u64
}

impl Bell
{
    #[Swag.NeedsTrust("the count is not tested")]
    mtd opDrop() {}     // swc-expected-error {{sema_err_needs_trust_place}}

    #[Swag.NeedsTrust("the count is not tested")]
    mtd const opIndex(index: u64)->u64 => index     // swc-expected-error {{sema_err_needs_trust_place}}

    // Right: it is called by its name.
    #[Swag.NeedsTrust("the count is not tested")]
    mtd const readAt(index: u64)->u64 => index
}

impl IGo for Bell
{
    #[Swag.NeedsTrust("the count is not tested")]
    mtd impl goes()->u64 => .count     // swc-expected-error {{sema_err_needs_trust_place}}

    // Right: the interface says it too.
    #[Swag.NeedsTrust("the count is not tested")]
    mtd impl stops()->u64 => .count
}

func rings(bell: *Bell)->u64
{
    let go: IGo = bell
    return go.goes()
}
