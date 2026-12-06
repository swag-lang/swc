//! Role: Records VP9 intra filter edges on the 4x4 sample grid.
//
#global namespace Vp9
#global internal

using Core

const LoopWidthMask    = 3_u8
const LoopSegmentShift = 2_u32

enum LoopWidth: u8
{
    None
    Four
    Eight
    Sixteen
}

private func loopEdgeWidth(transformSize, coordinate, end: u32, chroma: bool)->LoopWidth
{
    // A clipped chroma transform can leave only four samples on the far side.
    if transformSize >= 2 and (not chroma or end - coordinate >= 2)
    {
        return .Sixteen
    }

    return transformSize or (coordinate % 8 == 0) ? .Eight : .Four
}

struct LoopEdgeGrid
{
    columns:    u32
    rows:       u32
    vertical:   Array!{u8}
    horizontal: Array!{u8}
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

    mtd recordBlock!{PerSegment: bool}(x, y, columns, rows, transform: u32, chroma: bool)
    {
        let transformSize = PerSegment ? transform & LoopWidthMask : transform
        let segment       = PerSegment ? cast(u8, transform & ~cast(u32, LoopWidthMask)) : 0_u8
        Swag.assert(transformSize <= 3)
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
            let size  = cast(u8, loopEdgeWidth(transformSize, edgeX, .columns, chroma)) | segment
            for row in y until y + height
            {
                .vertical[row * .columns + edgeX] = size
            }
        }

        for row in (height + step - 1) / step
        {
            let edgeY = y + cast(u32, row) * step
            let size  = cast(u8, loopEdgeWidth(transformSize, edgeY, .rows, chroma)) | segment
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
