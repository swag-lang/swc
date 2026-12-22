//! Format: AV1 blending of predictions.
//! Role: Joins the parts of compound blocks, inter with intra predictions and neighbours that overlap.
//
#global namespace Av1
#global internal

using Core, Core.Math

enum InterIntraMode: u8
{
    Dc
    Vertical
    Horizontal
    Smooth
}

// The sixteenths each part of a compound block takes.
struct PartWeights
{
    first:  u8
    second: u8
}

// Weighs two references by their distance to the frame in display order, both without sign.
func distanceWeights(firstDistance, secondDistance: u32)->PartWeights
{
    const Ratios: [3, 2] u32 = [[2, 3], [2, 5], [2, 7]]
    const Shares: [4, 2] u8  = [[9, 7], [11, 5], [12, 4], [13, 3]]
    let first  = min(firstDistance, 31_u32)
    let second = min(secondDistance, 31_u32)
    let order  = second <= first ? 1_u32 : 0_u32
    var index  = 3_u32
    if first and second
    {
        index = 0
        while index < 3
        {
            let near = second * Ratios[index, order]
            let far  = first * Ratios[index, 1 - order]
            if order ? near > far : near < far
            {
                break
            }

            index += 1
        }
    }

    return {first: Shares[index, order], second: Shares[index, 1 - order]}
}

// `Count` is 16 for blocks at least that wide, or 0 for one vector a row.
private func blendPartsLines!{T, Count: u32}(destination: [*] T, stride: u32, first, second: [*] const s16, width, height: u32, weights: PartWeights, weightShift, bitDepth: u32)
{
    let maximum  = maximumSample!{T}(bitDepth)
    let shift    = weightShift + compoundExtra(bitDepth)
    let rounding = Rounding{(compoundBias!{T}() << weightShift) + (1_s32 << (shift - 1)), shift}
    let count    = Count ? Count : width
    let shares   = Simd.splatWide(cast(s16, weights.first))
    let rest     = Simd.splatWide(cast(s16, weights.second))
    for row in height
    {
        let line   = destination + cast(u64, row) * stride
        var column = 0_u32
        while column < width
        {
            let one = loadLanes!{s16}(first + row * width + column, count)
            let two = loadLanes!{s16}(second + row * width + column, count)
            #static if T == u8
            {
                // The sum of two parts of bytes fits a word.
                if weightShift == 1
                {
                    storeLanes!{T}(line + column, (one + two + 16) >> 5, count)
                    column += 16
                    continue
                }
            }

            storeLanes!{T}(line + column, limitLanes!{T}(weighLanes(one, two, shares, rest, rounding), maximum), count)
            column += 16
        }
    }
}

private func blendParts!{T}(destination: [*] T, stride: u32, first, second: [*] const s16, width, height: u32, weights: PartWeights, weightShift, bitDepth: u32)
{
    if width >= 16
    {
        blendPartsLines!{T, 16}(destination, stride, first, second, width, height, weights, weightShift, bitDepth)
    }
    else
    {
        blendPartsLines!{T, 0}(destination, stride, first, second, width, height, weights, weightShift, bitDepth)
    }
}

// Averages both parts of a compound block, made by [[predictPart]] or [[warpPart]].
func averageParts!{T}(destination: [*] T, stride: u32, first, second: [*] const s16, width, height, bitDepth: u32)
{
    blendParts!{T}(destination, stride, first, second, width, height, {1, 1}, 1, bitDepth)
}

// Joins both parts of a compound block by the weights of their distances.
func weighParts!{T}(destination: [*] T, stride: u32, first, second: [*] const s16, width, height: u32, weights: PartWeights, bitDepth: u32)
{
    blendParts!{T}(destination, stride, first, second, width, height, weights, 4, bitDepth)
}

// The weights of up to sixteen samples, out of 64, from a mask at the resolution of luma.
#[Swag.Inline]
private func maskLanes(mask: [*] const u8, maskStride, column, row, count, subsamplingX, subsamplingY: u32)->Simd.S16x16
{
    let line = mask + cast(u64, row << subsamplingY) * maskStride + (column << subsamplingX)
    if not subsamplingX
    {
        return loadLanes!{u8}(line, count)
    }

    #[Swag.Inline]
    func addPairs(line: [*] const u8, count: u32)->Simd.S16x16
    {
        var bytes: Simd.U8x32
        switch count
        {
        case 16: bytes = Simd.loadWide(line)
        case 8:  bytes = Simd.join(Simd.load(line), Simd.splat(0_u8))
        case 4:  bytes = cast #bit(Simd.U8x32, Simd.splatWide(cast([*] const u64, line)[0]))
        default: bytes = cast #bit(Simd.U8x32, Simd.splatWide(cast([*] const u32, line)[0]))
        }

        return Simd.mulAddPairs(bytes, Simd.splatWide(1_s8))
    }

    let sum = addPairs(line, count)
    return subsamplingY ? (sum + addPairs(line + maskStride, count) + 2) >> 2 : (sum + 1) >> 1
}

// `Count` is 16 for blocks at least that wide, or 0 for one vector a row.
private func maskPartsLines!{T, Count: u32}(destination: [*] T, stride: u32, first, second: [*] const s16, width, height: u32, mask: [*] const u8, maskStride, subsamplingX, subsamplingY, bitDepth: u32)
{
    let maximum  = maximumSample!{T}(bitDepth)
    let shift    = 6 + compoundExtra(bitDepth)
    let rounding = Rounding{(compoundBias!{T}() << 6) + (1_s32 << (shift - 1)), shift}
    let count    = Count ? Count : width
    for row in height
    {
        let line   = destination + cast(u64, row) * stride
        var column = 0_u32
        while column < width
        {
            let weights = maskLanes(mask, maskStride, column, row, count, subsamplingX, subsamplingY)
            let one     = loadLanes!{s16}(first + row * width + column, count)
            let two     = loadLanes!{s16}(second + row * width + column, count)
            storeLanes!{T}(line + column, limitLanes!{T}(weighLanes(one, two, weights, Simd.splatWide(64_s16) - weights, rounding), maximum), count)
            column += 16
        }
    }
}

// Joins both parts of a compound block by a mask of weights of the first one, out of 64.
//
// The mask has the resolution of luma, which `subsamplingX` and `subsamplingY` relate to the block.
func maskParts!{T}(destination: [*] T, stride: u32, first, second: [*] const s16, width, height: u32, mask: [*] const u8, maskStride, subsamplingX, subsamplingY, bitDepth: u32)
{
    if width >= 16
    {
        maskPartsLines!{T, 16}(destination, stride, first, second, width, height, mask, maskStride, subsamplingX, subsamplingY, bitDepth)
    }
    else
    {
        maskPartsLines!{T, 0}(destination, stride, first, second, width, height, mask, maskStride, subsamplingX, subsamplingY, bitDepth)
    }
}

// `Count` is 16 for blocks at least that wide, or 0 for one vector a row.
private func blendInterIntraLines!{T, Count: u32}(destination: [*] T, stride: u32, inter: [*] const T, interStride, width, height: u32, mask: [*] const u8, maskStride, subsamplingX, subsamplingY: u32)
{
    let count = Count ? Count : width
    for row in height
    {
        let line   = destination + cast(u64, row) * stride
        let other  = inter + cast(u64, row) * interStride
        var column = 0_u32
        while column < width
        {
            let weights = maskLanes(mask, maskStride, column, row, count, subsamplingX, subsamplingY)
            storeLanes!{T}(line + column, mixLanes(loadLanes!{T}(line + column, count), loadLanes!{T}(other + column, count), weights), count)
            column += 16
        }
    }
}

// Blends an inter prediction into the intra one `destination` holds, by a mask of weights of the intra
// one. A mask of [[fillInterIntraMask]] has the resolution of the block, one of [[fillWedgeMask]] that
// of luma.
func blendInterIntra!{T}(destination: [*] T, stride: u32, inter: [*] const T, interStride, width, height: u32, mask: [*] const u8, maskStride, subsamplingX, subsamplingY: u32)
{
    if width >= 16
    {
        blendInterIntraLines!{T, 16}(destination, stride, inter, interStride, width, height, mask, maskStride, subsamplingX, subsamplingY)
    }
    else
    {
        blendInterIntraLines!{T, 0}(destination, stride, inter, interStride, width, height, mask, maskStride, subsamplingX, subsamplingY)
    }
}

// Blends the prediction of a neighbour into the side of a block next to it, 2 to 32 samples deep: its
// first rows for the neighbour above, its first columns for the one on the left.
func blendOverlap!{T}(destination: [*] T, stride: u32, neighbour: [*] const T, neighbourStride, width, height: u32, above: bool)
{
    let weights = cast([*] const u8, OverlapWeights.buffer) + (above ? height : width) - 2
    let count   = min(width, 16_u32)
    for row in height
    {
        let line   = destination + cast(u64, row) * stride
        let other  = neighbour + cast(u64, row) * neighbourStride
        var column = 0_u32
        while column < width
        {
            let shares = above ? Simd.splatWide(cast(s16, weights[row])) : loadLanes!{u8}(weights + column, count)
            storeLanes!{T}(line + column, mixLanes(loadLanes!{T}(line + column, count), loadLanes!{T}(other + column, count), shares), count)
            column += 16
        }
    }
}

// `Count` is 16 for blocks at least that wide, or 0 for one vector a row.
private func fillDifferenceMaskLines!{T, Count: u32}(mask: [*] u8, maskStride: u32, first, second: [*] const s16, width, height: u32, inverse: bool, bitDepth: u32)
{
    let shift = bitDepth - 8 + compoundExtra(bitDepth)
    let half  = Simd.splatWide(1_u16 << (shift - 1))
    let count = Count ? Count : width
    for row in height
    {
        var column = 0_u32
        while column < width
        {
            let one        = loadLanes!{s16}(first + row * width + column, count)
            let two        = loadLanes!{s16}(second + row * width + column, count)
            let difference = cast #bit(Simd.U16x16, max(one, two)) - cast #bit(Simd.U16x16, min(one, two))
            let weights    = min(cast #bit(Simd.S16x16, (difference + half) >> (shift + 4)) + 38, Simd.splatWide(64_s16))
            storeLanes!{u8}(mask + row * maskStride + column, inverse ? Simd.splatWide(64_s16) - weights : weights, count)
            column += 16
        }
    }
}

// Fills the mask of a luma block with weights that grow with the difference of its two parts.
func fillDifferenceMask!{T}(mask: [*] u8, maskStride: u32, first, second: [*] const s16, width, height: u32, inverse: bool, bitDepth: u32)
{
    if width >= 16
    {
        fillDifferenceMaskLines!{T, 16}(mask, maskStride, first, second, width, height, inverse, bitDepth)
    }
    else
    {
        fillDifferenceMaskLines!{T, 0}(mask, maskStride, first, second, width, height, inverse, bitDepth)
    }
}

// Fills the mask of a block of an inter-intra prediction, of 4 to 32 samples a side in its own plane.
func fillInterIntraMask(mask: [*] u8, maskStride: u32, mode: InterIntraMode, width, height: u32)
{
    let scale = 128 / max(width, height)
    for row in height
    {
        for column in width
        {
            var weight = 32_u8
            switch mode
            {
            case .Dc:         weight = 32
            case .Vertical:   weight = InterIntraWeights[row * scale]
            case .Horizontal: weight = InterIntraWeights[column * scale]
            case .Smooth:     weight = InterIntraWeights[min(row, column) * scale]
            }

            mask[row * maskStride + column] = weight
        }
    }
}

private enum WedgeDirection: u8
{
    Horizontal
    Vertical
    Oblique27
    Oblique63
    Oblique117
    Oblique153
}

// A mask of 64 samples a side by direction, whose edge crosses the middle.
private alias WedgeMasters = [6, 64, 64] u8

#[Swag.ConstExpr]
private func buildWedgeMasters()->WedgeMasters
{
    var result: #returntype
    for row in 64_s32
    {
        for column in 64_s32
        {
            let odd    = (row & 1) != 0
            let place  = clamp(column - 16 + row / 2 + (odd ? 1 : 0), 0, 63)
            let weight = odd ? WedgeObliqueOdd[place] : WedgeObliqueEven[place]
            result[3, row, column]      = weight
            result[2, column, row]      = weight
            result[4, row, 63 - column] = 64 - weight
            result[5, 63 - column, row] = 64 - weight
            result[1, row, column]      = WedgeVertical[column]
            result[0, column, row]      = WedgeVertical[column]
        }
    }

    return result
}

private const WedgeMaster: WedgeMasters = #run buildWedgeMasters()

// The direction of a wedge and where its edge crosses the block, in eighths of its sides.
private struct WedgeShape
{
    direction: WedgeDirection
    x:         u8
    y:         u8
}

private const WedgeShapes: [3, 16] WedgeShape = [
    [
        {.Oblique27, 4, 4}, {.Oblique63, 4, 4}, {.Oblique117, 4, 4}, {.Oblique153, 4, 4},
        {.Horizontal, 4, 2}, {.Horizontal, 4, 4}, {.Horizontal, 4, 6}, {.Vertical, 4, 4},
        {.Oblique27, 4, 2}, {.Oblique27, 4, 6}, {.Oblique153, 4, 2}, {.Oblique153, 4, 6},
        {.Oblique63, 2, 4}, {.Oblique63, 6, 4}, {.Oblique117, 2, 4}, {.Oblique117, 6, 4}],
    [
        {.Oblique27, 4, 4}, {.Oblique63, 4, 4}, {.Oblique117, 4, 4}, {.Oblique153, 4, 4},
        {.Vertical, 2, 4}, {.Vertical, 4, 4}, {.Vertical, 6, 4}, {.Horizontal, 4, 4},
        {.Oblique27, 4, 2}, {.Oblique27, 4, 6}, {.Oblique153, 4, 2}, {.Oblique153, 4, 6},
        {.Oblique63, 2, 4}, {.Oblique63, 6, 4}, {.Oblique117, 2, 4}, {.Oblique117, 6, 4}],
    [
        {.Oblique27, 4, 4}, {.Oblique63, 4, 4}, {.Oblique117, 4, 4}, {.Oblique153, 4, 4},
        {.Horizontal, 4, 2}, {.Horizontal, 4, 6}, {.Vertical, 2, 4}, {.Vertical, 6, 4},
        {.Oblique27, 4, 2}, {.Oblique27, 4, 6}, {.Oblique153, 4, 2}, {.Oblique153, 4, 6},
        {.Oblique63, 2, 4}, {.Oblique63, 6, 4}, {.Oblique117, 2, 4}, {.Oblique117, 6, 4}]]

// Fills the mask of the wedge `index`, from 0 to 15, of a luma block of 8 to 32 samples a side.
//
// `sign` exchanges both sides of the wedge.
func fillWedgeMask(mask: [*] u8, maskStride, width, height, index: u32, sign: bool)
{
    let shape  = WedgeShapes[height > width ? 0_u32 : (height < width ? 1_u32 : 2_u32), index]
    let master = cast([*] const u8, WedgeMaster.buffer) + cast(u32, shape.direction) * 4096 +
                 (32 - ((shape.y * height) >> 3)) * 64 + 32 - ((shape.x * width) >> 3)

    // The side with the larger weights along the first row and column gets the positive sign.
    var sum = 0_u32
    for column in width
    {
        sum += master[column]
    }

    for row in 1_u32 until height
    {
        sum += master[row * 64]
    }

    // Eight weights at a time: none exceeds 64, so no byte borrows from the next one.
    let around  = width + height - 1
    let flipped = (sum + around / 2) / around < 32
    for row in height
    {
        for group in width / 8
        {
            let weights = cast([*] const u64, master + row * 64 + group * 8)[0]
            cast([*] u64, mask + row * maskStride + group * 8)[0] = flipped == sign ? weights : 0x4040404040404040 - weights
        }
    }
}
