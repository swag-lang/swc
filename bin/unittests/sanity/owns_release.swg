#global private
// A field marked 'Swag.Owns' names one allocation. A method that releases it and leaves the
// pointer in place tells its callers the field is dead: releasing it again, or reading
// through it, is rejected even though the owner has a drop of its own. A method that also
// clears or refills the field leaves nothing to report.
#global #[Swag.Sanity(.Lifecycle | .Memory, true)]
using Swag

struct OwnsItem
{
    value: s32
}

struct OwnsBox
{
    #[Swag.Owns]
    item: maybe *OwnsItem
    live: bool
}

impl OwnsBox
{
    // The drop releases only what is still held; what 'giveUp' already released is not a
    // second release by whoever let the box go out of scope.
    mtd opDrop()
    {
        if .live
        {
            .giveUp()
        }
    }

    mtd fill(value: s32)
    {
        var req: AllocatorRequest
        req.size = #sizeof(OwnsItem)

        let alloc = unwrap Swag.getContext().allocator
        alloc.alloc(ref req)

        let node = assume cast(*OwnsItem, req.address)
        node.value = value
        .item      = node
        .live      = true
    }

    // Releases the item and leaves the stale pointer in the field.
    mtd giveUp()
    {
        var req: AllocatorRequest
        req.address = .item
        req.size    = #sizeof(OwnsItem)

        let alloc = unwrap Swag.getContext().allocator
        alloc.free(ref req)
        .live = false
    }

    // Releases the item and clears the field: nothing stale is left behind.
    mtd empty()
    {
        if not .item
        {
            return
        }

        .giveUp()
        .item = null
    }
}

#test
{
    var box: OwnsBox
    box.fill(1)
    box.giveUp()     // swc-expected-note {{sanity_note_pointer_released_here}}
    box.giveUp()     // swc-expected-error {{sanity_err_double_free}}
}

#test
{
    var box: OwnsBox
    box.fill(1)
    box.giveUp()                       // swc-expected-note {{sanity_note_pointer_released_here}}
    let item = unwrap box.item
    Swag.require(item.value == 1)      // swc-expected-error {{sanity_err_use_after_free}}
}

// Released once, then dropped: the drop is not a second release.
#test
{
    var box: OwnsBox
    box.fill(1)
    box.giveUp()
}

// Refilled after the release: the field holds a live item again.
#test
{
    var box: OwnsBox
    box.fill(1)
    box.giveUp()
    box.fill(2)
    let item = unwrap box.item
    Swag.require(item.value == 2)
}

// Cleared by the releasing method: emptying twice releases once.
#test
{
    var box: OwnsBox
    box.fill(1)
    box.empty()
    box.empty()
    Swag.require(box.item == null)
}
