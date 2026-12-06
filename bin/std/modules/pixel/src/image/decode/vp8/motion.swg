#global internal
#global namespace Vp8

using Core

// @LICENCE: BSD-3-Clause
// @ORIGIN: libvpx v1.15.0, vp8/common/entropymv.c and vp8/decoder/decodemv.c
// @MODIFIED: Expressed in quarter-sample units with explicit raster neighbors.
// @NOTICE: /bin/THIRDPARTY.md#libvpx

const IntraReference     = 0_u8
const LastReference      = 1_u8
const GoldenReference    = 2_u8
const AlternateReference = 3_u8

enum MotionMode
{
    Intra
    Intra4x4
    Zero
    Vector
    Split
}

// One displacement in quarter-luma-sample units, or eighth-sample chroma units.
struct MotionVector
{
    y: s32
    x: s32
}

impl MotionVector
{
    mtd const isZero()->bool => .y == 0 and .x == 0

    mtd const equals(other: MotionVector)->bool => .y == other.y and .x == other.x
}

struct MotionBlock
{
    reference: u8
    mode:      MotionMode
    vector:    MotionVector
    vectors:   [16] MotionVector
}

impl MotionBlock
{
    mtd const at(block: s32)->MotionVector => .mode == .Split ? .vectors[block] : .vector
}

const DefaultMotionProbabilities: [2] [19] u8 = [
    [162, 128, 225, 146, 172, 147, 214, 39, 156, 128, 129, 132, 75, 145, 178, 206, 239, 254, 254],
    [164, 128, 204, 170, 119, 235, 140, 230, 228, 128, 130, 130, 74, 148, 180, 203, 236, 254, 254]]

const MotionUpdateProbabilities: [2] [19] u8 = [
    [237, 246, 253, 253, 254, 254, 254, 254, 254, 254, 254, 254, 254, 254, 250, 250, 252, 254, 254],
    [231, 243, 245, 253, 254, 254, 254, 254, 254, 254, 254, 254, 254, 254, 251, 251, 254, 254, 254]]

private const MotionModeContexts: [6] [4] u8 = [
    [7, 1, 1, 143], [14, 18, 14, 107], [135, 64, 57, 68],
    [60, 56, 128, 65], [159, 134, 128, 34], [234, 188, 128, 28]]

private const SubMotionProbabilities: [5] [3] u8 = [
    [147, 136, 18], [106, 145, 1], [179, 121, 1], [223, 1, 34], [208, 1, 1]]

// Macroblock subblock to partition maps for 16×8, 8×16, 8×8 and 4×4 splits.
private const SplitPartitions: [4] [16] s32 = [
    [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1],
    [0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1],
    [0, 0, 1, 1, 0, 0, 1, 1, 2, 2, 3, 3, 2, 2, 3, 3],
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]]

private const FirstSubblock: [4] [16] s32 = [
    [0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 2, 8, 10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]]

private const SplitCounts: [4] s32 = [2, 2, 4, 16]

private func readMotionComponent(partition: *Webp.Vp8Partition, probabilities: [*] const u8)->s32
{
    var value: s32
    if partition.readBit(probabilities[0])
    {
        for bit in [0_s32, 1, 2, 9, 8, 7, 6, 5, 4]
        {
            value |= cast(s32, partition.readBit(probabilities[9 + bit])) << bit
        }

        if value < 8 or partition.readBit(probabilities[12])
        {
            value += 8
        }
    }
    else
    {
        let high   = cast(s32, partition.readBit(probabilities[2]))
        let middle = cast(s32, partition.readBit(probabilities[3 + 3 * high]))
        let low    = cast(s32, partition.readBit(probabilities[4 + 3 * high + middle]))
        value = (high << 2) | (middle << 1) | low
    }

    return value != 0 and partition.readBit(probabilities[1]) ? -value : value
}

private func readNewVector(partition: *Webp.Vp8Partition, probabilities: *const ([2] [19] u8), base: MotionVector)->MotionVector
{
    let y = base.y + readMotionComponent(partition, ref (deref probabilities)[0][0])
    let x = base.x + readMotionComponent(partition, ref (deref probabilities)[1][0])
    return {y, x}
}

private func readSplitVectors(partition: *Webp.Vp8Partition, probabilities: *const ([2] [19] u8), above, left: *const MotionBlock, block: *MotionBlock)
{
    var layout = 3
    if partition.readBit(110)
    {
        layout = partition.readBit(111) ? cast(s32, partition.readBit(150)) : 2
    }

    let base = block.vector
    for group in SplitCounts[layout]
    {
        let first   = FirstSubblock[layout][group]
        let top     = first < 4 ? above.at(first + 12) : block.vectors[first - 4]
        let side    = first % 4 == 0 ? left.at(first + 3) : block.vectors[first - 1]
        var context = 0
        if top.equals(side)
        {
            context = top.isZero() ? 4 : 3
        }
        else if top.isZero()
        {
            context = 2
        }
        else if side.isZero()
        {
            context = 1
        }

        let probability = cast([*] const u8, ref SubMotionProbabilities[context][0])
        var vector      = side
        if partition.readBit(probability[0])
        {
            vector = top
            if partition.readBit(probability[1])
            {
                vector = partition.readBit(probability[2]) ? readNewVector(partition, probabilities, base) : {}
            }
        }

        for index in 16 where SplitPartitions[layout][index] == group
        {
            block.vectors[index] = vector
        }
    }

    block.vector = block.vectors[15]
}

// Reads the inter-mode tree using the three already decoded neighbors around the macroblock.
func readMotion(partition: *Webp.Vp8Partition, probabilities: *const ([2] [19] u8), signBias: *const ([4] bool), above, left, aboveLeft: *const MotionBlock, reference: u8, row, column, height, width: s32)->MotionBlock
{
    func clampVector(vector: MotionVector, row, column, height, width: s32)->MotionVector
    {
        const Margin = 64
        return {
            y: Math.clamp(vector.y, -row * 64 - Margin, (height - row - 1) * 64 + Margin),
            x: Math.clamp(vector.x, -column * 64 - Margin, (width - column - 1) * 64 + Margin)}
    }

    let neighbors = [above, left, aboveLeft]
    const NeighborWeights = [2_s32, 2, 1]
    var weights:    [4] s32
    var candidates: [4] MotionVector
    var candidate   = 0
    var splitWeight = 0
    for neighbor, index in neighbors
    {
        let weight = NeighborWeights[index]
        if neighbor.mode == .Split
        {
            splitWeight += weight
        }

        if neighbor.reference == IntraReference
        {
            continue
        }

        var vector = neighbor.vector
        if vector.isZero()
        {
            weights[0] += weight
            continue
        }

        if (deref signBias)[neighbor.reference] != (deref signBias)[reference]
        {
            vector = {-vector.y, -vector.x}
        }

        if not vector.equals(candidates[candidate])
        {
            candidate += 1
            candidates[candidate] = vector
        }

        weights[candidate] += weight
    }

    var result = MotionBlock{reference: reference, mode: .Zero}
    if not partition.readBit(MotionModeContexts[weights[0]][0])
    {
        return result
    }

    if weights[3] and candidates[1].equals(candidates[3])
    {
        weights[1] += 1
    }

    if weights[2] > weights[1]
    {
        let nearest = candidates[1]
        let count   = weights[1]
        candidates[1] = candidates[2]
        candidates[2] = nearest
        weights[1]    = weights[2]
        weights[2]    = count
    }

    result.mode = .Vector
    if not partition.readBit(MotionModeContexts[weights[1]][1])
    {
        result.vector = clampVector(candidates[1], row, column, height, width)
        return result
    }

    if not partition.readBit(MotionModeContexts[weights[2]][2])
    {
        result.vector = clampVector(candidates[2], row, column, height, width)
        return result
    }

    let best = weights[1] >= weights[0] ? candidates[1] : candidates[0]
    result.vector = clampVector(best, row, column, height, width)
    if partition.readBit(MotionModeContexts[splitWeight][3])
    {
        result.mode = .Split
        readSplitVectors(partition, probabilities, above, left, ref result)
    }
    else
    {
        result.vector = readNewVector(partition, probabilities, result.vector)
    }

    return result
}
