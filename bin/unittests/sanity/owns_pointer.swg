#global private
// 'Swag.Owns' on a '*T' field: the pointee lives and dies with the struct, so a pointer read
// out of the field is a view of the struct and a call that releases the pointee invalidates
// it. The same struct without the attribute says nothing about ownership and stays silent:
// its pointer may be a back-reference.
#global #[Swag.Sanity(.Lifecycle, true)]
using Swag

struct OwnsNode
{
    value: s32
}

struct OwnsTree
{
    #[Swag.Owns]
    root:   maybe *OwnsNode
    parent: maybe *OwnsTree
}

impl OwnsTree
{
    mtd opDrop()
    {
        .release()
    }

    // Handing the allocator the pointer read out of 'me' marks the method as one that
    // releases what the receiver owns.
    mtd release()
    {
        if not .root
        {
            return
        }

        var req: AllocatorRequest
        req.address = .root
        req.size    = #sizeof(OwnsNode)

        let alloc = unwrap Swag.getContext().allocator
        alloc.free(ref req)
        .root = null
    }

    // Only assigns a field that owns nothing: every view of the tree survives it.
    mtd attach(owner: *OwnsTree)
    {
        .parent = owner
    }

    mtd receiverReleasesOwnView()->s32
    {
        let view = unwrap .root     // swc-expected-note {{sema_note_borrow_taken_here}}
        .release()                  // swc-expected-error {{sanity_err_borrow_invalidated}}
        return view.value           // swc-expected-note {{sema_note_borrow_read_here}}
    }

    mtd receiverReadsBeforeRelease()->s32
    {
        let view  = unwrap .root
        let value = view.value
        .release()
        return value
    }
}

func callerReleasesView(tree: *OwnsTree)->s32
{
    let view = unwrap tree.root     // swc-expected-note {{sema_note_borrow_taken_here}}
    tree.release()                  // swc-expected-error {{sanity_err_borrow_invalidated}}
    return view.value               // swc-expected-note {{sema_note_borrow_read_here}}
}

// The back-reference is not owned: a view of the parent survives the release of the child.
func callerKeepsParentView(tree: *OwnsTree, other: *OwnsTree)->bool
{
    tree.attach(other)
    let parent = unwrap tree.parent
    tree.release()
    return parent.root == null
}

// The same shape with nothing marked: the compiler cannot tell an owner from a
// back-reference, and reports nothing.
struct OwnsUnmarkedTree
{
    root: maybe *OwnsNode
}

impl OwnsUnmarkedTree
{
    mtd opDrop()
    {
        .release()
    }

    mtd release()
    {
        if not .root
        {
            return
        }

        var req: AllocatorRequest
        req.address = .root
        req.size    = #sizeof(OwnsNode)

        let alloc = unwrap Swag.getContext().allocator
        alloc.free(ref req)
        .root = null
    }

    mtd receiverReleasesUnmarkedView()->s32
    {
        let view = unwrap .root
        .release()
        return view.value
    }
}

var g_ownsTree:   OwnsTree
var g_ownsParent: OwnsTree

#test
{
    Swag.require(callerKeepsParentView(ref g_ownsTree, ref g_ownsParent))
}
