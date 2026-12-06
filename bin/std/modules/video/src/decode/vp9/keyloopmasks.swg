//! Role: Records VP9 intra filter edges on the 4x4 sample grid.
//
#global namespace Vp9
#global internal

using Core

enum LoopWidth: u8
{
    None
    Four
    Eight
}

struct LoopEdgeGrid
{
    columns:    u32
    rows:       u32
    vertical:   Array!{LoopWidth}
    horizontal: Array!{LoopWidth}
}

impl LoopEdgeGrid
{
    mtd resize(columns, rows: u32)
    {
        .columns = columns
        .rows    = rows
        .vertical.resize(cast(u64, columns) * rows)
        .horizontal.resize(cast(u64, columns) * rows)
    }

    mtd recordBlock(x, y, columns, rows, transformSize: u32, chroma: bool)
    {
        Swag.assert(transformSize <= 1)
        var width  = columns
        var height = rows
        if chroma and not transformSize
        {
            // Subsampled four-sample edges are processed as eight-sample
            // groups using the top-left block's transform information.
            if (width == 1 and x & 1) or (height == 1 and y & 1)
            {
                return
            }

            width  += cast(u32, width == 1 and x + 1 < .columns)
            height += cast(u32, height == 1 and y + 1 < .rows)
        }

        let step = 1_u32 << transformSize
        for column in (width + step - 1) / step
        {
            let edgeX = x + cast(u32, column) * step
            let size  = transformSize or (edgeX % 8 == 0) ? LoopWidth.Eight : .Four
            for row in y until y + height
            {
                .vertical[row * .columns + edgeX] = size
            }
        }

        for row in (height + step - 1) / step
        {
            let edgeY = y + cast(u32, row) * step
            let size  = transformSize or (edgeY % 8 == 0) ? LoopWidth.Eight : .Four
            for column in x until x + width
            {
                .horizontal[edgeY * .columns + column] = size
            }
        }
    }
}

struct KeyLoopMasks
{
    luma:   LoopEdgeGrid
    chroma: LoopEdgeGrid
}
