#global #[Swag.StrictSafety]
using Core

// Dense iteration over active resources, indexed by their stable catalog slots.
internal struct StreamingIndices
{
    items:     Array!{u32}
    positions: Array!{u32}     // One-based position in `items`; zero means inactive.
    revision:  u64             // Changes whenever the dense list may be reordered.
}

internal impl StreamingIndices
{
    mtd add(index: u32)
        where ends .items
        where ends .positions
    {
        if index >= .positions.count
        {
            .positions.resize(cast(u64, index) + 1)
        }

        .items.add(index)
        .positions[index] = cast(u32, .items.count)
        .revision         += 1
    }

    mtd remove(index: u32)
        where ends .items
    {
        let position = .positions[index]
        let last     = .items.popBack()
        if position <= .items.count
        {
            .items[position - 1] = last
            .positions[last]     = position
        }

        .positions[index] = 0
        .revision         += 1
    }

    mtd clear()
        where ends .items
        where ends .positions
    {
        .items.clear()
        .positions.clear()
        .revision += 1
    }
}
