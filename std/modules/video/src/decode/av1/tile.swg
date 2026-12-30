//! Format: AV1 tiles.
//! Role: Walks the partition tree of a tile and decodes its blocks in order.
//
#global namespace Av1
#global internal

using Core, Core.Errors, Core.Math

enum MotionKind: u8
{
    Simple
    Overlapped     // Blends with the predictions of the neighbors.
    Warped
}

// How a block joins two predictions.
enum CompoundKind: u8
{
    Average
    Distance
    Wedge
    Difference
}

// What only the decoding of one block needs.
struct BlockState
{
    column:           u32     // In 4x4 cells.
    row:              u32
    columns:          u32     // The whole size, which can exceed the frame.
    rows:             u32
    knownColumns:     u32     // The part inside of the frame.
    knownRows:        u32
    size:             u8
    info:             *BlockInfo
    above:            maybe *BlockInfo     // The neighbors inside of the tile.
    left:             maybe *BlockInfo
    hasChroma:        bool
    aboveChroma:      maybe *BlockInfo     // The neighbors of its chroma, which can cover several luma blocks.
    leftChroma:       maybe *BlockInfo
    lossless:         bool
    intraCopy:        bool
    chromaMode:       u8
    angleDelta:       s8
    chromaAngleDelta: s8
    recursive:        bool
    recursiveMode:    u8
    alphas:           [2] s32     // How much of the luma detail each chroma plane takes.
    transform:        TransformSize
    motionKind:       MotionKind
    interIntra:       bool
    interIntraMode:   u8
    compound:         CompoundKind
    usesWedge:        bool
    wedge:            u32
    invertsMask:      bool
}

// The largest plane sides a superblock covers, with one more cell on both sides.
private const DecodedRows = 34_u32

// Decodes one tile at a time. Workers share the frame only, so tiles run together.
struct Tile
{
    state:   *FrameState
    reader:  SymbolReader
    symbols: SymbolTables
    search:  MotionSearch
    block:   BlockState

    // Contexts above cover the frame by cell, those on the left one superblock.
    aboveTransforms:   Array!{u8}     // The width of the transform above, in cells.
    leftTransforms:    [32] u8
    aboveCoefficients: [3] Array!{u8}     // The sum of the levels up to 63, with the sign of the first one in bits 6 and 7.
    leftCoefficients:  [3, 32] u8
    abovePredicted:    Array!{u8}     // Whether the segment came from the preceding map.
    leftPredicted:     [32] u8
    abovePalettes:     [2] Array!{#type [8] u16}
    leftPalettes:      [2, 32] [8] u16
    decoded:           [3, DecodedRows] u64     // The cells around and in the superblock, from one before it.
    readsDeltas:       bool
    quantizer:         u32
    filterDeltas:      [4] s8
    factors:           [8, 3, 2] u32     // By segment, plane and whether the frequency is not zero.
    wienerReference:   [3] WienerFilter
    guidedReference:   [3, 2] s8
    palettes:          [3, 8] u16
    colorMaps:         [2, 4096] u8             // Indices of luma, then chroma, 64 a row.
    transformKinds:    [1024] TransformType     // Of luma in the block, 32 a row.
    coefficients:      [1024] s32               // Zero between two transforms.
    levels:            [1296] u8
    tokens:            [1024] u32
    scratch:           PredictionScratch
}

impl Tile
{
    // Prepares a worker for the tiles of a frame.
    mtd prepare(state: *FrameState)
        where .search.state keeps state
        where .state keeps state
        where ends .abovePalettes
    {
        let columns = cast(u64, (state.header.columns + 63) & ~31_u32)
        .state        = state
        .search.state = state
        .aboveTransforms.resize(columns)
        .abovePredicted.resize(columns)
        for plane in 3_u32
        {
            .aboveCoefficients[plane].resize(columns)
        }

        if state.header.screenContentTools
        {
            .abovePalettes[0].resize(columns)
            .abovePalettes[1].resize(columns)
        }
    }

    // Decodes a tile whose symbols fill `bytes`.
    mtd decode(bytes: [..] const u8, tileColumn, tileRow: u32) fail
        where .reader.bytes keeps bytes
    {
        let state  = .state
        let header = ref state.header
        let search = ref .search
        search.firstColumn = header.tiles.columns[tileColumn]
        search.endColumn   = header.tiles.columns[tileColumn + 1]
        search.firstRow    = header.tiles.rows[tileRow]
        search.endRow      = header.tiles.rows[tileRow + 1]
        .symbols           = state.tileSymbols
        .reader            = startSymbolReader(bytes, header.freezesSymbols)
        .quantizer         = header.quantization.baseIndex
        .filterDeltas      = [0, 0, 0, 0]
        .updateFactors()
        for plane in 3_u32
        {
            .wienerReference[plane]    = {[3, -7, 15], [3, -7, 15]}
            .guidedReference[plane, 0] = -32
            .guidedReference[plane, 1] = 31
        }

        let columns = search.endColumn - search.firstColumn
        Memory.set(.aboveTransforms.storage() + search.firstColumn, 16, columns)
        Memory.set(.abovePredicted.storage() + search.firstColumn, 0, columns)
        for plane in state.planeCount()
        {
            let shift = plane ? state.sequence.shiftX : 0
            Memory.set(.aboveCoefficients[plane].storage() + (search.firstColumn >> shift), 0, columns >> shift)
        }

        let size = state.sequence.largeSuperblocks ? Block128x128 : Block64x64
        let side = 1_u32 << BlockColumnsLog2[size]
        var row  = search.firstRow
        while row < search.endRow
        {
            Memory.set(ref .leftTransforms[0], 16, 32)
            Memory.set(ref .leftPredicted[0], 0, 32)
            Memory.set(ref .leftCoefficients[0, 0], 0, 96)
            var column = search.firstColumn
            while column < search.endColumn
            {
                .readsDeltas = header.quantizerDeltas
                .clearDecoded(column, row, side)
                .readRestorationUnits(column, row, side)
                try .readPartition(column, row, size)
                column += side
            }

            row += side
        }

        try .reader.finish()
    }

    // Declares what surrounds a superblock as decoded, as far as the tile goes.
    private mtd clearDecoded(column, row, side: u32)
    {
        let state = .state
        for plane in state.planeCount()
        {
            let shiftX  = plane ? state.sequence.shiftX : 0
            let shiftY  = plane ? state.sequence.shiftY : 0
            let columns = min(side >> shiftX, ((.search.endColumn - column) >> shiftX) - 1) + 2
            let rows    = min(side >> shiftY, (.search.endRow - row) >> shiftY)
            .decoded[plane, 0] = (1_u64 << columns) - 1
            for line in 1_u32 until DecodedRows
            {
                .decoded[plane, line] = cast(u64, line <= rows)
            }
        }
    }

    // Declares a part of a plane as decoded, in cells.
    #[Swag.Inline]
    mtd markDecoded(plane, column, row, columns, rows: u32)
    {
        let shiftX = plane ? .state.sequence.shiftX : 0
        let shiftY = plane ? .state.sequence.shiftY : 0
        let mask   = .state.sequence.largeSuperblocks ? 31_u32 : 15_u32
        let first  = column & (mask >> shiftX)
        let top    = row & (mask >> shiftY)
        let bits   = ((1_u64 << columns) - 1) << (first + 1)
        for line in top + 1 until top + 1 + rows
        {
            .decoded[plane, line] |= bits
        }
    }

    // Whether the cells above on the right and below on the left of a block are decoded.
    #[Swag.Inline]
    mtd const isDecodedBeside(plane, column, row, columns: u32)->bool
    {
        let shiftX = plane ? .state.sequence.shiftX : 0
        let shiftY = plane ? .state.sequence.shiftY : 0
        let mask   = .state.sequence.largeSuperblocks ? 31_u32 : 15_u32
        return (.decoded[plane, row & (mask >> shiftY)] >> ((column & (mask >> shiftX)) + columns + 1)) & 1 != 0
    }

    #[Swag.Inline]
    mtd const isDecodedBelow(plane, column, row, rows: u32)->bool
    {
        let shiftX = plane ? .state.sequence.shiftX : 0
        let shiftY = plane ? .state.sequence.shiftY : 0
        let mask   = .state.sequence.largeSuperblocks ? 31_u32 : 15_u32
        return (.decoded[plane, (row & (mask >> shiftY)) + rows + 1] >> (column & (mask >> shiftX))) & 1 != 0
    }

    private mtd readPartitionKind(column, row: u32, size: u8, hasColumns, hasRows: bool)->Partition
    {
        const Kinds = [Partition.None, .Horizontal, .Vertical, .Split, .HorizontalA, .HorizontalB, .VerticalA, .VerticalB, .Horizontal4, .Vertical4]
        if not hasColumns and not hasRows
        {
            return .Split
        }

        let state          = .state
        let side           = cast(u32, BlockColumnsLog2[size])
        let above          = row > .search.firstRow and BlockColumnsLog2[state.grid.at(column, row - 1).size] < side
        let left           = column > .search.firstColumn and BlockRowsLog2[state.grid.at(column - 1, row).size] < side
        let context        = cast(u32, left) * 2 + cast(u32, above)
        let modes          = ref .symbols.modes
        var table: [*] u16 = ref modes.partition8[context, 0]
        var count          = 4_u32
        switch side
        {
        case 1:
            break

        case 2:
            table = ref modes.partition16[context, 0]
            count = 10

        case 3:
            table = ref modes.partition32[context, 0]
            count = 10

        case 4:
            table = ref modes.partition64[context, 0]
            count = 10

        default:
            table = ref modes.partition128[context, 0]
            count = 8
        }

        if hasColumns and hasRows
        {
            return Kinds[.reader.read(table, count)]
        }

        // Past an edge of the frame, only the partitions that divide the block there can split it.
        let divides = hasColumns ? [Partition.Vertical, .Split, .HorizontalA, .VerticalA, .VerticalB, .Vertical4] :
                      [Partition.Horizontal, .Split, .HorizontalA, .HorizontalB, .VerticalA, .Horizontal4]
        var chance: u32
        for kind in divides
        {
            let index = cast(u32, kind)
            if index < count
            {
                let before = index ? cast(u32, table[index - 1]) : 32768
                chance += before - (index + 1 < count ? cast(u32, table[index]) : 0)
            }
        }

        return .reader.fixed(chance) ? .Split : (hasColumns ? .Horizontal : .Vertical)
    }

    private mtd readPartition(column, row: u32, size: u8) fail
    {
        let header = ref .state.header
        if column >= header.columns or row >= header.rows
        {
            return
        }

        if size == Block4x4
        {
            try .decodeBlock(column, row, size)
            return
        }

        let half       = 1_u32 << (BlockColumnsLog2[size] - 1)
        let quarter    = half >> 1
        let hasColumns = column + half < header.columns
        let hasRows    = row + half < header.rows
        let kind       = .readPartitionKind(column, row, size, hasColumns, hasRows)
        let part       = partitionedSize(size, kind)
        let split      = partitionedSize(size, .Split)
        if part == NoBlock or planeBlockSize(part, .state.sequence.shiftX, .state.sequence.shiftY) == NoBlock
        {
            fail InvalidFormatError{"AV1 block has no valid shape for the chroma sampling"}
        }

        switch kind
        {
        case .None:
            try .decodeBlock(column, row, part)

        case .Horizontal:
            try .decodeBlock(column, row, part)
            if hasRows
            {
                try .decodeBlock(column, row + half, part)
            }

        case .Vertical:
            try .decodeBlock(column, row, part)
            if hasColumns
            {
                try .decodeBlock(column + half, row, part)
            }

        case .Split:
            try .readPartition(column, row, part)
            try .readPartition(column + half, row, part)
            try .readPartition(column, row + half, part)
            try .readPartition(column + half, row + half, part)

        case .HorizontalA:
            try .decodeBlock(column, row, split)
            try .decodeBlock(column + half, row, split)
            try .decodeBlock(column, row + half, part)

        case .HorizontalB:
            try .decodeBlock(column, row, part)
            try .decodeBlock(column, row + half, split)
            try .decodeBlock(column + half, row + half, split)

        case .VerticalA:
            try .decodeBlock(column, row, split)
            try .decodeBlock(column, row + half, split)
            try .decodeBlock(column + half, row, part)

        case .VerticalB:
            try .decodeBlock(column, row, part)
            try .decodeBlock(column + half, row, split)
            try .decodeBlock(column + half, row + half, split)

        case .Horizontal4:
            for index in 4_u32 where row + quarter * index < header.rows
            {
                try .decodeBlock(column, row + quarter * index, part)
            }

        case .Vertical4:
            for index in 4_u32 where column + quarter * index < header.columns
            {
                try .decodeBlock(column + quarter * index, row, part)
            }
        }
    }

    private mtd decodeBlock(column, row: u32, size: u8) fail
    {
        let state    = .state
        let grid     = ref state.grid
        let sequence = ref state.sequence
        let search   = ref .search
        let columns  = 1_u32 << BlockColumnsLog2[size]
        let rows     = 1_u32 << BlockRowsLog2[size]

        // Blocks take the number of their first cell, so tiles need no common count.
        let number = cast(u32, row * grid.columns + column + 1)
        let info   = grid.blocks.storage() + number
        deref info = {size: size, references: [IntraReference, NoReference]}

        let block = ref .block
        deref block = {
            column: column,
            row: row,
            columns: columns,
            rows: rows,
            knownColumns: min(columns, state.header.columns - column),
            knownRows: min(rows, state.header.rows - row),
            size: size,
            info: info}
        let hasAbove = row > search.firstRow
        let hasLeft  = column > search.firstColumn
        block.above     = hasAbove ? grid.at(column, row - 1) : null
        block.left      = hasLeft ? grid.at(column - 1, row) : null
        block.hasChroma = not sequence.monochrome and
                          (rows > 1 or not sequence.shiftY or (row & 1) != 0) and
                          (columns > 1 or not sequence.shiftX or (column & 1) != 0)
        if block.hasChroma
        {
            // Chroma of the smallest blocks starts one cell earlier, and its neighbors past that.
            let back = sequence.shiftY and rows == 1 ? 1_u32 : 0_u32
            let side = sequence.shiftX and columns == 1 ? 1_u32 : 0_u32
            if row - back > search.firstRow
            {
                block.aboveChroma = grid.at(column | sequence.shiftX, row - back - 1)
            }

            if column - side > search.firstColumn
            {
                block.leftChroma = grid.at(column - side - 1, row | sequence.shiftY)
            }
        }

        for line in block.knownRows
        {
            let cells = grid.cells.storage() + cast(u64, row + line) * grid.columns + column
            for index in block.knownColumns
            {
                cells[index] = number
            }
        }

        if state.header.isIntra()
        {
            try .readIntraFrameModes()
        }
        else
        {
            try .readInterFrameModes()
        }

        info.filterDeltas = .filterDeltas
        if info.paletteSizes[0] or info.paletteSizes[1]
        {
            .readColorMaps()
        }

        .readTransforms()
        if sequence.bitDepth == 8
        {
            try .reconstruct!{u8}()
        }
        else
        {
            try .reconstruct!{u16}()
        }
    }
}
