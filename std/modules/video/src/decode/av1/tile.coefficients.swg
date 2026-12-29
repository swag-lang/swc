//! Format: AV1 transform coefficients.
//! Role: Reads the coefficients of a transform block and scales them back.
//
#global namespace Av1
#global internal

using Core, Core.Errors, Core.Math

// How the coefficients of a transform relate to their neighbors.
private enum TransformClass: u32
{
    Both     // They fall off in both directions.
    Rows     // Only the rows are transformed.
    Columns
}

private const TransformClasses: [16] TransformClass = [
    .Both, .Both, .Both, .Both, .Both, .Both, .Both, .Both, .Both, .Both,
    .Columns, .Rows, .Columns, .Rows, .Columns, .Rows]

// The transform kinds each table codes, by its symbols.
private const InterKinds16: [16] TransformType = [
    .Identity, .DctIdentity, .IdentityDct, .AdstIdentity, .IdentityAdst, .FlipAdstIdentity, .IdentityFlipAdst, .DctDct,
    .AdstDct, .DctAdst, .FlipAdstDct, .DctFlipAdst, .AdstAdst, .FlipAdstFlipAdst, .AdstFlipAdst, .FlipAdstAdst]
private const InterKinds12: [12] TransformType = [
    .Identity, .DctIdentity, .IdentityDct, .DctDct, .AdstDct, .DctAdst, .FlipAdstDct, .DctFlipAdst,
    .AdstAdst, .FlipAdstFlipAdst, .AdstFlipAdst, .FlipAdstAdst]
private const IntraKinds7: [7] TransformType = [.Identity, .DctDct, .DctIdentity, .IdentityDct, .AdstAdst, .AdstDct, .DctAdst]
private const IntraKinds5: [5] TransformType = [.Identity, .DctDct, .AdstAdst, .AdstDct, .DctAdst]

// The kinds the chroma of an intra block takes from its mode.
private const ModeKinds: [14] TransformType = [
    .DctDct, .AdstDct, .DctAdst, .DctDct, .AdstAdst, .AdstDct, .DctAdst, .DctAdst, .AdstDct,
    .AdstAdst, .AdstDct, .DctAdst, .AdstAdst, .DctDct]

// The groups of kinds a transform can use, from the most limited.
private enum TransformSet: u32
{
    Dct
    Inter2
    Inter12
    Inter16
    Intra5
    Intra7
}

private const SetKinds: [6] u16 = [0x0001, 0x0201, 0x0FFF, 0xFFFF, 0x020F, 0x0E0F]

// The scans of transforms of up to 32 samples a side, from the low frequencies on. Thinner sizes than
// square follow their shape along every diagonal; squares alternate.
private const ScanSizes: [14] TransformSize = [
    .Size4x4, .Size8x8, .Size16x16, .Size32x32, .Size4x8, .Size8x4, .Size8x16, .Size16x8,
    .Size16x32, .Size32x16, .Size4x16, .Size16x4, .Size8x32, .Size32x8]
private const Scans = makeScans()

private struct ScanTable
{
    starts:    [19] u16
    positions: [3344] u16
}

#[Swag.ConstExpr]
private func makeScans()->ScanTable
{
    var result: ScanTable
    var next:   u32
    for size in ScanSizes
    {
        let widthLog2 = cast(u32, TransformWidthLog2[cast(u32, size)])
        let width     = 1_u32 << widthLog2
        let height    = 1_u32 << TransformHeightLog2[cast(u32, size)]
        result.starts[cast(u32, size)] = cast(u16, next)
        for diagonal in width + height - 1
        {
            let upwards = width == height ? diagonal & 1 == 0 : width > height
            let first   = diagonal + 1 > width ? diagonal + 1 - width : 0
            let end     = min(diagonal + 1, height)
            for index in end - first
            {
                let row = upwards ? end - 1 - index : first + index
                result.positions[next] = cast(u16, (row << widthLog2) + diagonal - row)
                next += 1
            }
        }
    }

    // Longer sides code their first 32 coefficients.
    result.starts[cast(u32, TransformSize.Size64x64)] = result.starts[cast(u32, TransformSize.Size32x32)]
    result.starts[cast(u32, TransformSize.Size32x64)] = result.starts[cast(u32, TransformSize.Size32x32)]
    result.starts[cast(u32, TransformSize.Size64x32)] = result.starts[cast(u32, TransformSize.Size32x32)]
    result.starts[cast(u32, TransformSize.Size16x64)] = result.starts[cast(u32, TransformSize.Size16x32)]
    result.starts[cast(u32, TransformSize.Size64x16)] = result.starts[cast(u32, TransformSize.Size32x16)]
    return result
}

// The first context of a coefficient by its row and column, for square, tall and wide transforms.
private const PositionContexts: [3, 25] u8 = [
    [0, 1, 6, 6, 21, 1, 6, 6, 21, 21, 6, 6, 21, 21, 21, 6, 21, 21, 21, 21, 21, 21, 21, 21, 21],
    [0, 11, 11, 11, 11, 11, 11, 11, 11, 11, 6, 6, 21, 21, 21, 6, 21, 21, 21, 21, 21, 21, 21, 21, 21],
    [0, 16, 6, 6, 21, 16, 16, 6, 21, 21, 16, 16, 21, 21, 21, 16, 16, 21, 21, 21, 16, 16, 21, 21, 21]]

private const LevelStride = 36_u32

// What reading the coefficients of a transform leaves to its inverse.
struct ResidualBlock
{
    kind:    TransformType
    columns: u32     // The leading columns and rows that hold every coefficient, or zero without any.
    rows:    u32
}

impl Tile
{
    // The kinds of transform a size allows in the block.
    private mtd transformSet(size: TransformSize)->TransformSet
    {
        let width   = cast(u32, TransformWidthLog2[cast(u32, size)])
        let height  = cast(u32, TransformHeightLog2[cast(u32, size)])
        let reduced = .state.header.reducedTransforms
        let long    = max(width, height)
        let short   = min(width, height)
        if long > 5
        {
            return .Dct
        }

        if .block.info.isInter
        {
            return reduced or long == 5 ? .Inter2 : (short == 4 ? .Inter12 : .Inter16)
        }

        return long == 5 ? .Dct : (reduced or short == 4 ? .Intra5 : .Intra7)
    }

    private mtd readTransformKind(size: TransformSize)->TransformType
    {
        let block  = ref .block
        let info   = block.info
        let modes  = ref .symbols.modes
        let reader = ref .reader
        let header = ref .state.header
        let set    = .transformSet(size)
        if set == .Dct or not header.quantizerIndex(info.segment, header.quantization.baseIndex)
        {
            return .DctDct
        }

        let short = min(TransformWidthLog2[cast(u32, size)], TransformHeightLog2[cast(u32, size)]) - 2
        const RecursiveModes: [5] u8 = [0, 1, 2, 6, 0]
        let direction = block.recursive ? RecursiveModes[block.recursiveMode] : min(info.mode, 12_u8)
        switch set
        {
        case .Inter16: return InterKinds16[reader.read(ref modes.interTransformKind16[short, 0], 16)]
        case .Inter12: return InterKinds12[reader.read(ref modes.interTransformKind12[0], 12)]
        case .Inter2:  return reader.flag(ref modes.interTransformKind2[short, 0]) ? .DctDct : .Identity
        case .Intra7:  return IntraKinds7[reader.read(ref modes.intraTransformKind7[short, direction, 0], 7)]
        default:       return IntraKinds5[reader.read(ref modes.intraTransformKind5[short, direction, 0], 5)]
        }
    }

    // Finds the transform kind of a chroma block, at `column` and `row` in cells of its plane.
    private mtd chromaTransformKind(size: TransformSize, column, row: u32)->TransformType
    {
        let block    = ref .block
        let sequence = ref .state.sequence
        if block.lossless or max(TransformWidthLog2[cast(u32, size)], TransformHeightLog2[cast(u32, size)]) > 5
        {
            return .DctDct
        }

        var kind: TransformType
        if block.info.isInter
        {
            let x = max(column << sequence.shiftX, block.column) - block.column
            let y = max(row << sequence.shiftY, block.row) - block.row
            kind = .transformKinds[y * 32 + x]
        }
        else
        {
            kind = ModeKinds[block.chromaMode]
        }

        return (SetKinds[cast(u32, .transformSet(size))] >> cast(u8, kind)) & 1 ? kind : .DctDct
    }

    // Leaves the coefficient context of a transform to the blocks after it, inside of the frame.
    private mtd storeContexts(plane, column, row, columns, rows: u32, value: u8)
    {
        let state  = .state
        let shiftX = plane ? state.sequence.shiftX : 0
        let shiftY = plane ? state.sequence.shiftY : 0
        let mask   = 31_u32 >> shiftY
        Memory.set(.aboveCoefficients[plane].storage() + column, value, min(columns, (state.grid.columns >> shiftX) - column))
        Memory.set(cast([*] u8, ref .leftCoefficients[plane, row & mask]), value, min(rows, (state.grid.rows >> shiftY) - row))
    }

    // Forgets the coefficients before a block without residual.
    mtd clearContexts()
    {
        let block    = ref .block
        let sequence = ref .state.sequence
        .storeContexts(0, block.column, block.row, block.columns, block.rows, 0)
        if block.hasChroma
        {
            for plane in 1_u32 until 3
            {
                let columns = max(block.columns >> sequence.shiftX, 1_u32)
                let rows    = max(block.rows >> sequence.shiftY, 1_u32)
                .storeContexts(plane, block.column >> sequence.shiftX, block.row >> sequence.shiftY, columns, rows, 0)
            }
        }
    }

    // Reads the coefficients of a transform into [[Tile.coefficients]], at `column` and `row` in cells of its plane.
    mtd readCoefficients(plane, column, row: u32, size: TransformSize)->ResidualBlock fail
    {
        let state      = .state
        let block      = ref .block
        let reader     = ref .reader
        let symbols    = ref .symbols.coefficients
        let sizeIndex  = cast(u32, size)
        let fullWidth  = cast(u32, TransformWidthLog2[sizeIndex])
        let fullHeight = cast(u32, TransformHeightLog2[sizeIndex])
        let columns    = 1_u32 << (fullWidth - 2)
        let rows       = 1_u32 << (fullHeight - 2)
        let above      = .aboveCoefficients[plane].storage() + column
        let left       = cast([*] const u8, ref .leftCoefficients[plane, row & (31_u32 >> (plane ? state.sequence.shiftY : 0))])
        let chroma     = cast(u32, plane != 0)
        let sizeClass  = (min(fullWidth, fullHeight) + max(fullWidth, fullHeight) + 1) / 2 - 2

        // The contexts sum up what the blocks before left.
        var aboveLevel: u32
        var leftLevel:  u32
        var sign:       s32
        for index in columns
        {
            let value = cast(u32, above[index])
            aboveLevel = max(aboveLevel, value & 63)
            sign       += cast(s32, value >> 7) - cast(s32, (value >> 6) & 1)
        }

        for index in rows
        {
            let value = cast(u32, left[index])
            leftLevel = max(leftLevel, value & 63)
            sign      += cast(s32, value >> 7) - cast(s32, (value >> 6) & 1)
        }

        var context: u32
        if not plane
        {
            if columns != block.columns or rows != block.rows
            {
                let long  = max(aboveLevel, leftLevel)
                let short = min(aboveLevel, leftLevel)
                context = not long ? 1 : (not short ? 2 + cast(u32, long > 3) : (long <= 3 ? 4 : (short <= 3 ? 5 : 6)))
            }
        }
        else
        {
            let whole = max(block.columns >> state.sequence.shiftX, 1_u32) * max(block.rows >> state.sequence.shiftY, 1_u32)
            context = 7 + cast(u32, aboveLevel != 0) + cast(u32, leftLevel != 0) + (whole > columns * rows ? 3 : 0)
        }

        if reader.flag(ref symbols.zeroBlock[sizeClass, context, 0])
        {
            if not plane
            {
                .storeTransformKind(column, row, columns, rows, .DctDct)
            }

            .storeContexts(plane, column, row, columns, rows, 0)
            return {}
        }

        var kind = TransformType.DctDct
        if plane
        {
            kind = .chromaTransformKind(size, column, row)
        }
        else
        {
            kind = block.lossless ? .DctDct : .readTransformKind(size)
            .storeTransformKind(column, row, columns, rows, kind)
        }

        let transformClass = TransformClasses[cast(u32, kind)]
        let flat           = cast(u32, transformClass != .Both)
        let widthLog2      = min(fullWidth, 5_u32)
        let heightLog2     = min(fullHeight, 5_u32)
        let sizeLog2       = widthLog2 + heightLog2
        var count: u32
        switch sizeLog2 - 4
        {
        case 0:  count = reader.read(ref symbols.end16[chroma, flat, 0], 5)
        case 1:  count = reader.read(ref symbols.end32[chroma, flat, 0], 6)
        case 2:  count = reader.read(ref symbols.end64[chroma, flat, 0], 7)
        case 3:  count = reader.read(ref symbols.end128[chroma, flat, 0], 8)
        case 4:  count = reader.read(ref symbols.end256[chroma, flat, 0], 9)
        case 5:  count = reader.read(ref symbols.end512[chroma, 0], 10)
        default: count = reader.read(ref symbols.end1024[chroma, 0], 11)
        }

        if count < 2
        {
            count += 1
        }
        else
        {
            let width = count - 1
            let high  = cast(u32, reader.flag(ref symbols.endExtra[sizeClass, chroma, width - 1, 0]))
            count = (1_u32 << width) + (high << (width - 1)) + reader.literal(width - 1) + 1
        }

        // The levels keep a margin past their last row and column for the contexts. Each one holds its
        // value up to 15 in the low bits, and its value up to three above them.
        let levels:    [*] u8        = ref .levels[0]
        let mask                     = (1_u32 << widthLog2) - 1
        let positions: [*] const u16 = ref Scans.positions[Scans.starts[sizeIndex]]
        let shape                    = cast([*] const u8, PositionContexts[fullWidth == fullHeight ? 0 : (fullWidth < fullHeight ? 1 : 2)].buffer)
        let baseTable: [*] u16       = ref symbols.base[sizeClass, chroma, 0, 0]
        let highTable: [*] u16       = ref symbols.range[min(sizeClass, 3_u32), chroma, 0, 0]
        Memory.set(levels, 0, LevelStride * ((1_u32 << heightLog2) + 4))
        var tokenCount: u32
        var lastColumn: u32
        var lastRow:    u32
        var index = count
        while index
        {
            index -= 1
            var position: u32
            switch transformClass
            {
            case .Both:    position = positions[index]
            case .Columns: position = index
            case .Rows:    position = ((index & ((1_u32 << heightLog2) - 1)) << widthLog2) + (index >> heightLog2)
            }

            let x     = position & mask
            let y     = position >> widthLog2
            let level = levels + y * LevelStride + x
            var near:  u32
            var value: u32
            if index + 1 == count
            {
                let place = not index ? 0_u32 : (index <= 1_u32 << (sizeLog2 - 3) ? 1_u32 : (index <= 1_u32 << (sizeLog2 - 2) ? 2_u32 : 3_u32))
                value = reader.read(ref symbols.baseEnd[sizeClass, chroma, place, 0], 3) + 1
            }
            else
            {
                near = cast(u32, level[1]) + level[LevelStride]
                var wide: u32
                switch transformClass
                {
                case .Both:
                    near += level[LevelStride + 1]
                    wide = near + level[2] + level[2 * LevelStride]

                case .Rows:
                    near += level[2]
                    wide = near + level[3] + level[4]

                case .Columns:
                    near += level[2 * LevelStride]
                    wide = near + level[3 * LevelStride] + level[4 * LevelStride]
                }

                var place = wide > 512 ? 4 : (wide + 64) >> 7
                switch transformClass
                {
                case .Both:    place = position ? place + shape[min(y, 4_u32) * 5 + min(x, 4_u32)] : 0
                case .Rows:    place += 26 + 5 * min(x, 2_u32)
                case .Columns: place += 26 + 5 * min(y, 2_u32)
                }

                value = reader.read(baseTable + place * 4, 4)
            }

            if value == 3
            {
                let sum   = near & 63
                var place = sum > 12 ? 6 : (sum + 1) >> 1
                if position
                {
                    let isLow = transformClass == .Both ? x < 2 and y < 2 : (transformClass == .Rows ? not x : not y)
                    place += isLow ? 7 : 14
                }

                for _ in 4
                {
                    let more = reader.read(highTable + place * 4, 4)
                    value += more
                    if more < 3
                    {
                        break
                    }
                }
            }

            if value
            {
                level[0]   = cast(u8, value | min(value, 3_u32) << 6)
                .tokens[tokenCount] = (value << 16) | position
                tokenCount += 1
                lastColumn = max(lastColumn, x)
                lastRow    = max(lastRow, y)
            }
        }

        // The signs and the rest of large levels come from the low frequencies on.
        let isLong = fullWidth + fullHeight
        let shift  = isLong > 10 ? 2_u32 : (isLong > 8 ? 1_u32 : 0_u32)
        let factors:  [*] const u32 = ref .factors[block.info.segment, plane, 0]
        let offset = cast(u32, kind) < cast(u32, TransformType.Identity) and not block.lossless ? state.matrixOffsets[plane, sizeIndex] : NoMatrix
        let matrix = offset == NoMatrix ? null : state.matrices.storage() + offset
        let limit  = 1_s32 << (state.sequence.bitDepth + 7)
        var total:    u32
        var category: u32
        while tokenCount
        {
            tokenCount -= 1
            let token    = .tokens[tokenCount]
            let position = token & 0xFFFF
            var value    = token >> 16
            var negative: bool
            if not position
            {
                negative = reader.flag(ref symbols.dcSign[chroma, sign < 0 ? 1 : (sign > 0 ? 2 : 0), 0])
                category = negative ? 0x40 : 0x80
            }
            else
            {
                negative = reader.half()
            }

            if value == 15
            {
                var width: u32
                while not reader.half()
                {
                    width += 1
                    if width == 20
                    {
                        fail InvalidFormatError{"AV1 coefficient is too large"}
                    }
                }

                value = ((1_u32 << width) | reader.literal(width)) + 14
                value &= 0xFFFFF
            }

            total += min(value, 63_u32)
            var factor = factors[cast(u32, position != 0)]
            if matrix
            {
                factor = (factor * matrix[position] + 16) >> 5
            }

            let scaled = cast(s32, cast(u32, (cast(u64, value) * factor) & 0xFFFFFF) >> shift)
            .coefficients[position] = negative ? -min(scaled, limit) : min(scaled, limit - 1)
        }

        .storeContexts(plane, column, row, columns, rows, cast(u8, min(total, 63_u32) | category))
        return {kind, lastColumn + 1, lastRow + 1}
    }

    private mtd storeTransformKind(column, row, columns, rows: u32, kind: TransformType)
    {
        if .block.info.isInter
        {
            for line in rows
            {
                Memory.set(cast([*] u8, ref .transformKinds[(row - .block.row + line) * 32 + column - .block.column]), cast(u8, kind), columns)
            }
        }
    }
}
