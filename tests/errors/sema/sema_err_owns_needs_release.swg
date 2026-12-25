#global private

// No method of the interface says that it releases the object, so that nothing could end it.
interface IOwnsNeedsRelease
{
    mtd reset()
        where ends me
}

struct OwnsNeedsReleaseHolder
{
    #[Swag.Owns]
    source: maybe IOwnsNeedsRelease     // swc-expected-error {{sema_err_owns_needs_release}}
}

impl OwnsNeedsReleaseHolder
{
    mtd opDrop() {}
}
