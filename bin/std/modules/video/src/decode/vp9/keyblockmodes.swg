//! Format: VP9 key picture partition and prediction syntax.
//! Role: Reads a key block's prediction choices before its residual coefficients.
//
#global namespace Vp9
#global internal

using Core.Math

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

struct KeyBlockNeighbors
{
    hasAbove:       bool
    hasLeft:        bool
    aboveSkip:      bool
    leftSkip:       bool
    aboveTransform: u32
    leftTransform:  u32
    aboveY:         [2] IntraMode
    leftY:          [2] IntraMode
}

struct KeyBlockModes
{
    segment:       u8
    skip:          bool
    transformSize: u32
    yModes:        [2, 2] IntraMode
    uvMode:        IntraMode
}

// VP9 key probabilities by dimension (8, 16, 32, 64), neighbor subdivision and tree node.
private const KeyPartitionProbs: [4, 4, 3] u8 = [
    [[158, 97, 94], [93, 24, 99], [85, 119, 44], [62, 59, 67]],
    [[149, 53, 53], [94, 20, 48], [83, 53, 24], [52, 18, 18]],
    [[150, 40, 39], [78, 12, 26], [67, 33, 11], [24, 7, 5]],
    [[174, 35, 49], [68, 11, 27], [57, 15, 9], [12, 3, 3]]]

func readKeyPartition(reader: *RangeReader, log2Size: u32, aboveSplit, leftSplit, hasRight, hasBottom: bool)->Partition fail
{
    Swag.assert(log2Size >= 3 and log2Size <= 6)
    let level   = log2Size - 3
    let context = cast(u32, aboveSplit) + 2 * cast(u32, leftSplit)

    let probabilities = cast([*] const u8, KeyPartitionProbs.buffer) + (level * 4 + context) * 3
    return try readBlockPartition(reader, probabilities, not level or hasRight, not level or hasBottom)
}

#[Swag.Inline]
func readBlockPartition(reader: *RangeReader, probabilities: [*] const u8, hasRight, hasBottom: bool)->Partition fail
{
    if not hasBottom
    {
        return hasRight and not (try reader.read(probabilities[1])) ? .Horizontal : .Split
    }

    if not hasRight
    {
        return try reader.read(probabilities[2]) ? .Split : .Vertical
    }

    if not (try reader.read(probabilities[0]))
    {
        return .None
    }

    if not (try reader.read(probabilities[1]))
    {
        return .Horizontal
    }

    return try reader.read(probabilities[2]) ? .Split : .Vertical
}

private func readKeySegment(reader: *RangeReader, segmentation: *const Segmentation)->u8 fail
{
    if not segmentation.enabled or not segmentation.updateMap
    {
        return 0
    }

    let high   = cast(u8, try reader.read(segmentation.treeProbs[0]))
    let middle = cast(u8, try reader.read(segmentation.treeProbs[1 + high]))
    let low    = cast(u8, try reader.read(segmentation.treeProbs[3 + 2 * high + middle]))
    return (high << 2) | (middle << 1) | low
}

private func readKeyTransformSize(reader: *RangeReader, maxSize: u32, updates: *const KeyProbabilityUpdates, neighbors: *const KeyBlockNeighbors)->u32 fail
{
    if updates.transformMode != 4
    {
        return min(updates.transformMode, maxSize)
    }

    if not maxSize
    {
        return 0
    }

    let above   = neighbors.hasAbove ? (neighbors.aboveSkip ? maxSize : neighbors.aboveTransform) : 0_u32
    let left    = neighbors.hasLeft ? (neighbors.leftSkip ? maxSize : neighbors.leftTransform) : 0_u32
    let sum     = neighbors.hasAbove and neighbors.hasLeft ? above + left : 2 * (above + left)
    let context = cast(u32, (not neighbors.hasAbove and not neighbors.hasLeft) or sum > maxSize)

    const Defaults: [3, 2, 3] u8 = [
        [[100, 0, 0], [66, 0, 0]],
        [[20, 152, 0], [15, 101, 0]],
        [[3, 136, 37], [5, 52, 13]]]
    let size = maxSize - 1
    for node in maxSize
    {
        let probability = applyProbabilityUpdate(Defaults[size, context, node], updates.transform[size, context, node])
        if not (try reader.read(probability))
        {
            return cast(u32, node)
        }
    }

    return maxSize
}

// Positive entries are internal nodes. The negative entries encode a mode plus one.
private const IntraTree: [9, 2] s8 = [[-1, 1], [-10, 2], [-2, 3], [4, 6], [-3, 5],
                                      [-5, -6], [-4, 7], [-9, 8], [-7, -8]]

private func readIntraMode(reader: *RangeReader, probabilities: [*] const u8)->IntraMode fail
{
    var node = 0_u32
    while true
    {
        let branch = cast(u32, try reader.read(probabilities[node]))
        let entry  = IntraTree[node, branch]
        if entry < 0
        {
            const Modes = [IntraMode.Dc, .Vertical, .Horizontal, .D45, .D135, .D117, .D153, .D207, .D63, .TrueMotion]
            return Modes[cast(u8, -entry - 1)]
        }

        node = cast(u32, entry)
    }
}

func readKeyBlockModes(reader: *RangeReader, log2Width, log2Height: u32, layout: *const KeyFrameLayout, updates: *const KeyProbabilityUpdates, neighbors: *const KeyBlockNeighbors)->KeyBlockModes fail
{
    Swag.assert(log2Width >= 2 and log2Width <= 6 and log2Height >= 2 and log2Height <= 6)
    var block: KeyBlockModes
    block.segment = try readKeySegment(reader, ref layout.segmentation)
    block.skip    = layout.segmentation.enabled and layout.segmentation.features[block.segment, 3].enabled
    if not block.skip
    {
        const SkipProbs = [192_u8, 128, 64]
        let context = cast(u32, neighbors.hasAbove and neighbors.aboveSkip) + cast(u32, neighbors.hasLeft and neighbors.leftSkip)
        block.skip = try reader.read(applyProbabilityUpdate(SkipProbs[context], updates.skip[context]))
    }

    let maxTransform = min(3_u32, min(log2Width, log2Height) - 2)
    block.transformSize = try readKeyTransformSize(reader, maxTransform, updates, neighbors)

    let rows    = log2Height == 2 ? 2_u32 : 1_u32
    let columns = log2Width == 2 ? 2_u32 : 1_u32
    for row in rows
    {
        for column in columns
        {
            let above         = row ? block.yModes[row - 1, column] : (neighbors.hasAbove ? neighbors.aboveY[column] : .Dc)
            let left          = column ? block.yModes[row, column - 1] : (neighbors.hasLeft ? neighbors.leftY[row] : .Dc)
            let context       = cast(u32, above) * 10 + cast(u32, left)
            let probabilities = cast([*] const u8, KeyLumaModeProbs.buffer) + context * 9
            block.yModes[row, column] = try readIntraMode(reader, probabilities)
        }

        if columns == 1
        {
            block.yModes[row, 1] = block.yModes[row, 0]
        }
    }

    if rows == 1
    {
        block.yModes[1, 0] = block.yModes[0, 0]
        block.yModes[1, 1] = block.yModes[0, 1]
    }

    let chromaProbs = cast([*] const u8, KeyChromaModeProbs.buffer) + cast(u32, block.yModes[1, 1]) * 9
    block.uvMode = try readIntraMode(reader, chromaProbs)
    return block
}
