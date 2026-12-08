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

    mtd makeNode(value: s32)->*OwnsNode
    {
        var req: AllocatorRequest
        req.size = #sizeof(OwnsNode)

        let alloc = unwrap Swag.getContext().allocator
        alloc.alloc(ref req)

        let node = assume cast(*OwnsNode, req.address)
        node.value = value
        return node
    }

    // The new node is handed to the owning field, so the result is part of what the
    // tree owns and dies with it.
    mtd plant(value: s32)->*OwnsNode
    {
        .release()

        let node = .makeNode(value)
        .root = node
        return node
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

func callerReleasesPlantedNode(tree: *OwnsTree)->s32
{
    let node = tree.plant(7)        // swc-expected-note {{sema_note_borrow_taken_here}}
    tree.release()                  // swc-expected-error {{sanity_err_borrow_invalidated}}
    return node.value               // swc-expected-note {{sema_note_borrow_read_here}}
}

func callerReadsPlantedNode(tree: *OwnsTree)->s32
{
    let node  = tree.plant(7)
    let value = node.value
    tree.release()
    return value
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

// A chain owned through its head, like a linked list. Only one of the two ways 'push'
// links a node stores it in the owning field; the result is still part of the chain.
struct OwnsLink
{
    next:  maybe *OwnsLink
    value: s32
}

struct OwnsChain
{
    #[Swag.Owns]
    first: maybe *OwnsLink
    last:  maybe *OwnsLink
}

impl OwnsChain
{
    mtd opDrop()
    {
        .clear()
    }

    mtd clear()
    {
        let alloc = unwrap Swag.getContext().allocator

        var link = .first
        while link
        {
            let current = link
            link = current.next

            var req: AllocatorRequest
            req.address = current
            req.size    = #sizeof(OwnsLink)
            alloc.free(ref req)
        }

        .first, .last = null
    }

    mtd makeLink(value: s32)->*OwnsLink
    {
        var req: AllocatorRequest
        req.size = #sizeof(OwnsLink)

        let alloc = unwrap Swag.getContext().allocator
        alloc.alloc(ref req)

        let link = assume cast(*OwnsLink, req.address)
        link.next  = null
        link.value = value
        return link
    }

    mtd push(value: s32)->*OwnsLink
    {
        let link = .makeLink(value)
        if .last
        {
            .last.next, .last = link
        }
        else
        {
            .first, .last = link
        }

        return link
    }
}

func callerClearsPushedLink(chain: *OwnsChain)->s32
{
    let link = chain.push(3)        // swc-expected-note {{sema_note_borrow_taken_here}}
    chain.clear()                   // swc-expected-error {{sanity_err_borrow_invalidated}}
    return link.value               // swc-expected-note {{sema_note_borrow_read_here}}
}

func callerReadsPushedLink(chain: *OwnsChain)->s32
{
    let link  = chain.push(3)
    let value = link.value
    chain.clear()
    return value
}

// What an owning pointer reaches is the owner's own state: a method that stores a parameter
// there stores it in the owner, so the caller's argument has to outlive the owner.
struct OwnsWork
{
    target: maybe *OwnsNode
}

struct OwnsLender
{
    #[Swag.Owns]
    work: maybe *OwnsWork
}

impl OwnsLender
{
    mtd opDrop()
    {
        if not .work
        {
            return
        }

        var req: AllocatorRequest
        req.address = .work
        req.size    = #sizeof(OwnsWork)

        let alloc = unwrap Swag.getContext().allocator
        alloc.free(ref req)
        .work = null
    }

    mtd keep(node: *OwnsNode)
    {
        let work = unwrap .work
        work.target = node
    }
}

func lenderKeepsLocal(lender: *OwnsLender)
{
    var node: OwnsNode          // swc-expected-note {{sema_note_borrow_source_declared_here}}
    lender.keep(ref node)       // swc-expected-error {{sanity_err_borrow_escape}}
}

var g_ownsChain:  OwnsChain
var g_ownsTree:   OwnsTree
var g_ownsParent: OwnsTree


// An owned block of words: a pointer to it is a view of the owner. It survives a write of
// one word and ends where the owner releases the block or moves it to grow.
struct OwnsWords
{
    #[Swag.Owns]
    words: maybe [*] u32
    count: u64
}

impl OwnsWords
{
    mtd opDrop()
    {
        .release()
    }

    mtd release()
    {
        if not .words
        {
            return
        }

        var req: AllocatorRequest
        req.address = .words
        req.size    = .count * #sizeof(u32)

        let alloc = unwrap Swag.getContext().allocator
        alloc.free(ref req)
        .words = null
        .count = 0
    }

    mtd grow(count: u64)
    {
        var req: AllocatorRequest
        req.size = count * #sizeof(u32)

        let alloc = unwrap Swag.getContext().allocator
        alloc.alloc(ref req)

        let fresh = assume cast([*] u32, req.address)
        for i in count
        {
            fresh[i] = 0
        }

        if let old = .words
        {
            for i in .count
            {
                fresh[i] = old[i]
            }
        }

        .release()
        .words = fresh
        .count = count
    }

    mtd setWord(index: u64, value: u32)
    {
        let words = unwrap .words
        words[index] = value
    }
}

func wordsSurviveWrite(owner: *OwnsWords)->u32
{
    let words = unwrap owner.words
    owner.setWord(0, 5)
    return words[0]
}

func wordsReadAfterRelease(owner: *OwnsWords)->u32
{
    let words = unwrap owner.words     // swc-expected-note {{sema_note_borrow_taken_here}}
    owner.release()                    // swc-expected-error {{sanity_err_borrow_invalidated}}
    return words[0]                    // swc-expected-note {{sema_note_borrow_read_here}}
}

func wordsReadAfterGrow(owner: *OwnsWords)->u32
{
    let words = unwrap owner.words     // swc-expected-note {{sema_note_borrow_taken_here}}
    owner.grow(64)                     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return words[0]                    // swc-expected-note {{sema_note_borrow_read_here}}
}

#test
{
    var owner: OwnsWords
    owner.grow(4)
    Swag.require(wordsSurviveWrite(ref owner) == 5)
}

#test
{
    Swag.require(callerKeepsParentView(ref g_ownsTree, ref g_ownsParent))
    Swag.require(callerReadsPlantedNode(ref g_ownsTree) == 7)
    Swag.require(callerReadsPushedLink(ref g_ownsChain) == 3)
}
