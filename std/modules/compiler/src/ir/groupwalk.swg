#global #[Swag.StrictSafety]
#global internal

using Core

// Walks the items that lead to each other, and finds the groups where each one leads to all the others.
//
// This is the walk of Tarjan: a group ends after those that it leads to. It keeps its own path, so that a long
// chain takes no stack. The caller follows the links of the current item, and keeps in a `Step` where it is in them.
struct GroupWalk!{Step}
{
    private
    {
        number:  Array!{u32}      // Order of the walk for each item, from one, or zero when it is not met yet
        lowest:  Array!{u32}      // Lowest number that each item leads to
        isOpen:  Array!{bool}     // Items that are met, and whose group has not ended
        waiting: Array!{u32}      // The same ones, in the order of the walk
        path:    Array!{Visit}
        last:    u32
    }

    // Holds an item that the walk is in.
    struct Visit
    {
        item: u32
        step: Step     // Where the caller is in its links
    }
}

impl GroupWalk
{
    // Starts the walk of `count` items, none being met.
    mtd start(count: u64)
        where ends .number
        where ends .lowest
        where ends .isOpen
        where ends .waiting
        where ends .path
    {
        reset(ref .number, count, 0_u32)
        reset(ref .lowest, count, 0_u32)
        reset(ref .isOpen, count, false)
        .waiting.clear()
        .path.clear()
        .last = 0
    }

    mtd const isMet(item: u32)->bool => .number[item] != 0

    // Returns whether an item is met and can still be in the group of the current one.
    mtd const isOpen(item: u32)->bool => .isOpen[item]

    // Enters an item that is not met yet, which becomes the current one.
    mtd enter(item: u32, step: Step)
        where ends .waiting
        where ends .path
        where .path keeps step
    {
        .last         += 1
        .number[item] = .last
        .lowest[item] = .last
        .isOpen[item] = true
        .waiting.add(item)
        .path.add(Visit{item, step})
    }

    // Returns whether the walk left every item that it entered.
    mtd const isOver()->bool => .path.isEmpty()

    // Returns the current item, until the walk is over.
    #[Swag.Inline]
    mtd current()->*Visit
        where result from .path => .path.backPtr()

    // Notes that the current item leads to one that is met.
    mtd meet(item: u32)
    {
        if .isOpen[item]
        {
            let source = .path.back().item
            .lowest[source] = Math.min(.lowest[source], .number[item])
        }
    }

    // Leaves the current item, whose links are all followed. Returns the number of items of the group that ends with it,
    // or zero when it is in the group of an item before.
    //
    // The caller takes them with [[takeMember]].
    mtd leave()->u32
        where ends .path
    {
        let item = .path.popBack().item
        if .lowest[item] != .number[item]
        {
            let source = .path.back().item
            .lowest[source] = Math.min(.lowest[source], .lowest[item])
            return 0
        }

        var count = 1_u32
        while .waiting[.waiting.count - count] != item
        {
            count += 1
        }

        return count
    }

    // Returns an item of the group that ends, from the last one met: `index` is less than what [[leave]] gave.
    mtd const memberAt(index: u32)->u32 => .waiting[.waiting.count - 1 - index]

    // Takes an item out of the group that ends, from the last one met to the first one.
    mtd takeMember()->u32
        where ends .waiting
    {
        let item = .waiting.popBack()
        .isOpen[item] = false
        return item
    }
}
