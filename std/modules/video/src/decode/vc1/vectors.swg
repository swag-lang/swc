#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: The motion vectors of progressive pictures, of fields and of interlaced frames: their codes, their prediction and their reconstruction.
//! Not supported: This file does not read samples.
//! Role: This file owns the way from the bits of a motion vector to the vector.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

using Mpeg2

// Ranges of the vectors and sizes of the longest codes for each MVRANGE, table 75.
private const RangesX    = [256_s32, 512, 2048, 4096]
private const RangesY    = [128_s32, 256, 512, 1024]
private const LongSizesX = [9_u32, 10, 12, 13]
private const LongSizesY = [8_u32, 9, 10, 11]

const Forward  = 0_u64
const Backward = 1_u64

// What the bits of one vector state.
struct VectorCode
{
    x:         s32
    y:         s32
    isIntra:   bool
    hasMore:   bool     // Coefficients follow.
    isNotMain: bool     // The vector refers to the other field than most of its neighbours.
}

// A neighbour whose vector takes part in a prediction.
private struct Candidate
{
    vector:   Vector
    isInside: bool
}

// How a vector to one field becomes one to the other field, figures 119 and 127.
struct FieldScale
{
    near:    s32     // Factor in 256ths, for all vectors when the others are zero.
    far:     s32
    zoneX:   s32
    zoneY:   s32
    offsetX: s32
    offsetY: s32
}

// The two predictors of a vector of a field picture, and what they come from.
struct FieldPredictor
{
    vectors:         [2] Vector     // To the field of the same parity, then to the other one.
    above:           [2] Vector
    left:            [2] Vector
    canChoose:       bool     // The neighbours above and to the left can replace the predictor.
    prefersOpposite: bool
}

#[Swag.Inline]
private func median3(a, b, c: s32)->s32 => Math.max(Math.min(a, b), Math.min(Math.max(a, b), c))

private func median4(a, b, c, d: s32)->s32
{
    let low  = Math.min(Math.min(a, b), Math.min(c, d))
    let high = Math.max(Math.max(a, b), Math.max(c, d))
    return (a + b + c + d - low - high) / 2
}

func medianOf(vectors: [4] Vector, count: u64)->Vector
{
    let first = vectors[0]
    switch count
    {
    case 4:  return makeVector(median4(first.x, vectors[1].x, vectors[2].x, vectors[3].x), median4(first.y, vectors[1].y, vectors[2].y, vectors[3].y))
    case 3:  return makeVector(median3(first.x, vectors[1].x, vectors[2].x), median3(first.y, vectors[1].y, vectors[2].y))
    case 2:  return makeVector((cast(s32, first.x) + vectors[1].x) / 2, (cast(s32, first.y) + vectors[1].y) / 2)
    default: return first
    }
}

#[Swag.Inline]
func makeVector(x, y: s32, isOpposite = false)->Vector => {x: cast(s16, x), y: cast(s16, y), isOpposite: isOpposite}

// Folds a value into the range -`range` to `range` - 1.
#[Swag.Inline]
private func fold(value, range: s32)->s32 => ((value + range) & (2 * range - 1)) - range

impl SliceDecoder
{
    mtd const rangeX()->s32 => RangesX[.header.range]
    mtd const rangeY()->s32 => RangesY[.header.range]

    // Reads MVDATA, BLKMVDATA, BMV1 or BMV2 of a progressive picture, figure 50. The result counts
    // quarters of a sample.
    mtd readVector()->VectorCode fail
    {
        const SkipIndex  = 36_u32
        const LongIndex  = 34_u32
        const IntraIndex = 35_u32
        let entry = .tables.motion[.header.motionTable].read(ref .bits)
        if entry < 0
        {
            fail InvalidFormatError{"VC-1 picture has an invalid motion vector"}
        }

        let isHalf = .header.isHalf()
        var index  = cast(u32, entry) + 1
        var result: VectorCode
        if index > SkipIndex
        {
            result.hasMore = true
            index -= SkipIndex + 1
        }

        let halfBit = isHalf ? 1_u32 : 0_u32
        if index == LongIndex + 1
        {
            result.x = cast(s32, .bits.read(LongSizesX[.header.range] - halfBit))
            result.y = cast(s32, .bits.read(LongSizesY[.header.range] - halfBit))
        }
        else if index == IntraIndex + 1
        {
            result.isIntra = true
            return result
        }
        else if index
        {
            result.x = .readDelta(index % 6, halfBit)
            result.y = .readDelta(index / 6, halfBit)
        }

        if isHalf
        {
            result.x *= 2
            result.y *= 2
        }

        return result
    }

    private mtd readDelta(index, halfBit: u32)->s32
    {
        const Sizes   = [0_u32, 2, 3, 4, 5, 8]
        const Offsets = [0_s32, 1, 3, 7, 15, 31]
        if not index
        {
            return 0
        }

        let value  = cast(s32, .bits.read(Sizes[index] - (index == 5 ? halfBit : 0)))
        let result = (value >> 1) + Offsets[index]
        return value & 1 ? -result : result
    }

    // Reads a vector of a field or of an interlaced frame, figures 113 and 114. `isTwoFields` tells
    // that the code chooses between two reference fields.
    mtd readFieldVector(isTwoFields: bool)->VectorCode fail
    {
        const LongOneField  = 71_u32
        const LongTwoFields = 125_u32
        let table = isTwoFields ? ref .tables.twoFieldMotion[.header.motionTable] : ref .tables.oneFieldMotion[.header.motionTable]
        let entry = table.read(ref .bits)
        if entry < 0
        {
            fail InvalidFormatError{"VC-1 picture has an invalid motion vector"}
        }

        var result: VectorCode
        let index = cast(u32, entry)
        if index == (isTwoFields ? LongTwoFields : LongOneField)
        {
            result.x = cast(s32, .bits.read(LongSizesX[.header.range]))
            result.y = cast(s32, .bits.read(LongSizesY[.header.range]))
            if isTwoFields
            {
                result.isNotMain = result.y & 1 != 0
                result.y         = (result.y + (result.y & 1)) >> 1
            }

            return result
        }

        let across = (index + 1) % 9
        let down   = (index + 1) / 9
        result.x = .readFieldDelta(across, across, .header.wideX)
        if not isTwoFields
        {
            result.y = .readFieldDelta(down, down, .header.wideY)
            return result
        }

        result.y         = .readFieldDelta(down >> 1, down >> 1, .header.wideY)
        result.isNotMain = down & 1 != 0
        return result
    }

    private mtd readFieldDelta(index, size: u32, isWide: bool)->s32
    {
        if not index
        {
            return 0
        }

        let value  = cast(s32, .bits.read(size + (isWide ? 1_u32 : 0_u32)))
        let offset = isWide ? (1_s32 << index) - 1 : 1_s32 << (index - 1)
        let result = (value >> 1) + offset
        return value & 1 ? -result : result
    }

    #[Swag.Inline]
    private mtd const vectorAt(direction: u64, x, y: s32)->Vector => .vectors[direction][cast(u64, y) * .vectorStride + cast(u64, x)]

    // Records the vector of one of the four blocks of the macroblock.
    #[Swag.Inline]
    mtd setVector(direction: u64, block: u32, vector: Vector)
    {
        let at = cast(u64, .row * 2) * .vectorStride + cast(u64, .column * 2)
        .vectors[direction][at + (block >> 1) * .vectorStride + (block & 1)] = vector
    }

    // Records the vector of the whole macroblock.
    mtd setVectors(direction: u64, vector: Vector)
    {
        for block in 4_u32
        {
            .setVector(direction, block, vector)
        }
    }

    // Finds the neighbours above, above to a side, and to the left, of one block or of the whole
    // macroblock, figures 51 to 53, 115 and 116.
    private mtd const candidates(direction: u64, block: u32, isWhole: bool)->[3] Candidate
    {
        let x       = .column * 2
        let y       = .row * 2
        let isAbove = .row > .firstRow
        let isLeft  = .column > 0
        let isLast  = .column + 1 == .columns
        var at: [3, 2] s32
        var inside  = [isAbove, isAbove, isLeft]
        if isWhole
        {
            // Beside the last macroblock, fields take the third block of the one above to the left
            // where frames take the fourth.
            at        = [[x, y - 1], [isLast ? x - (.header.coding == .Field ? 2_s32 : 1_s32) : x + 2, y - 1], [x - 1, y]]
            inside[1] = isAbove and (not isLast or isLeft)
        }
        else
        {
            switch block
            {
            case 0:
                at        = [[x, y - 1], [isLeft ? x - 1 : x + 1, y - 1], [x - 1, y]]
                inside[1] = isAbove

            case 1:
                at        = [[x + 1, y - 1], [isLast ? x : x + 2, y - 1], [x, y]]
                inside[2] = true

            case 2:
                at     = [[x, y], [x + 1, y], [x - 1, y + 1]]
                inside = [true, true, isLeft]

            default:
                at     = [[x + 1, y], [x, y], [x, y + 1]]
                inside = [true, true, true]
            }
        }

        var result: #returntype
        for index in 3_u64 where inside[index]
        {
            result[index] = {.vectorAt(direction, at[index, 0], at[index, 1]), true}
        }

        return result
    }

    // Predicts a vector of a progressive picture, sections 8.3.5.3.3 to 8.3.5.3.5.
    mtd predictVector(direction: u64, block: u32, isWhole: bool)->Vector
    {
        var near = .candidates(direction, block, isWhole)
        for ref candidate in near where not candidate.isInside or candidate.vector.isIntra
        {
            candidate.vector.x = 0
            candidate.vector.y = 0
        }

        let above = near[0].vector
        let left  = near[2].vector
        var x, y  = 0_s32
        if near[0].isInside
        {
            // A picture of one macroblock across only looks above.
            if .columns > 1 and (near[1].isInside or near[2].isInside)
            {
                x = median3(above.x, near[1].vector.x, left.x)
                y = median3(above.y, near[1].vector.y, left.y)
            }
            else
            {
                x = above.x
                y = above.y
            }
        }
        else if near[2].isInside
        {
            x = left.x
            y = left.y
        }

        // The vector is pulled back until its block touches the picture.
        const Unit = 64_s32
        let isMainB = .header.isBidirectional() and .sequence.profile != .Advanced
        let least   = isMainB or not isWhole ? -28_s32 : -60_s32
        let scale   = isMainB ? Unit / 2 : Unit
        let blockX  = isWhole ? 0_s32 : cast(s32, block & 1) * Unit / 2
        let blockY  = isWhole ? 0_s32 : cast(s32, block >> 1) * Unit / 2
        let atX     = .column * scale + blockX
        let atY     = .row * scale + blockY
        x = Math.clamp(x, least - atX, .columns * scale - 4 - atX)
        y = Math.clamp(y, least - atY, .pictureRows * scale - 4 - atY)
        if .header.isBidirectional() or not near[0].isInside or not near[2].isInside
        {
            return makeVector(x, y)
        }

        const Threshold = 32
        if distance(x, y, above) > Threshold or distance(x, y, left) > Threshold
        {
            return .bits.flag() ? makeVector(above.x, above.y) : makeVector(left.x, left.y)
        }

        return makeVector(x, y)
    }

    private func distance(x, y: s32, vector: Vector)->s32 => Math.abs(x - vector.x) + Math.abs(y - vector.y)

    // Adds a difference to a predictor, section 8.3.5.4.1.
    mtd const addVector(predictor: Vector, code: VectorCode)->Vector => makeVector(fold(code.x + predictor.x, .rangeX()), fold(code.y + predictor.y, .rangeY()))

    // Predicts a vector of a field, figures 117 and 118. A picture with one reference field has no
    // vector to the other one, whose predictor is then of no use.
    mtd const predictField(direction: u64, block: u32, isWhole: bool)->FieldPredictor
    {
        let near = .candidates(direction, block, isWhole)
        var values: [2, 3] Vector
        var counts: [2] u32
        var single: [2] Vector
        for candidate, index in near where candidate.isInside and not candidate.vector.isIntra
        {
            let own   = candidate.vector.isOpposite ? 1_u64 : 0_u64
            let other = .scaleVector(direction, candidate.vector)
            values[own, index]     = candidate.vector
            values[1 - own, index] = other
            single[own]            = candidate.vector
            single[1 - own]        = other
            counts[own]            += 1
        }

        var result: FieldPredictor
        for parity in 2_u64
        {
            let isOpposite = parity == 1
            var vector     = single[parity]
            if counts[0] + counts[1] > 1
            {
                let a = values[parity, 0]
                let b = values[parity, 1]
                let c = values[parity, 2]
                vector = makeVector(median3(a.x, b.x, c.x), median3(a.y, b.y, c.y))
            }

            vector.isOpposite      = isOpposite
            result.vectors[parity] = vector
            result.above[parity]   = values[parity, 0]
            result.left[parity]    = values[parity, 2]
        }

        result.prefersOpposite = counts[0] <= counts[1]
        result.canChoose       = near[0].isInside and
                                 near[2].isInside and
                                 not near[0].vector.isIntra and
                                 not near[2].vector.isIntra
        return result
    }

    // Turns a vector to one reference field into one to the other field.
    private mtd const scaleVector(direction: u64, vector: Vector)->Vector
    {
        let scale = ref .fieldScales[direction, vector.isOpposite ? 0 : 1]
        if not scale.far
        {
            return makeVector((vector.x * scale.near) >> 8, (vector.y * scale.near) >> 8, not vector.isOpposite)
        }

        const LimitX = 255
        const LimitY = 63
        let range  = .rangeX()
        let half   = .rangeY() / 2
        let isDown = .header.isBottom and not vector.isOpposite ? 1_s32 : 0_s32
        let x      = scaleZones(vector.x, scale.near, scale.far, scale.zoneX, scale.offsetX, LimitX)
        let y      = scaleZones(vector.y, scale.near, scale.far, scale.zoneY, scale.offsetY, LimitY)
        return makeVector(Math.clamp(x, -range, range - 1), Math.clamp(y, isDown - half, half - 1 + isDown), not vector.isOpposite)
    }

    private func scaleZones(value, near, far, zone, offset, limit: s32)->s32
    {
        let size = Math.abs(value)
        if size > limit
        {
            return value
        }

        if size < zone
        {
            return (value * near) >> 8
        }

        let scaled = (value * far) >> 8
        return value < 0 ? scaled - offset : scaled + offset
    }

    // Builds the vector of a field from its predictor and its difference, sections 10.3.5.4.3.5 and
    // 10.3.5.4.4.1.
    mtd finishField(predictor: *const FieldPredictor, code: VectorCode)->Vector
    {
        var isOpposite = not .header.farField
        if .header.twoFields
        {
            isOpposite = predictor.prefersOpposite != code.isNotMain
        }

        let parity = isOpposite ? 1_u64 : 0_u64
        var vector = predictor.vectors[parity]
        if predictor.canChoose and not .header.isBidirectional()
        {
            let threshold = .header.isHalf() ? 16_s32 : 32_s32
            let above     = predictor.above[parity]
            let left      = predictor.left[parity]
            if distance(vector.x, vector.y, above) > threshold or distance(vector.x, vector.y, left) > threshold
            {
                vector = .bits.flag() ? above : left
            }
        }

        let range  = .header.twoFields ? .rangeY() / 2 : .rangeY()
        let isDown = isOpposite and .header.isBottom ? 1_s32 : 0_s32
        return makeVector(fold(code.x + vector.x, .rangeX()), fold(code.y + vector.y - isDown, range) + isDown, isOpposite)
    }

    // Prepares the scaling between the fields for one direction, tables 113 to 115.
    mtd prepareScales()
    {
        const FirstNear      = [128_s32, 192, 213, 224]
        const FirstSameNear  = [512_s32, 341, 307, 293]
        const FirstSameFar   = [219_s32, 236, 242, 245]
        const FirstZoneX     = [32_s32, 48, 53, 56]
        const FirstZoneY     = [8_s32, 12, 13, 14]
        const FirstOffsetX   = [37_s32, 20, 14, 11]
        const FirstOffsetY   = [10_s32, 5, 4, 3]
        const SecondNear     = [128_s32, 64, 43, 32]
        const SecondSameNear = [512_s32, 1024, 1536, 2048]
        const SecondSameFar  = [219_s32, 204, 200, 198]
        const SecondZoneX    = [32_s32, 16, 11, 8]
        const SecondZoneY    = [8_s32, 4, 3, 2]
        const SecondOffsetX  = [37_s32, 52, 56, 58]
        const SecondOffsetY  = [10_s32, 13, 14, 15]
        const BackSame       = [171_s32, 205, 219, 228]
        const BackNear       = [384_s32, 320, 299, 288]
        const BackFar        = [230_s32, 239, 244, 246]
        const BackZoneX      = [43_s32, 51, 55, 57]
        const BackZoneY      = [11_s32, 13, 14, 14]
        const BackOffsetX    = [26_s32, 17, 12, 10]
        const BackOffsetY    = [7_s32, 4, 3, 3]
        var distances = [.header.refDistance, 0_s32]
        if .header.isBidirectional()
        {
            let whole = .next.refDistance
            distances[0] = (.scaleFactor() * whole) >> 8
            distances[1] = Math.max(whole - distances[0] - 1, 0)
        }

        for direction in 2_u64
        {
            let index = cast(u64, Math.min(distances[direction], 3))
            if direction == Backward and not .header.isSecond
            {
                .fieldScales[direction, 0] = FieldScale{near: BackSame[index]}
                .fieldScales[direction, 1] = FieldScale{BackNear[index], BackFar[index], BackZoneX[index], BackZoneY[index], BackOffsetX[index], BackOffsetY[index]}
                continue
            }

            // The second field of a bidirectional picture stands before the fields that follow it as
            // a first field stands after the ones that precede it.
            if direction == Backward or not .header.isSecond
            {
                .fieldScales[direction, 0] = FieldScale{FirstSameNear[index], FirstSameFar[index], FirstZoneX[index], FirstZoneY[index], FirstOffsetX[index], FirstOffsetY[index]}
                .fieldScales[direction, 1] = FieldScale{near: FirstNear[index]}
            }
            else
            {
                .fieldScales[direction, 0] = FieldScale{SecondSameNear[index], SecondSameFar[index], SecondZoneX[index], SecondZoneY[index], SecondOffsetX[index], SecondOffsetY[index]}
                .fieldScales[direction, 1] = FieldScale{near: SecondNear[index]}
            }
        }
    }

    // Returns the place of a bidirectional picture between its references in 256ths, figure 70.
    mtd const scaleFactor()->s32
    {
        const Reciprocals = [256_s32, 128, 85, 64, 51, 43, 37, 32]
        return .header.numerator * Reciprocals[Math.clamp(.header.denominator, 1, 8) - 1]
    }

    // Returns the vector of a neighbour in an interlaced frame, figures 134 to 144. `side` and
    // `half` choose the block of a macroblock with four vectors, and `field` the one for a field.
    private mtd const frameCandidate(direction: u64, column, row, side, half: s32, field: s32, isField: bool)->Vector
    {
        let x   = column * 2 + side
        let y   = row * 2
        let top = .vectorAt(direction, x, y)
        if top.isIntra or not top.isField
        {
            return top.isIntra ? top : .vectorAt(direction, x, y + half)
        }

        if isField
        {
            return .vectorAt(direction, x, y + field)
        }

        let bottom = .vectorAt(direction, x, y + 1)
        return makeVector((cast(s32, top.x) + bottom.x + 1) >> 1, (cast(s32, top.y) + bottom.y + 1) >> 1)
    }

    // Predicts a vector of an interlaced frame, section 10.7.3.5. `block` is the one of the four
    // blocks it moves; the vector of a whole macroblock is that of the first block, and those of
    // two fields are those of the first and the third.
    mtd const predictFrame(direction: u64, block: u32, isField: bool)->Vector
    {
        var near: [3] Vector
        var count = 0_u64

        func add(near: *[3] Vector, count: *u64, vector: Vector)
        {
            if not vector.isIntra
            {
                (deref near)[deref count] = vector
                deref count += 1
            }
        }

        let x    = .column * 2
        let y    = .row * 2
        let side = cast(s32, block & 1)
        let half = cast(s32, block >> 1)
        if side
        {
            add(ref near, ref count, .vectorAt(direction, x, y + half))
        }
        else if .column > 0
        {
            add(ref near, ref count, .frameCandidate(direction, .column - 1, .row, 1, half, half, isField))
        }

        if half and not isField
        {
            add(ref near, ref count, .vectorAt(direction, x, y))
            add(ref near, ref count, .vectorAt(direction, x + 1, y))
        }
        else if .row > .firstRow
        {
            add(ref near, ref count, .frameCandidate(direction, .column, .row - 1, side, 1, half, isField))
            if .column + 1 < .columns
            {
                add(ref near, ref count, .frameCandidate(direction, .column + 1, .row - 1, 0, 1, half, isField))
            }
            else if .column > 0
            {
                add(ref near, ref count, .frameCandidate(direction, .column - 1, .row - 1, 1, 1, half, isField))
            }
        }

        if not count
        {
            return {}
        }

        var opposites = 0_u64
        for index in count where near[index].y & 4
        {
            opposites += 1
        }

        if count > 1 and (not isField or (count == 3 and (not opposites or opposites == 3)))
        {
            return makeVector(median3(near[0].x, near[1].x, near[2].x), median3(near[0].y, near[1].y, near[2].y))
        }

        // Fields take the first neighbour that refers to the field most of them refer to.
        let isOpposite = opposites * 2 > count
        for index in count where (near[index].y & 4 != 0) == isOpposite
        {
            return makeVector(near[index].x, near[index].y)
        }

        return makeVector(near[0].x, near[0].y)
    }
}
