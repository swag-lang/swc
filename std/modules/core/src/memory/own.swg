#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Owns one object on the heap, and deletes it at its end.
//
// The object keeps its address when the owner moves. An owner cannot be copied: hand it over with
// `#move`, which leaves the source empty. Use [[Core.Shared]] when several owners need the object.
//
// `T` can be the first `using` field of what is owned: the whole object is then deleted.
//
// ```swag
// let node = Own!{Node}.create(Node{value: 1})
// Console.print(node.get().value)
// ```
#[Swag.Opaque]
struct Own!{T}
{
    #[Swag.Owns]
    private object: maybe *T

    private
    {
        type:      maybe typeinfo
        allocator: maybe Swag.IAllocator
    }
}

impl Own
{
    // Takes ownership of `value`, which moves into storage of its own.
    //
    // The storage comes from `allocator`, or from the allocator active at the call.
    func create!{D}(value: #move D, allocator: maybe Swag.IAllocator = null)->Own!{T}
        where drops D
    {
        let owner = allocator orelse Swag.getContext().allocator
        let whole = Memory.new!{D}(owner)
        deref whole = #move value
        let object: *T = whole
        Swag.assert(cast(*void, object) == cast(*void, whole), "the owned type needs to come first in the object")
        #[Swag.Trusted("The assert above proves that the object is the first part of the whole one, and 'opDrop' releases it with the type of the whole one")]
        {
            return {object, #typeof(D), owner}
        }
    }

    mtd opDrop()
        where ends .object
        where drops T
        where never writes
    {
        let object = .object
        .object = null
        if object
        {
            #[Swag.Trusted("The fields are private, and 'create' sets the three together: this is the object, its type and its allocator")]
            {
                Memory.delete(cast(*void, object), unwrap .type, .allocator)
            }
        }
    }

    // Returns whether the owner has no object: it is a default one, or the object was moved out of it.
    mtd const isEmpty()->bool => .object == null

    // Returns the object, which this owner keeps. Panics when the owner is empty.
    mtd const get()->*const T
        where result from .object => unwrap .object

    // Returns the object for modification. Panics when the owner is empty.
    mtd getMutable()->*T
        where result from .object => unwrap .object
}
