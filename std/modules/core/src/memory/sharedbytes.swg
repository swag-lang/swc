#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public

// Owns immutable bytes shared by copies of this value.
//
// A default value holds no bytes. Copies share the same storage. The allocator
// that created the buffer and the allocator active at construction must outlive
// every copy. They must support access on each thread that uses this value.
#[Swag.Opaque]
struct SharedBytes
{
    private bytes: Shared!{Array!{u8}}
}

impl SharedBytes
{
    // Takes ownership of `bytes` without copying its elements.
    //
    // Mutable views of the supplied array must no longer be used after the move.
    func create(bytes: #move Array!{u8})->SharedBytes
    {
        if bytes.isEmpty()
        {
            return {}
        }

        return {Shared!{Array!{u8}}.create(#move bytes)}
    }

    // Returns a read-only view. The view is valid while any owner keeps the bytes alive.
    mtd const toSlice()->[..] const u8
    {
        let bytes = .bytes.get()
        return bytes ? bytes.toSlice() : ""
    }
}
