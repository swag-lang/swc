//! Role: Writes JPEG 2000 packet bits and the two tag trees for a precinct.

#global namespace Jp2
#global #[Swag.StrictSafety]
#global private

using Swag, Core

internal struct PacketWriter
{
    bytes:     Array!{u8}
    value:     u8
    remaining: u32 = 8
}

internal impl PacketWriter
{
    #[Swag.Inline]
    mtd bit(value: bool)
        where ends .bytes
    {
        .remaining -= 1
        .value     |= cast(u8, value) << .remaining
        if not .remaining
        {
            .bytes.add(.value)
            .remaining = .value == 255 ? 7 : 8
            .value     = 0
        }
    }

    mtd field(value, count: u32)
        where ends .bytes
    {
        var bit = count
        while bit
        {
            bit -= 1
            .bit(((value >> bit) & 1) != 0)
        }
    }

    mtd finish()
        where ends .bytes
    {
        // If the last byte was FF, the zero byte also supplies its stuffed bit.
        if .remaining != 8
        {
            .bytes.add(.value)
        }
    }

    mtd passes(count: u32)
        where ends .bytes
    {
        if count == 1
        {
            .bit(false)
            return
        }

        if count == 2
        {
            .field(2, 2)
            return
        }

        if count <= 5
        {
            .field(12 + count - 3, 4)
            return
        }

        if count <= 36
        {
            .field(15, 4)
            .field(count - 6, 5)
            return
        }

        .field(511, 9)
        .field(count - 37, 7)
    }

    mtd segmentLength(bytes, passes: u32)
        where ends .bytes
    {
        let necessary = 32 - Math.leadingZeros(bytes)
        var width     = 3 + 31 - Math.leadingZeros(passes)
        while width < necessary
        {
            .bit(true)
            width += 1
        }

        .bit(false)
        .field(bytes, width)
    }
}

private struct TagWriteNode
{
    value: u32 = Swag.U32.Max
    low:   u32
    sent:  bool
}

internal struct WriteTagTree
{
    nodes:  Array!{TagWriteNode}
    offsets, widths: [16] u32
    levels: u32
}

internal impl WriteTagTree
{
    mtd init(values: [..] const u32, columns, rows: u32)
        where ends .nodes
    {
        var width  = columns
        var height = rows
        var count: u32
        while true
        {
            .offsets[.levels] = count
            .widths[.levels]  = width
            .levels           += 1
            count             += width * height
            if width == 1 and height == 1
            {
                break
            }

            width  = (width + 1) / 2
            height = (height + 1) / 2
        }

        .nodes.resize(count)
        for value, at in values
        {
            .nodes[at].value = value
        }

        width  = columns
        height = rows
        for level in 1 until .levels
        {
            let base      = .offsets[level - 1]
            let parent    = .offsets[level]
            let nextWidth = .widths[level]
            for y in height
            {
                for x in width
                {
                    let value = .nodes[base + y * width + x].value
                    let node  = ref .nodes[parent + (y / 2) * nextWidth + x / 2]
                    node.value = Math.min(node.value, value)
                }
            }

            width  = nextWidth
            height = (height + 1) / 2
        }
    }

    mtd writeBelow(writer: *PacketWriter, leaf, limit: u32)
        where ends writer.bytes
    {
        let x     = leaf % .widths[0]
        let y     = leaf / .widths[0]
        var low: u32
        var level = .levels
        while level
        {
            level -= 1
            let index = .offsets[level] + (y >> level) * .widths[level] + (x >> level)
            let node  = ref .nodes[index]
            low = Math.max(low, node.low)
            while low < limit and not node.sent
            {
                if low == node.value
                {
                    writer.bit(true)
                    node.sent = true
                }
                else
                {
                    writer.bit(false)
                    low += 1
                }
            }

            node.low = low
        }
    }
}
