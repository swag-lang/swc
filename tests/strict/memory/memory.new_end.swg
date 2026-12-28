#global #[Swag.StrictSafety, Swag.NeverLocks]
#global internal
#global namespace TestMemoryNewEnd

// An object that the function made ends something of its own: what the function had before is not in it, even when the object goes, later, among
// what the older one owns.

using Core

struct Node
{
    #[Swag.Owns]
    next: maybe *Node
    text: String
}

impl Node
{
    mtd opDrop()
        where ends .next
        where drops Node
    {
        if .next
        {
            Memory.delete(.next)
            .next = null
        }
    }

    mtd opPostCopy()
    {
        .next = null
    }

    mtd clean()
        where ends .next
        where ends .text
        where drops Node
    {
        if .next
        {
            Memory.delete(.next)
            .next = null
        }

        .text.clear()
    }

    mtd fill()
        where ends .next
        where ends .text
        where drops Node
    {
        .clean()
        .next = Memory.new!{Node}()
    }

    mtd const after()->maybe *const Node
        where result from .next
    {
        return .next
    }

    // Right: this node is older than the copy.
    mtd cached(isDirect: bool)->*Node
        where ends .next
    {
        if isDirect
        {
            return .next orelse me
        }

        let copy = Memory.new!{Node}()
        copy.clean()
        .next = copy
        return .next orelse me
    }

    // Right: this one was read before the copy was made.
    mtd renewsAfter()->u64
        where ends .next
        where drops Node
    {
        let old  = .next
        let copy = Memory.new!{Node}()
        copy.fill()
        copy.clean()
        let count = old ? old.text.length : 0_u64
        if old
        {
            Memory.delete(old)
        }

        .next = copy
        return count
    }

    // Wrong: this view is of the copy.
    mtd readsOfTheCopy()->u64
        where ends .next
        where drops Node
    {
        let copy = Memory.new!{Node}()
        copy.fill()
        let inner = copy.after()
        copy.clean()
        let count = inner ? inner.text.length : 0_u64     // swc-expected-error {{strict_err_ended_view}}
        if .next
        {
            Memory.delete(.next)
        }

        .next = copy
        return count
    }

    // Wrong: the older node is in the copy.
    mtd readsWhatItPut()->u64
        where ends .next
        where drops Node
    {
        let old  = .next
        let copy = Memory.new!{Node}()
        .next     = null
        copy.next = old
        copy.clean()
        let count = old ? old.text.length : 0_u64     // swc-expected-error {{strict_err_ended_view}}
        .next = copy
        return count
    }

    // Wrong: in a loop, the older one can be the copy of the last turn.
    mtd readsTheLastTurn(count: u64)->u64
        where ends .next
        where drops Node
    {
        var result: u64
        var last: maybe *const Node
        for _ in count
        {
            let copy = Memory.new!{Node}()
            copy.fill()
            if last     // swc-expected-error {{strict_err_ended_view}}
            {
                result += last.text.length
            }

            last = copy.after()
            copy.clean()
            if .next
            {
                Memory.delete(.next)
            }

            .next = copy
        }

        return result
    }
}
