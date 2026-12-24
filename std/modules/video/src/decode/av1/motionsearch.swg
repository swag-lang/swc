//! Format: AV1 motion vector prediction.
//! Role: Ranks the motion of the neighbors of a block and of earlier frames as predictors of its own.
//
#global namespace Av1
#global internal

using Core, Core.Math

private const StackSize     = 8_u32
private const NearestWeight = 640_u32     // Sorts the closest neighbors before the others.

struct MotionPair
{
    vectors: [2] MotionVector
}

impl MotionPair
{
    #[Swag.Inline]
    mtd const matches(other: *const MotionPair)->bool
    {
        return .vectors[0].matches(other.vectors[0]) and .vectors[1].matches(other.vectors[1])
    }
}

// The search of one block. Its candidates and contexts stay valid until the next search.
struct MotionSearch
{
    state:            *FrameState
    firstColumn:      u32     // The bounds of the tile, in 4x4 cells.
    endColumn:        u32
    firstRow:         u32
    endRow:           u32
    column:           u32
    row:              u32
    columns:          u32     // The size of the block, in cells.
    rows:             u32
    references:       [2] s8
    frameMotion:      MotionPair     // The global motion toward each reference.
    stack:            [9] MotionPair
    weights:          [9] u32
    count:            u32
    newContext:       u32
    globalContext:    u32
    referenceContext: u32
    samples:          [8, 4] s32     // For [[fitWarpModel]].
    sampleCount:      u32
    foundMatch:       bool
    foundNew:         bool
}

impl MotionSearch
{
    #[Swag.Inline]
    mtd const contains(column, row: s32)->bool
    {
        return column >= cast(s32, .firstColumn) and
               column < cast(s32, .endColumn) and
               row >= cast(s32, .firstRow) and
               row < cast(s32, .endRow)
    }

    #[Swag.Inline]
    private mtd const isCompound()->bool => .references[1] > IntraReference

    // Drops the bits that the precision of the frame leaves out.
    private mtd const lowerPrecision(vector: MotionVector)->MotionVector
    {
        let header = ref .state.header
        if header.highPrecisionMotion
        {
            return vector
        }

        if header.integerMotion
        {
            return {roundToSample(vector.row), roundToSample(vector.column)}
        }

        return {dropEighth(vector.row), dropEighth(vector.column)}
    }

    private mtd findGlobal(reference: s8)->MotionVector
    {
        if reference <= IntraReference
        {
            return {}
        }

        let header = ref .state.header
        let motion = ref header.globalMotion[reference]
        let values = motion.parameters
        if motion.kind == .Identity
        {
            return {}
        }

        if motion.kind == .Translation
        {
            return .lowerPrecision({cast #wrap(s16, values[0] >> 13), cast #wrap(s16, values[1] >> 13)})
        }

        let x          = cast(s64, .column * 4 + .columns * 2) - 1
        let y          = cast(s64, .row * 4 + .rows * 2) - 1
        let horizontal = (values[2] - 65536) * x + values[3] * y + values[0]
        let vertical   = values[4] * x + (values[5] - 65536) * y + values[1]
        let shift      = header.highPrecisionMotion ? 13_u32 : 14_u32
        let scale      = header.highPrecisionMotion ? 1_s64 : 2_s64
        return .lowerPrecision({
            cast #wrap(s16, roundShiftSymmetric(vertical, shift) * scale),
            cast #wrap(s16, roundShiftSymmetric(horizontal, shift) * scale)})
    }

    // Adds a candidate, or its weight when the stack has it already.
    private mtd add(pair: MotionPair, weight: u32)
    {
        for index in .count where .stack[index].matches(ref pair)
        {
            .weights[index] += weight
            return
        }

        if .count < StackSize
        {
            .stack[.count]   = pair
            .weights[.count] = weight
            .count           += 1
        }
    }

    // Adds the motion of a decoded cell when it has the references of the block.
    private mtd addNeighbor(column, row, weight: u32)
    {
        let block = .state.grid.at(column, row)
        if not block.isInter
        {
            return
        }

        let isGlobal = (block.mode == GlobalMotionMode or block.mode == GlobalGlobalMotion) and min(block.columns(), block.rows()) >= 2
        if .isCompound()
        {
            if block.references[0] != .references[0] or block.references[1] != .references[1]
            {
                return
            }

            var pair: MotionPair
            for list in 2_u32
            {
                let replaces = isGlobal and .state.header.globalMotion[.references[list]].kind > .Translation
                pair.vectors[list] = replaces ? .frameMotion.vectors[list] : .lowerPrecision(block.motion[list])
            }

            .foundMatch = true
            .foundNew   = .foundNew or isNewMotion(block.mode)
            .add(pair, weight)
            return
        }

        for list in 2_u32 where block.references[list] == .references[0]
        {
            let replaces = isGlobal and .state.header.globalMotion[.references[0]].kind > .Translation
            var pair: MotionPair
            pair.vectors[0] = replaces ? .frameMotion.vectors[0] : .lowerPrecision(block.motion[list])
            .foundMatch     = true
            .foundNew       = .foundNew or isNewMotion(block.mode)
            .add(pair, weight)
        }
    }

    private mtd scanRow(distance: s32)
    {
        let far     = distance < -1
        let row     = cast(s32, .row) + distance + (far ? cast(s32, .row & 1) : 0)
        let offset  = far ? 1 - (.column & 1) : 0
        let end     = min(.columns, .state.header.columns - .column, 16_u32)
        let minimum = .columns >= 16 ? 4_u32 : (far ? 2_u32 : 1_u32)
        var index: u32
        while index < end and .contains(cast(s32, .column + offset + index), row)
        {
            let column = .column + offset + index
            let block  = .state.grid.at(column, cast(u32, row))
            let length = max(min(.columns, block.columns()), minimum)
            .addNeighbor(column, cast(u32, row), length * 2)
            index += length
        }
    }

    private mtd scanColumn(distance: s32)
    {
        let far     = distance < -1
        let column  = cast(s32, .column) + distance + (far ? cast(s32, .column & 1) : 0)
        let offset  = far ? 1 - (.row & 1) : 0
        let end     = min(.rows, .state.header.rows - .row, 16_u32)
        let minimum = .rows >= 16 ? 4_u32 : (far ? 2_u32 : 1_u32)
        var index: u32
        while index < end and .contains(column, cast(s32, .row + offset + index))
        {
            let row    = .row + offset + index
            let block  = .state.grid.at(cast(u32, column), row)
            let length = max(min(.rows, block.rows()), minimum)
            .addNeighbor(cast(u32, column), row, length * 2)
            index += length
        }
    }

    private mtd scanCorner(column, row: s32)
    {
        if .contains(column, row) and .state.grid.isDecoded(cast(u32, column), cast(u32, row))
        {
            .addNeighbor(cast(u32, column), cast(u32, row), 4)
        }
    }

    // Adds the projected motion of a square at an offset from the block.
    private mtd addTemporal(columnOffset, rowOffset: s32)
    {
        let column = (cast(s32, .column) + columnOffset) | 1
        let row    = (cast(s32, .row) + rowOffset) | 1
        if not .contains(column, row)
        {
            return
        }

        let state     = .state
        let header    = ref state.header
        let isCurrent = not columnOffset and not rowOffset
        if isCurrent
        {
            .globalContext = 1
        }

        let motion = state.motionField[cast(u64, row >> 1) * (header.columns >> 1) + cast(u64, column >> 1)]
        if not motion.distance
        {
            return
        }

        var pair: MotionPair
        var close = true
        for list in .isCompound() ? 2_u32 : 1_u32
        {
            let span   = state.sequence.distance(header.orderHint, header.orderHints[.references[list]])
            let vector = .lowerPrecision(projectMotion(motion.vector, span, motion.distance))
            let whole  = .frameMotion.vectors[list]
            pair.vectors[list] = vector
            close = close and
                    abs(cast(s32, vector.row) - whole.row) < 16 and
                    abs(cast(s32, vector.column) - whole.column) < 16
        }

        if isCurrent
        {
            .globalContext = close ? 0 : 1
        }

        .add(pair, 2)
    }

    private mtd scanTemporal()
    {
        let columns    = cast(s32, .columns)
        let rows       = cast(s32, .rows)
        let columnStep = columns >= 16 ? 4_s32 : 2_s32
        let rowStep    = rows >= 16 ? 4_s32 : 2_s32
        var row: s32
        while row < min(rows, 16_s32)
        {
            var column: s32
            while column < min(columns, 16_s32)
            {
                .addTemporal(column, row)
                column += columnStep
            }

            row += rowStep
        }

        if columns < 2 or columns >= 16 or rows < 2 or rows >= 16
        {
            return
        }

        // Three squares around the block, as long as they share its square of 64 samples.
        let offsets: [3, 2] s32 = [[-2, rows], [columns, rows], [columns, rows - 2]]
        for index in 3_u32
        {
            let left = cast(s32, .column & 15) + offsets[index, 0]
            let top  = cast(s32, .row & 15) + offsets[index, 1]
            if left >= 0 and left < 16 and top < 16
            {
                .addTemporal(offsets[index, 0], offsets[index, 1])
            }
        }
    }

    // Sorts a part of the stack by decreasing weight and keeps the order of equal ones.
    private mtd sort(first, end: u32)
    {
        for index in first + 1 until max(end, first + 1)
        {
            let pair   = .stack[index]
            let weight = .weights[index]
            var slot   = index
            while slot > first and .weights[slot - 1] < weight
            {
                .stack[slot]   = .stack[slot - 1]
                .weights[slot] = .weights[slot - 1]
                slot           -= 1
            }

            .stack[slot]   = pair
            .weights[slot] = weight
        }
    }

    // Completes a stack of less than two candidates with motion toward other references.
    private mtd extend()
    {
        let header   = ref .state.header
        let compound = .isCompound()
        var same:       [2, 2] MotionVector
        var other:      [2, 2] MotionVector
        var sameCount:  [2] u32
        var otherCount: [2] u32
        let limit    = min(min(.columns, .rows, 16_u32), header.columns - .column, header.rows - .row)
        for pass in 2_u32
        {
            var index: u32
            while index < limit and .count < 2
            {
                let column = cast(s32, .column) + (pass ? -1 : cast(s32, index))
                let row    = cast(s32, .row) + (pass ? cast(s32, index) : -1)
                if not .contains(column, row)
                {
                    break
                }

                let block = .state.grid.at(cast(u32, column), cast(u32, row))
                index += pass ? block.rows() : block.columns()
                for list in 2_u32 where block.references[list] > IntraReference
                {
                    let reference = block.references[list]
                    let vector    = block.motion[list]
                    let follows   = header.referencesFollow[reference]
                    if not compound
                    {
                        var pair: MotionPair
                        pair.vectors[0] = follows != header.referencesFollow[.references[0]] ? vector.opposite() : vector
                        .addExtra(pair)
                        continue
                    }

                    for target in 2_u32
                    {
                        if reference == .references[target] and sameCount[target] < 2
                        {
                            same[target, sameCount[target]] = vector
                            sameCount[target] += 1
                        }
                        else if otherCount[target] < 2
                        {
                            other[target, otherCount[target]] = follows != header.referencesFollow[.references[target]] ? vector.opposite() : vector
                            otherCount[target] += 1
                        }
                    }
                }
            }
        }

        if not compound
        {
            for index in .count until 2
            {
                .stack[index].vectors[0] = .frameMotion.vectors[0]
            }

            return
        }

        var pairs: [2] MotionPair
        for target in 2_u32
        {
            for index in 2_u32
            {
                let rest = index - min(index, sameCount[target])
                pairs[index].vectors[target] = index < sameCount[target] ? same[target, index] : (rest < otherCount[target] ? other[target, rest] : .frameMotion.vectors[target])
            }
        }

        if .count == 1
        {
            .stack[1]   = pairs[cast(u32, pairs[0].matches(ref .stack[0]))]
            .weights[1] = 2
        }
        else
        {
            .stack[0]   = pairs[0]
            .stack[1]   = pairs[1]
            .weights[0] = 2
            .weights[1] = 2
        }

        .count = 2
    }

    // Unlike [[add]], a repeated candidate gains no weight.
    private mtd addExtra(pair: MotionPair)
    {
        for index in .count where .stack[index].matches(ref pair)
        {
            return
        }

        .stack[.count]   = pair
        .weights[.count] = 2
        .count           += 1
    }

    // Finds the candidates of a block for the references it uses, up to eight in decreasing likelihood.
    mtd find(column, row, columns, rows: u32, references: [2] s8)
    {
        .column                 = column
        .row                    = row
        .columns                = columns
        .rows                   = rows
        .references             = references
        .count                  = 0
        .foundMatch             = false
        .foundNew               = false
        .frameMotion.vectors[0] = .findGlobal(references[0])
        .frameMotion.vectors[1] = .findGlobal(references[1])

        let left = cast(s32, column)
        let top  = cast(s32, row)
        .scanRow(-1)
        var foundAbove = .foundMatch
        .foundMatch = false
        .scanColumn(-1)
        var foundLeft = .foundMatch
        .foundMatch = false
        if max(columns, rows) <= 16
        {
            .scanCorner(left + cast(s32, columns), top - 1)
        }

        foundAbove = foundAbove or .foundMatch
        let closeMatches = cast(u32, foundAbove) + cast(u32, foundLeft)
        let nearest      = .count
        let isNew        = cast(u32, .foundNew)
        for index in nearest
        {
            .weights[index] += NearestWeight
        }

        .globalContext = 0
        if .state.header.motionFields
        {
            .scanTemporal()
        }

        .foundMatch = false
        .scanCorner(left - 1, top - 1)
        .scanRow(-3)
        foundAbove  = foundAbove or .foundMatch
        .foundMatch = false
        .scanColumn(-3)
        foundLeft   = foundLeft or .foundMatch
        .foundMatch = false
        if rows > 1
        {
            .scanRow(-5)
        }

        foundAbove  = foundAbove or .foundMatch
        .foundMatch = false
        if columns > 1
        {
            .scanColumn(-5)
        }

        foundLeft = foundLeft or .foundMatch
        let matches = cast(u32, foundAbove) + cast(u32, foundLeft)
        .sort(0, nearest)
        .sort(nearest, .count)
        if .count < 2
        {
            .extend()
        }

        .clampCandidates()
        switch closeMatches
        {
        case 0:
            .newContext       = min(matches, 1_u32)
            .referenceContext = matches

        case 1:
            .newContext       = 3 - isNew
            .referenceContext = 2 + matches

        default:
            .newContext       = 5 - isNew
            .referenceContext = 5
        }
    }

    // Keeps the candidates close to the frame.
    private mtd clampCandidates()
    {
        const Border = 128_s32
        let header = ref .state.header
        let width  = cast(s32, .columns * 32)
        let height = cast(s32, .rows * 32)
        let left   = -cast(s32, .column * 32) - Border - width
        let top    = -cast(s32, .row * 32) - Border - height
        let right  = cast(s32, header.columns * 32) - cast(s32, .column * 32) + Border
        let bottom = cast(s32, header.rows * 32) - cast(s32, .row * 32) + Border
        for index in .count
        {
            for list in .isCompound() ? 2_u32 : 1_u32
            {
                let vector = ref .stack[index].vectors[list]
                vector.row    = cast(s16, clamp(cast(s32, vector.row), top, bottom))
                vector.column = cast(s16, clamp(cast(s32, vector.column), left, right))
            }
        }
    }

    // The context of the choice between a candidate and the next ones.
    mtd const candidateContext(index: u32)->u32
    {
        if index + 1 >= .count
        {
            return 0
        }

        return .weights[index] < NearestWeight ? 2 : cast(u32, .weights[index + 1] < NearestWeight)
    }

    // Whether a block above or on the left can overlap its prediction with this one.
    mtd hasOverlap()->bool
    {
        let header = ref .state.header
        let grid   = ref .state.grid
        if .row > .firstRow
        {
            var column = .column
            while column < min(header.columns, .column + .columns)
            {
                let above = grid.at(column | 1, .row - 1)
                if above.usesReferences()
                {
                    return true
                }

                column += 2
            }
        }

        if .column > .firstColumn
        {
            var row = .row
            while row < min(header.rows, .row + .rows)
            {
                let left = grid.at(.column - 1, row | 1)
                if left.usesReferences()
                {
                    return true
                }

                row += 2
            }
        }

        return false
    }

    // Gathers the motion of the neighbors a warp model can follow.
    mtd findSamples(vector: MotionVector)
    {
        let grid   = ref .state.grid
        let left   = cast(s32, .column)
        let top    = cast(s32, .row)
        var corner = true
        var beside = true
        var scanned: u32
        .sampleCount = 0
        if .row > .firstRow
        {
            let above  = grid.at(.column, .row - 1)
            let source = above.columns()
            if .columns <= source
            {
                let offset = .column & (source - 1)
                corner = not offset
                beside = source - offset <= .columns
                .addSample(left, top - 1, vector, ref scanned)
            }
            else
            {
                var index: u32
                while index < min(.columns, .state.header.columns - .column)
                {
                    .addSample(left + cast(s32, index), top - 1, vector, ref scanned)
                    let block = grid.at(.column + index, .row - 1)
                    index += min(.columns, block.columns())
                }
            }
        }

        if .column > .firstColumn
        {
            let beyond = grid.at(.column - 1, .row)
            let source = beyond.rows()
            if .rows <= source
            {
                corner = corner and not (.row & (source - 1))
                .addSample(left - 1, top, vector, ref scanned)
            }
            else
            {
                var index: u32
                while index < min(.rows, .state.header.rows - .row)
                {
                    .addSample(left - 1, top + cast(s32, index), vector, ref scanned)
                    let block = grid.at(.column - 1, .row + index)
                    index += min(.rows, block.rows())
                }
            }
        }

        if corner
        {
            .addSample(left - 1, top - 1, vector, ref scanned)
        }

        if beside and max(.columns, .rows) <= 16
        {
            .addSample(left + cast(s32, .columns), top - 1, vector, ref scanned)
        }

        // Without any close motion the first one found serves.
        .sampleCount = not .sampleCount and scanned ? 1 : .sampleCount
    }

    private mtd addSample(column, row: s32, vector: MotionVector, scanned: *u32)
    {
        let grid = ref .state.grid
        if deref scanned >= 8 or
           not .contains(column, row) or
           not grid.isDecoded(cast(u32, column), cast(u32, row))
        {
            return
        }

        let block = grid.at(cast(u32, column), cast(u32, row))
        if block.references[0] != .references[0] or block.references[1] != NoReference
        {
            return
        }

        let threshold  = cast(s32, clamp(max(.columns, .rows) * 4, 16_u32, 112_u32))
        let motion     = block.motion[0]
        let difference = abs(cast(s32, motion.row) - vector.row) + abs(cast(s32, motion.column) - vector.column)
        let isClose    = difference <= threshold
        deref scanned += 1
        if not isClose and deref scanned > 1
        {
            return
        }

        let middleRow       = cast(s32, (cast(u32, row) & ~(block.rows() - 1)) * 4 + block.rows() * 2) - 1
        let middleColumn    = cast(s32, (cast(u32, column) & ~(block.columns() - 1)) * 4 + block.columns() * 2) - 1
        let sample: [*] s32 = ref .samples[.sampleCount, 0]
        sample[0]    = middleRow * 8
        sample[1]    = middleColumn * 8
        sample[2]    = middleRow * 8 + motion.row
        sample[3]    = middleColumn * 8 + motion.column
        .sampleCount += cast(u32, isClose)
    }
}

private func roundToSample(value: s16)->s16
{
    let magnitude = (abs(cast(s32, value)) + 3) >> 3
    return cast(s16, value > 0 ? magnitude * 8 : -magnitude * 8)
}

private func dropEighth(value: s16)->s16
{
    return cast(s16, value & 1 ? (value > 0 ? value - 1 : value + 1) : value)
}

#[Swag.Inline]
private func isNewMotion(mode: u8)->bool
{
    return mode == NewMotion or
           (mode >= NearestNewMotion and mode <= NewNearMotion) or
           mode == NewNewMotion
}

// Scales a motion vector that spans `distance` frames to `span` ones.
func projectMotion(vector: MotionVector, span: s32, distance: u32)->MotionVector
{
    const Inverses: [32] u16 = [
        0, 16384, 8192, 5461, 4096, 3276, 2730, 2340, 2048, 1820, 1638, 1489, 1365, 1260, 1170, 1092,
        1024, 963, 910, 862, 819, 780, 744, 712, 682, 655, 630, 606, 585, 564, 546, 528]
    const Limit = 16383_s64
    let factor = cast(s64, clamp(span, -31, 31)) * Inverses[min(distance, 31_u32)]
    let row    = roundShiftSymmetric(vector.row * factor, 14)
    let column = roundShiftSymmetric(vector.column * factor, 14)
    return {cast(s16, clamp(row, -Limit, Limit)), cast(s16, clamp(column, -Limit, Limit))}
}

impl FrameState
{
    // Projects the motion of the references onto the current frame.
    mtd projectMotionFields()
        where ends .motionField
    {
        let header = ref .header
        let count  = cast(u64, header.columns >> 1) * (header.rows >> 1)
        if not header.motionFields
        {
            return
        }

        .motionField.clear()
        .motionField.resize(count)
        let last = unwrap .references[LastReference]
        if last.header.orderHints[AlternateReference] != header.orderHints[GoldenReference]
        {
            discard .projectReference(LastReference, -1)
        }

        var left = 1_s32
        for reference in [BackwardReference, Alternate2Reference]
        {
            if header.referencesFollow[reference] and .projectReference(reference, 1)
            {
                left -= 1
            }
        }

        if header.referencesFollow[AlternateReference] and
           left >= 0 and
           .projectReference(AlternateReference, 1)
        {
            left -= 1
        }

        if left >= 0
        {
            discard .projectReference(Last2Reference, -1)
        }
    }

    private mtd projectReference(reference: s8, sign: s32)->bool
    {
        let header  = ref .header
        let source  = unwrap .references[reference]
        let hint    = header.orderHints[reference]
        let columns = cast(s32, header.columns >> 1)
        let rows    = cast(s32, header.rows >> 1)
        if source.header.columns != header.columns or
           source.header.rows != header.rows or
           source.header.isIntra()
        {
            return false
        }

        let toCurrent = .sequence.distance(hint, header.orderHint)
        if abs(toCurrent) > 31
        {
            return true
        }

        for row in rows
        {
            let line = source.motion.storage() + cast(u64, row) * cast(u64, columns)
            for column in columns
            {
                let saved = line[column]
                if saved.reference <= IntraReference
                {
                    continue
                }

                let distance = .sequence.distance(hint, source.header.orderHints[saved.reference])
                if distance <= 0 or distance > 31
                {
                    continue
                }

                let projected    = projectMotion(saved.vector, toCurrent * sign, cast(u32, distance))
                let targetRow    = row + sign * (projected.row / 64)
                let targetColumn = column + sign * (projected.column / 64)
                let firstRow     = row & ~7
                let firstColumn  = column & ~7
                let isInside     = targetRow >= firstRow and
                                   targetRow < min(firstRow + 8, rows) and
                                   targetColumn >= max(firstColumn - 8, 0) and
                                   targetColumn < min(firstColumn + 16, columns)
                if isInside
                {
                    .motionField[cast(u64, targetRow) * cast(u64, columns) + cast(u64, targetColumn)] = {
                        vector: saved.vector, distance: cast(u8, distance)}
                }
            }
        }

        return true
    }

    // Keeps the motion of the frame for later ones.
    mtd saveMotion()
        where ends any Picture.motion
    {
        const Limit = 4095_s32
        let picture = unwrap .picture
        let header  = ref .header
        let columns = header.columns >> 1
        let rows    = header.rows >> 1
        picture.motion.resize(cast(u64, columns) * rows)
        if header.isIntra()
        {
            return
        }

        var precedes: [8] bool
        for reference in 1_u32 until 8
        {
            precedes[reference] = .sequence.distance(header.orderHints[reference], header.orderHint) < 0
        }

        for row in rows
        {
            for column in columns
            {
                let block = .grid.at(column * 2 + 1, row * 2 + 1)
                var saved = SavedMotion{reference: NoReference}
                for list in 2_u32 where block.references[list] > IntraReference
                {
                    let reference = block.references[list]
                    let vector    = block.motion[list]
                    if precedes[reference] and
                       abs(cast(s32, vector.row)) <= Limit and
                       abs(cast(s32, vector.column)) <= Limit
                    {
                        saved = {vector, reference}
                    }
                }

                picture.motion[cast(u64, row) * columns + column] = saved
            }
        }
    }
}
