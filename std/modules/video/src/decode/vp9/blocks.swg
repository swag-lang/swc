#global #[Swag.StrictSafety]

//! Format: VP9 block geometry and per-block coding choices.
//! Role: Records what each block coded, for the contexts, motion candidates and loop filter that read it back.
//
#global namespace Vp9
#global internal

using Core

enum Partition
{
    None
    Horizontal
    Vertical
    Split
}

enum IntraMode: u8
{
    Dc
    Vertical
    Horizontal
    D45
    D135
    D117
    D153
    D207
    D63
    TrueMotion
}

enum InterMode: u8
{
    Nearest
    Near
    Zero
    New
}

// References in the order the bitstream numbers them.
const IntraReference  = 0_s8
const LastReference   = 1_s8
const GoldenReference = 2_s8
const AltReference    = 3_s8
const NoReference     = -1_s8

// Blocks come in thirteen sizes: 4x4, 4x8, 8x4, 8x8, 8x16, 16x8 and so on up to 64x64. The tables below
// are indexed by that size. Sizes under `Size8x8` divide one 8x8 cell.
const Size8x8          = 3_u8
const BlockColumns     = [1_u8, 1, 1, 1, 1, 2, 2, 2, 4, 4, 4, 8, 8]     // Width in 8x8 cells.
const BlockRows        = [1_u8, 1, 1, 1, 2, 1, 2, 4, 2, 4, 8, 4, 8]     // Height in 8x8 cells.
const LargestTransform = [0_u8, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 3]

// Marks a block size whose chroma would be four times longer on one side, which the format excludes.
const NoChromaTransform = 0xFF_u8

// Returns the largest chroma transform of each block size when the given shifts divide the chroma sides.
func largestChromaTransforms(shiftX, shiftY: u32)->[13] u8
{
    var result: #returntype
    for size in cast(u32, Size8x8) until 13
    {
        // In 4x4 units.
        let width    = (cast(u32, BlockColumns[size]) * 2) >> shiftX
        let height   = (cast(u32, BlockRows[size]) * 2) >> shiftY
        let shorter  = Math.min(width, height)
        let excluded = Math.max(width, height) == 4 * shorter
        result[size] = excluded ? NoChromaTransform : cast(u8, Math.min(Swag.trailingZeros(shorter), 3_u32))
    }

    return result
}

// The size of the blocks that `partition` makes out of a square of `level`, zero for 8x8 through three for 64x64.
#[Swag.Inline]
func partitionedSize(level: u32, partition: Partition)->u8
{
    return cast(u8, Size8x8 + 3 * level - cast(u32, partition))
}

struct MotionVector
{
    row:    s16     // In eighths of a sample.
    column: s16
}

impl MotionVector
{
    #[Swag.Inline]
    mtd const negated()->MotionVector => {row: -.row, column: -.column}

    #[Swag.Inline]
    mtd const equals(other: MotionVector)->bool => .row == other.row and .column == other.column
}

struct BlockInfo
{
    // The motion of each 4x4 quarter for both references. Blocks of 8x8 and up repeat one motion, and
    // the last quarter stands for the block wherever a single vector is needed.
    vectors:          [4, 2] MotionVector
    intraModes:       [4] IntraMode
    chromaMode:       IntraMode
    interMode:        InterMode
    references:       [2] s8
    interpolation:    Interpolation
    size:             u8
    transform:        u8
    chromaTransform:  u8
    segment:          u8
    segmentPredicted: bool
    skip:             bool
    filterLevel:      u8
}

impl BlockInfo
{
    #[Swag.Inline]
    mtd const isInter()->bool => .references[0] > IntraReference

    #[Swag.Inline]
    mtd const isCompound()->bool => .references[1] > IntraReference
}

// The blocks of one frame. Every 8x8 cell names the cell that holds the record of its block.
struct BlockGrid
{
    columns: u32
    rows:    u32
    infos:   Array!{BlockInfo}
    owners:  Array!{u32}
}

impl BlockGrid
{
    mtd resize(columns, rows: u32)
        where ends .infos
        where ends .owners
    {
        .columns = columns
        .rows    = rows
        let count = cast(u64, columns) * rows
        if .infos.count != count
        {
            .infos.resize(count)
            .owners.resize(count)
        }
    }

    #[Swag.Inline]
    mtd at(column, row: u32)->*BlockInfo
    {
        return ref .infos[.owners[row * .columns + column]]
    }

    #[Swag.Inline]
    mtd const cellAt(column, row: u32)->*const BlockInfo
    {
        return ref .infos[.owners[row * .columns + column]]
    }

    // Claims the visible cells of a block and returns its record.
    mtd place(column, row, columns, rows: u32)->*BlockInfo
    {
        let first = row * .columns + column
        var line  = cast(u64, first)
        for _ in rows
        {
            Slice.fill(.owners[line until line + columns], first)
            line += .columns
        }

        return ref .infos[first]
    }
}
