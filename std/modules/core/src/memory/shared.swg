#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

private struct SharedStorage!{T}
{
    allocator:  maybe Swag.IAllocator
    references: s64 = 1
    value:      T
}

// Owns one value together with every copy of this owner.
//
// The last owner deletes the value. A default owner holds none. The reference count is atomic, so
// owners may live on several threads, but the value has no protection of its own: only read it, or
// synchronize its changes. The allocator must outlive every owner and support access on each
// thread that uses one.
#[Swag.Opaque]
struct Shared!{T}
{
    // Each owner has it, and the last one that ends deletes it.
    #[Swag.Owns]
    private storage: maybe *SharedStorage!{T}
}

impl Shared
{
    // Takes ownership of `value`, which moves into storage of its own.
    //
    // The storage comes from `allocator`, or from the allocator active at the call.
    func create(value: #move T, allocator: maybe Swag.IAllocator = null)->Shared!{T}
        where drops T
    {
        let owner   = allocator orelse Swag.getContext().allocator
        let storage = Memory.new!{SharedStorage!{T}}(owner)
        storage.allocator = owner
        #[Swag.Trusted("The storage was made above, and nothing else has it yet")]
        {
            storage.value = #move value
        }

        return {storage}
    }

    mtd opPostCopy()
    {
        if let storage = .storage
        {
            Atomic.add(ref storage.references, 1)
        }
    }

    mtd opDrop()
        where ends .storage
        where drops SharedStorage!{T}
    {
        let storage = .storage
        .storage = null
        if let storage = storage where Atomic.add(ref storage.references, -1) == 1
        {
            Memory.delete(storage, #copy storage.allocator)
        }
    }

    // Returns whether this owner holds a value.
    mtd const hasValue()->bool => .storage != null

    // Returns how many owners share the value, this one included, or zero for a default owner.
    //
    // Another thread can change the count right after the call, unless it is one: only this owner can
    // then create another.
    mtd const ownerCount()->u64 => .storage ? cast(u64, Atomic.get(ref .storage.references)) : 0

    // Returns the value, or null for a default owner. It stays valid while any owner is alive.
    mtd const get()->maybe *const T => .storage ? ref .storage.value : null

    // Returns the value for modification, or null for a default owner.
    //
    // Every owner sees the changes.
    mtd const getMutable()->maybe *T => .storage ? ref .storage.value : null
}
