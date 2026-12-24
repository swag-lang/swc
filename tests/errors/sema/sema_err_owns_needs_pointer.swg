#global private

struct OwnsNeedsPointerLeaf
{
    value: s32
}

// A value field has no pointee: it already lives and dies with its struct.
struct OwnsNeedsPointerHolder
{
    #[Swag.Owns]
    leaf: OwnsNeedsPointerLeaf     // swc-expected-error {{sema_err_owns_needs_pointer}}
}

impl OwnsNeedsPointerHolder
{
    mtd opDrop() {}
}
