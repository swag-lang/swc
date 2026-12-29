#global namespace Streaming

using Swag, Core

// A page-aligned block of a staging arena; the zero value holds nothing.
struct StagingBlock
{
    memory:   maybe [*] u8
    capacity: u64
}

impl StagingBlock
{
    // Returns the first `count` bytes of the block.
    mtd const bytes(count: u64)->[..] u8
    {
        Swag.assert(count <= .capacity)
        return Swag.makeSlice(unwrap .memory, count)
    }
}

// The staging memory of a loader: page-aligned blocks in size classes, kept once used so that the
// next reads land in memory already mapped.
//
// A fresh buffer per read costs a page fault for each page it receives, which costs more than
// copying a cached range. Blocks round their size up by at most a quarter (whole pages up to
// 16 KiB, then four classes per doubling), are taken from the free list of their class, and
// return to it; `trim` releases free blocks to the system, largest first, so that the owner
// bounds what it keeps. Pages align every block for direct I/O. Not thread-safe: the loader
// calls it under its lock.
#[Swag.NoCopy]
struct StagingArena
{
    classes:   Array!{Array!{StagingBlock}}     // Free blocks of each class, most recently freed last.
    heldBytes: u64     // Bytes of every block allocated, in use or free.
    freeBytes: u64     // Bytes of the free blocks.
}

impl StagingArena
{
    const PageSize = 4096_u64

    // Releases every free block; blocks in use must have been given back.
    mtd opDrop()
    {
        .trim(0)
    }

    // Returns a block of at least `size` bytes, nonzero, reusing a free block of its class.
    mtd take(size: u64)->StagingBlock
    {
        Swag.assert(size != 0)
        let index = classOf(size)
        if index < .classes.count and .classes[index].count
        {
            let block = .classes[index].popBack()
            .freeBytes -= block.capacity
            return block
        }

        let capacity = capacityOf(index)
        .heldBytes += capacity
        return {cast([*] u8, Memory.alloc(capacity, alignment: cast(u32, PageSize))), capacity}
    }

    // Returns a block to the free list of its class. Giving the zero block does nothing.
    mtd give(block: StagingBlock)
        where .classes keeps block
        where ends .classes
    {
        if not block.memory
        {
            return
        }

        let index = classOf(block.capacity)
        while .classes.count <= index
        {
            .classes.add(Array!{StagingBlock}{})
        }

        .classes[index].add(block)
        .freeBytes += block.capacity
    }

    // Releases free blocks, largest first, until at most `keep` bytes of them remain.
    mtd trim(keep: u64)
    {
        var index = .classes.count
        while index and .freeBytes > keep
        {
            index -= 1
            let blocks = ref .classes[index]
            while blocks.count and .freeBytes > keep
            {
                let block = blocks.popBack()
                .freeBytes -= block.capacity
                .heldBytes -= block.capacity
                Memory.free(block.memory, block.capacity)
            }
        }
    }

    // Returns the space a staging block for `size` bytes will occupy.
    func capacityFor(size: u64)->u64 => capacityOf(classOf(Math.max(size, 1)))

    // Returns the class of a block of `size` bytes: one page each up to four pages, then four
    // classes per doubling.
    func classOf(size: u64)->u64
    {
        let pages = (size + PageSize - 1) / PageSize
        if pages <= 4
        {
            return pages - 1
        }

        let shift = 61 - Math.leadingZeros(pages - 1)
        return 4 + shift * 4 + ((pages - 1) >> shift) - 4
    }

    // Returns the bytes of a block of class `index`.
    func capacityOf(index: u64)->u64
    {
        if index < 4
        {
            return (index + 1) * PageSize
        }

        let shift = (index - 4) / 4
        let step  = (index - 4) % 4
        return ((5 + step) << shift) * PageSize
    }
}
