#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// Every size maps to a class of whole pages at most a quarter larger, and each class to itself.
#test
{
    const Page = Streaming.StagingArena.PageSize
    var size = 1_u64
    while size < 64 * 1024 * 1024
    {
        for delta in [0_u64, 1, Page - 1]
        {
            let wanted   = size + delta
            let index    = Streaming.StagingArena.classOf(wanted)
            let capacity = Streaming.StagingArena.capacityOf(index)
            let pages    = (wanted + Page - 1) / Page
            Swag.require(capacity % Page == 0 and capacity >= wanted)
            Swag.require(pages <= 4 or capacity / Page <= pages + pages / 4)
            Swag.require(Streaming.StagingArena.classOf(capacity) == index)
            Swag.require(index == 0 or Streaming.StagingArena.capacityOf(index - 1) < wanted)
        }

        size = size * 3 / 2 + 1
    }
}

// A block given back is taken again for the next size of its class, and trimming releases the
// free blocks largest first.
#test
{
    var arena: Streaming.StagingArena
    let small = arena.take(100)
    let large = arena.take(100 * 1024)
    Swag.require(small.capacity == 4096 and
                 large.capacity >= 100 * 1024 and
                 arena.heldBytes == small.capacity + large.capacity)
    Swag.require(cast(u64, small.memory) % 4096 == 0 and cast(u64, large.memory) % 4096 == 0)
    arena.give(small)
    arena.give(large)
    let again = arena.take(4000)
    Swag.require(again.memory == small.memory and arena.freeBytes == large.capacity)
    arena.give(again)
    arena.trim(4096)
    Swag.require(arena.freeBytes == 4096 and arena.heldBytes == 4096)
    arena.trim(0)
    Swag.require(arena.heldBytes == 0)
}
