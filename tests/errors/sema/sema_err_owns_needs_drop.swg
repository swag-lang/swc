#global private

struct OwnsNeedsDropLeaf
{
    value: s32
}

// Nothing in the holder could release the leaf: the mark promises a release that has no
// place to happen.
struct OwnsNeedsDropHolder
{
    #[Swag.Owns]
    leaf: maybe *OwnsNeedsDropLeaf     // swc-expected-error {{sema_err_owns_needs_drop}}
}
