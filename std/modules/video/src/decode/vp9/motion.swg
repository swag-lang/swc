#global #[Swag.StrictSafety]

//! Format: VP9 motion vector prediction.
//! Role: Searches the neighborhood and the preceding frame for the vectors a block may reuse.
//
#global namespace Vp9
#global internal

using Core.Math

// Where each block size looks for candidates, as column and row offsets in 8x8 cells.
private const CandidateOffsets: [13, 8, 2] s8 = [
    [[0, -1], [-1, 0], [-1, -1], [0, -2], [-2, 0], [-1, -2], [-2, -1], [-2, -2]],
    [[0, -1], [-1, 0], [-1, -1], [0, -2], [-2, 0], [-1, -2], [-2, -1], [-2, -2]],
    [[0, -1], [-1, 0], [-1, -1], [0, -2], [-2, 0], [-1, -2], [-2, -1], [-2, -2]],
    [[0, -1], [-1, 0], [-1, -1], [0, -2], [-2, 0], [-1, -2], [-2, -1], [-2, -2]],
    [[-1, 0], [0, -1], [-1, 1], [-1, -1], [-2, 0], [0, -2], [-1, -2], [-2, -1]],
    [[0, -1], [-1, 0], [1, -1], [-1, -1], [0, -2], [-2, 0], [-2, -1], [-1, -2]],
    [[0, -1], [-1, 0], [1, -1], [-1, 1], [-1, -1], [0, -3], [-3, 0], [-3, -3]],
    [[-1, 0], [0, -1], [-1, 2], [-1, -1], [1, -1], [-3, 0], [0, -3], [-3, -3]],
    [[0, -1], [-1, 0], [2, -1], [-1, -1], [-1, 1], [0, -3], [-3, 0], [-3, -3]],
    [[1, -1], [-1, 1], [2, -1], [-1, 2], [-1, -1], [0, -3], [-3, 0], [-3, -3]],
    [[-1, 0], [0, -1], [-1, 4], [2, -1], [-1, -1], [-3, 0], [0, -3], [-1, 2]],
    [[0, -1], [-1, 0], [4, -1], [-1, 2], [-1, -1], [0, -3], [-3, 0], [2, -1]],
    [[3, -1], [-1, 3], [4, -1], [-1, 4], [-1, -1], [0, -1], [-1, 0], [6, -1]]]

// The bounds of a tile and the blocks around the one being read.
struct MotionSearch
{
    #[Swag.View]
    grid: *BlockGrid
    #[Swag.View]
    previous:    maybe *BlockGrid     // The preceding frame, when its motion applies.
    signBias:    [4] bool
    firstColumn: u32
    endColumn:   u32
    column:      u32
    row:         u32
    size:        u8
}

private struct CandidateList
{
    vectors: [2] MotionVector
    count:   u32
    limit:   u32
}

impl CandidateList
{
    // Adds a vector the list does not hold yet and reports whether the search is over.
    #[Swag.Inline]
    mtd add(vector: MotionVector)->bool
    {
        if not .count
        {
            .vectors[0] = vector
            .count      = 1
            return .limit == 1
        }

        if vector.equals(.vectors[0])
        {
            return false
        }

        .vectors[1] = vector
        .count      = 2
        return true
    }

    // Adds the vectors a block holds for other references, reversed when they point the other way in time.
    mtd addOthers(block: *const BlockInfo, reference: s8, signBias: *const ([4] bool))->bool
    {
        if not block.isInter()
        {
            return false
        }

        let first  = block.vectors[3, 0]
        let second = block.vectors[3, 1]
        let bias   = (deref signBias)[reference]
        if block.references[0] != reference and
           .add((deref signBias)[block.references[0]] != bias ? first.negated() : first)
        {
            return true
        }

        return block.isCompound() and
               block.references[1] != reference and
               not second.equals(first) and
               .add((deref signBias)[block.references[1]] != bias ? second.negated() : second)
    }
}

impl MotionSearch
{
    // Returns the block at one of the eight neighbor positions, when the tile holds it.
    #[Swag.Inline]
    private mtd const neighbor(index: u32)->maybe *BlockInfo
    {
        let column = cast(s32, .column) + CandidateOffsets[.size, index, 0]
        let row    = cast(s32, .row) + CandidateOffsets[.size, index, 1]
        if column < cast(s32, .firstColumn) or
           column >= cast(s32, .endColumn) or
           row < 0 or
           row >= cast(s32, .grid.rows)
        {
            return null
        }

        return .grid.at(cast(u32, column), cast(u32, row))
    }

    // Selects the inter mode probabilities from the modes of the two nearest neighbors.
    mtd const modeContext()->u32
    {
        // Each neighbor weighs 9 for an intra block, 3 for a zero vector and 1 for a new one.
        const Weights  = [0_u32, 0, 3, 1]
        const Contexts = [2_u32, 3, 4, 1, 3, 0, 0, 0, 0, 5, 5, 0, 5, 0, 0, 0, 0, 0, 6]
        var sum: u32
        for index in 2_u32
        {
            let block = .neighbor(index)
            if block
            {
                sum += block.isInter() ? Weights[cast(u32, block.interMode)] : 9_u32
            }
        }

        return Contexts[sum]
    }

    private mtd const collect(reference: s8, quarter: s32, list: *CandidateList)
    {
        // The quarter of each nearest neighbor that touches a quarter of this block, by side.
        const Touching = [[2_u32, 1], [3_u32, 1], [2_u32, 3], [3_u32, 3]]
        var neighbors: [8] maybe *BlockInfo
        var found:     bool
        for index in 8_u32
        {
            let block = .neighbor(index)
            neighbors[index] = block
            if not block
            {
                continue
            }

            found = true
            let side = block.references[0] == reference ? 0_u32 : (block.references[1] == reference ? 1_u32 : 2_u32)
            if side == 2
            {
                continue
            }

            var source = 3_u32
            if index < 2 and quarter >= 0 and block.size < Size8x8
            {
                source = Touching[quarter][CandidateOffsets[.size, index, 0] ? 1_u32 : 0_u32]
            }

            if list.add(block.vectors[source, side])
            {
                return
            }
        }

        let previous = .previous
        let before   = previous ? previous.at(.column, .row) : null
        if before
        {
            let side = before.references[0] == reference ? 0_u32 : (before.references[1] == reference ? 1_u32 : 2_u32)
            if side < 2 and list.add(before.vectors[3, side])
            {
                return
            }
        }

        // Too few vectors point at this reference. Fall back on those of the other references.
        if found
        {
            for block in neighbors where block
            {
                if list.addOthers(block, reference, ref .signBias)
                {
                    return
                }
            }
        }

        if before
        {
            discard list.addOthers(before, reference, ref .signBias)
        }
    }

    // Finds the nearest vector for `reference`, and also the second nearest when `limit` is two.
    //
    // A missing vector is zero. `quarter` is the 4x4 quarter being read, or -1 for a whole block.
    mtd const find(reference: s8, quarter: s32, limit: u32)->[2] MotionVector
    {
        var list = CandidateList{limit: limit}
        .collect(reference, quarter, ref list)

        // Candidates stay within sixteen samples of the frame.
        const Border = 16_s32 * 8
        let left   = -cast(s32, .column * 64) - Border
        let top    = -cast(s32, .row * 64) - Border
        let right  = (cast(s32, .grid.columns) - cast(s32, .column + BlockColumns[.size])) * 64 + Border
        let bottom = (cast(s32, .grid.rows) - cast(s32, .row + BlockRows[.size])) * 64 + Border
        for ref vector in list.vectors
        {
            vector.row    = cast(s16, clamp(cast(s32, vector.row), top, bottom))
            vector.column = cast(s16, clamp(cast(s32, vector.column), left, right))
        }

        return list.vectors
    }
}

// Vectors only keep their last bit when the frame allows it and they are short.
#[Swag.Inline]
func usesHighPrecision(vector: MotionVector, allowed: bool)->bool
{
    return allowed and abs(cast(s32, vector.row)) < 64 and abs(cast(s32, vector.column)) < 64
}

func lowerPrecision(vector: MotionVector, allowed: bool)->MotionVector
{
    if usesHighPrecision(vector, allowed)
    {
        return vector
    }

    // Odd components move one step toward zero.
    #[Swag.Inline]
    func even(value: s16)->s16 => value & 1 ? (value > 0 ? value - 1 : value + 1) : value

    return {row: even(vector.row), column: even(vector.column)}
}
