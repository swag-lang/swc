#global #[Swag.StrictSafety]
//! Format: AV1 blocks.
//! Role: Describes the shapes of blocks and keeps the ones of a frame for their neighbors and its filters.
//
#global namespace Av1
#global internal

using Core, Core.Math

// Block sizes are numbered as in the format: up from 4x4 to 128x128, then the ones four times as long as wide.
const Block4x4     = 0_u8
const Block4x8     = 1_u8
const Block8x4     = 2_u8
const Block8x8     = 3_u8
const Block8x16    = 4_u8
const Block16x8    = 5_u8
const Block16x16   = 6_u8
const Block16x32   = 7_u8
const Block32x16   = 8_u8
const Block32x32   = 9_u8
const Block32x64   = 10_u8
const Block64x32   = 11_u8
const Block64x64   = 12_u8
const Block64x128  = 13_u8
const Block128x64  = 14_u8
const Block128x128 = 15_u8
const Block4x16    = 16_u8
const Block16x4    = 17_u8
const Block8x32    = 18_u8
const Block32x8    = 19_u8
const Block16x64   = 20_u8
const Block64x16   = 21_u8
const NoBlock      = 255_u8

// The sides of blocks, in units of four samples.
const BlockColumnsLog2: [22] u8 = [0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5, 5, 0, 2, 1, 3, 2, 4]
const BlockRowsLog2:    [22] u8 = [0, 1, 0, 1, 2, 1, 2, 3, 2, 3, 4, 3, 4, 5, 4, 5, 2, 0, 3, 1, 4, 2]

// Groups of block sizes that share the tables of some choices.
const SizeGroups: [22] u8 = [0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 3, 3, 3, 3, 0, 0, 1, 1, 2, 2]

const LargestTransforms: [22] TransformSize = [
    .Size4x4, .Size4x8, .Size8x4, .Size8x8, .Size8x16, .Size16x8, .Size16x16, .Size16x32, .Size32x16, .Size32x32, .Size32x64,
    .Size64x32, .Size64x64, .Size64x64, .Size64x64, .Size64x64, .Size4x16, .Size16x4, .Size8x32, .Size32x8, .Size16x64, .Size64x16]

// The transforms one split makes. A long one first gives up its excess length.
const SplitTransforms: [19] TransformSize = [
    .Size4x4, .Size4x4, .Size8x8, .Size16x16, .Size32x32, .Size4x4, .Size4x4, .Size8x8, .Size8x8, .Size16x16, .Size16x16,
    .Size32x32, .Size32x32, .Size4x8, .Size8x4, .Size8x16, .Size16x8, .Size16x32, .Size32x16]

enum Partition: u32
{
    None
    Horizontal
    Vertical
    Split
    HorizontalA     // Two squares above a row.
    HorizontalB     // A row above two squares.
    VerticalA
    VerticalB
    Horizontal4
    Vertical4
}

// The prediction of a block. Intra modes come first, then those of one reference, then those of two.
const ChromaFromLuma       = 13_u8
const NearestMotion        = 13_u8
const NearMotion           = 14_u8
const GlobalMotionMode     = 15_u8
const NewMotion            = 16_u8
const NearestNearestMotion = 17_u8
const NearNearMotion       = 18_u8
const NearestNewMotion     = 19_u8
const NewNearestMotion     = 20_u8
const NearNewMotion        = 21_u8
const NewNearMotion        = 22_u8
const GlobalGlobalMotion   = 23_u8
const NewNewMotion         = 24_u8

// A displacement in eighths of a luma sample.
struct MotionVector
{
    row:    s16
    column: s16
}

impl MotionVector
{
    #[Swag.Inline]
    mtd const isZero()->bool => not .row and not .column

    #[Swag.Inline]
    mtd const matches(other: MotionVector)->bool => .row == other.row and .column == other.column

    #[Swag.Inline]
    mtd const opposite()->MotionVector => {-.row, -.column}
}

// What the neighbors of a block, the next frames and the filters need from it.
struct BlockInfo
{
    size:          u8
    mode:          u8
    references:    [2] s8
    motion:        [2] MotionVector
    interpolation: [2] u8     // Down the columns, then along the rows.
    segment:       u8
    skip:          bool     // No residual.
    skipMode:      bool
    isInter:       bool       // Copies from the current frame count too.
    paletteSizes:  [2] u8     // Luma, then chroma.
    compoundGroup: u8
    compoundIndex: u8
    chromaSmooth:  bool     // The chroma mode is a smooth one.
    filterDeltas:  [4] s8
}

impl BlockInfo
{
    #[Swag.Inline]
    mtd const columns()->u32 => 1_u32 << BlockColumnsLog2[.size]

    #[Swag.Inline]
    mtd const rows()->u32 => 1_u32 << BlockRowsLog2[.size]

    #[Swag.Inline]
    mtd const usesReferences()->bool => .references[0] > IntraReference

    #[Swag.Inline]
    mtd const isCompound()->bool => .references[1] > IntraReference
}

// Returns the size of a block of `columnsLog2` by `rowsLog2` units of four samples.
func blockSize(columnsLog2, rowsLog2: u32)->u8
{
    const Sizes: [6, 6] u8 = [     // By rows, then columns.
                                   [Block4x4, Block8x4, Block16x4, NoBlock, NoBlock, NoBlock],
                                   [Block4x8, Block8x8, Block16x8, Block32x8, NoBlock, NoBlock],
                                   [Block4x16, Block8x16, Block16x16, Block32x16, Block64x16, NoBlock],
                                   [NoBlock, Block8x32, Block16x32, Block32x32, Block64x32, NoBlock],
                                   [NoBlock, NoBlock, Block16x64, Block32x64, Block64x64, Block128x64],
                                   [NoBlock, NoBlock, NoBlock, NoBlock, Block64x128, Block128x128]]
    return Sizes[rowsLog2, columnsLog2]
}

// Returns the size a block takes in a plane that divides its sides, or [[NoBlock]] when it has none.
func planeBlockSize(size: u8, shiftX, shiftY: u32)->u8
{
    let columns = cast(u32, BlockColumnsLog2[size])
    let rows    = cast(u32, BlockRowsLog2[size])
    let taller  = shiftX and not shiftY and rows > columns
    let wider   = shiftY and not shiftX and columns > rows
    if taller or wider
    {
        return NoBlock
    }

    return blockSize(columns - min(columns, shiftX), rows - min(rows, shiftY))
}

// The size of the largest blocks a partition makes from a square one.
func partitionedSize(size: u8, partition: Partition)->u8
{
    let side = cast(u32, BlockColumnsLog2[size])
    switch partition
    {
    case .None:                                   return size
    case .Horizontal, .HorizontalA, .HorizontalB: return blockSize(side, side - 1)
    case .Vertical, .VerticalA, .VerticalB:       return blockSize(side - 1, side)
    case .Split:                                  return blockSize(side - 1, side - 1)
    case .Horizontal4:                            return blockSize(side, side - 2)
    case .Vertical4:                              return blockSize(side - 2, side)
    }
}

// Returns the size of a transform of `widthLog2` by `heightLog2`, which one in the format has.
func transformSize(widthLog2, heightLog2: u32)->TransformSize
{
    const Sizes: [5, 5] TransformSize = [     // By height, then width.
                                              [.Size4x4, .Size8x4, .Size16x4, .Size4x4, .Size4x4],
                                              [.Size4x8, .Size8x8, .Size16x8, .Size32x8, .Size4x4],
                                              [.Size4x16, .Size8x16, .Size16x16, .Size32x16, .Size64x16],
                                              [.Size4x4, .Size8x32, .Size16x32, .Size32x32, .Size64x32],
                                              [.Size4x4, .Size4x4, .Size16x64, .Size32x64, .Size64x64]]
    return Sizes[heightLog2 - 2, widthLog2 - 2]
}

// The blocks of a frame. Each 4x4 cell holds the number of its block, or zero before it is decoded.
struct BlockGrid
{
    cells:   Array!{u32}
    blocks:  Array!{BlockInfo}
    columns: u32
    rows:    u32
}

impl BlockGrid
{
    mtd resize(columns, rows: u32)
        where ends .blocks
        where ends .cells
    {
        let count = cast(u64, columns) * rows
        .columns = columns
        .rows    = rows
        .cells.resize(count)
        .cells.clear()
        .cells.resize(count)
        .blocks.resize(count + 1)
    }

    #[Swag.Inline]
    mtd at(column, row: u32)->*BlockInfo
        where lends me
    {
        return ref .blocks[.cells[cast(u64, row) * .columns + column]]
    }

    // Returns the block that covers a cell, for code that only reads it.
    #[Swag.Inline]
    mtd const readAt(column, row: u32)->*const BlockInfo
        where lends me
    {
        return ref .blocks[.cells[cast(u64, row) * .columns + column]]
    }

    #[Swag.Inline]
    mtd isDecoded(column, row: u32)->bool => .cells[cast(u64, row) * .columns + column] != 0
}
