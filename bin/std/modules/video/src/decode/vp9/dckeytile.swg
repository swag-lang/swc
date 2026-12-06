//! Format: VP9 lossless 8-bit 4:2:0 key pictures in one tile.
//! Supported: Pictures whose blocks all skip their residuals and use DC intra prediction.
//! Role: Walks the tile partition tree and reconstructs its prediction-only blocks.
//
#global namespace Vp9
#global internal

using Core, Core.Errors, Core.Math

private struct DcKeyTile
{
    reader:  RangeReader
    frame:   PlanarFrame
    above:   Array!{u32}
    left:    Array!{u32}
    columns: u32
    rows:    u32
}

impl DcKeyTile
{
    private mtd readBlock(column, row, log2Width, log2Height: u32, layout: const *KeyFrameLayout, updates: const *KeyProbabilityUpdates) fail
    {
        let hasAbove = row != 0
        let hasLeft  = column != 0

        // A visited neighbor has already been checked to be skipped DC.
        let neighbors = KeyBlockNeighbors{hasAbove: hasAbove, hasLeft: hasLeft, aboveSkip: hasAbove, leftSkip: hasLeft}
        let block     = try readKeyBlockModes(&.reader, log2Width, log2Height, layout, updates, &neighbors)
        if not block.skip
        {
            fail UnsupportedFormatError{"VP9 prediction-only reconstruction needs skipped residuals"}
        }

        if block.uvMode != .Dc or block.yModes != [[IntraMode.Dc, .Dc], [.Dc, .Dc]]
        {
            fail UnsupportedFormatError{"VP9 prediction-only reconstruction needs DC intra modes"}
        }

        let columns = min(.columns - column, 1_u32 << max(0, cast(s32, log2Width) - 3))
        let rows    = min(.rows - row, 1_u32 << max(0, cast(s32, log2Height) - 3))
        predictPlane(.frame.luma.storage(), .frame.strideLuma, column * 8, row * 8, columns * 8, rows * 8)
        predictPlane(.frame.chromaB.storage(), .frame.strideChroma, column * 4, row * 4, columns * 4, rows * 4)
        predictPlane(.frame.chromaR.storage(), .frame.strideChroma, column * 4, row * 4, columns * 4, rows * 4)

        for x in column until column + columns
        {
            .above[x] = log2Width
        }

        for y in row until row + rows
        {
            .left[y] = log2Height
        }
    }

    mtd readPartition(column, row, log2Size: u32, layout: const *KeyFrameLayout, updates: const *KeyProbabilityUpdates) fail
    {
        if column >= .columns or row >= .rows
        {
            return
        }

        let half      = (1_u32 << (log2Size - 3)) / 2
        let hasRight  = column + half < .columns
        let hasBottom = row + half < .rows
        let partition = try readKeyPartition(&.reader,
                                             log2Size,
                                             aboveSplit: row != 0 and .above[column] < log2Size,
                                             leftSplit: column != 0 and .left[row] < log2Size,
                                             hasRight: hasRight,
                                             hasBottom: hasBottom)
        if partition == .Split and half
        {
            try .readPartition(column, row, log2Size - 1, layout, updates)
            try .readPartition(column + half, row, log2Size - 1, layout, updates)
            try .readPartition(column, row + half, log2Size - 1, layout, updates)
            try .readPartition(column + half, row + half, log2Size - 1, layout, updates)
            return
        }

        let width  = log2Size - cast(u32, partition == .Vertical or partition == .Split)
        let height = log2Size - cast(u32, partition == .Horizontal or partition == .Split)
        try .readBlock(column, row, width, height, layout, updates)
        if half and partition == .Horizontal and hasBottom
        {
            try .readBlock(column, row + half, width, height, layout, updates)
        }
        else if half and partition == .Vertical and hasRight
        {
            try .readBlock(column + half, row, width, height, layout, updates)
        }
    }
}

private func predictPlane(data: [*] u8, stride, x, y, width, height: u32)
{
    // Lossless VP9 predicts each transform separately, even in a larger intra block.
    for row in height / 4
    {
        for column in width / 4
        {
            let px    = x + 4 * cast(u32, column)
            let py    = y + 4 * cast(u32, row)
            let dst   = data + cast(u64, py) * stride + px
            let above = Swag.makeSlice(cast(const [*] u8, py ? dst - stride : dst), py ? 4_u64 : 0_u64)
            var edge: [4] u8
            if px
            {
                for index in 4_u64
                {
                    edge[index] = (dst + stride * index - 1)[0]
                }
            }

            let left = Swag.makeSlice(cast(const [*] u8, edge.buffer), px ? 4_u64 : 0_u64)
            predictIntraDc8(dst, stride, 4, 4, above, left)
        }
    }
}

func decodeDcKeyPicture(bytes: const [..] u8)->PlanarFrame fail
{
    let layout = try parseKeyFrameLayout(bytes)
    let header = layout.header
    if header.profile != 0 or
       not layout.quantization.lossless or
       layout.loopFilter.level or
       layout.segmentation.enabled or
       layout.tileColumns != 1 or
       layout.tileRows != 1
    {
        fail UnsupportedFormatError{"VP9 prediction-only reconstruction needs one lossless 8-bit 4:2:0 tile without filtering or segmentation"}
    }

    if header.width > 4096 or header.height > 4096
    {
        fail UnsupportedFormatError{"VP9 prediction-only picture exceeds 4096 samples per dimension"}
    }

    if header.colorSpace == 4 or header.colorSpace == 6
    {
        fail UnsupportedFormatError{"VP9 prediction-only reconstruction does not support this color space"}
    }

    let compressedEnd = layout.compressedOffset + layout.compressedSize
    let updates       = try readKeyProbabilityUpdates(bytes[layout.compressedOffset until compressedEnd], lossless: true)
    var tile          = DcKeyTile{reader: (try startRangeReader(bytes[compressedEnd until bytes.count]))}
    tile.columns = (header.width + 7) / 8
    tile.rows    = (header.height + 7) / 8
    tile.above.resize(tile.columns)
    tile.left.resize(tile.rows)
    tile.frame.resize(cast(s32, tile.columns * 8), cast(s32, tile.rows * 8))
    tile.frame.studioRange = not header.fullRange
    tile.frame.matrix      = header.colorSpace == 2 ? .Bt709 : (header.colorSpace == 5 ? .Bt2020 : .Bt601)

    for row in (tile.rows + 7) / 8
    {
        for column in (tile.columns + 7) / 8
        {
            try tile.readPartition(cast(u32, column) * 8, cast(u32, row) * 8, 6, &layout, &updates)
        }
    }

    tile.frame.width  = cast(s32, header.width)
    tile.frame.height = cast(s32, header.height)
    return #move tile.frame
}
