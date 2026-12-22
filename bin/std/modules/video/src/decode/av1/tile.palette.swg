//! Format: AV1 palettes.
//! Role: Reads the colors of a block and which one each of its samples takes.
//
#global namespace Av1
#global internal

using Core, Core.Math

impl Tile
{
    private mtd readPalettes()
    {
        let block   = ref .block
        let info    = block.info
        let modes   = ref .symbols.modes
        let reader  = ref .reader
        let context = cast(u32, BlockColumnsLog2[info.size]) + BlockRowsLog2[info.size] - 2
        if not info.mode
        {
            let above  = block.above
            let left   = block.left
            let beside = cast(u32, above and above.paletteSizes[0]) + cast(u32, left and left.paletteSizes[0])
            if reader.flag(ref modes.paletteLuma[context, beside, 0])
            {
                let count = reader.read(ref modes.paletteLumaSize[context, 0], 7) + 2
                info.paletteSizes[0] = cast(u8, count)
                .readColors(0, count)
            }
        }

        if block.hasChroma and
           not block.chromaMode and
           reader.flag(ref modes.paletteChroma[cast(u32, info.paletteSizes[0] != 0), 0])
        {
            let count = reader.read(ref modes.paletteChromaSize[context, 0], 7) + 2
            info.paletteSizes[1] = cast(u8, count)
            .readColors(1, count)
            .readLastColors(count)
        }

        for plane in 2_u32 where info.paletteSizes[plane]
        {
            var colors: [8] u16
            for index in 8_u32
            {
                colors[index] = .palettes[plane, index]
            }

            for column in block.columns
            {
                .abovePalettes[plane][block.column + column] = colors
            }

            for row in block.rows
            {
                .leftPalettes[plane, (block.row + row) & 31] = colors
            }
        }
    }

    // Merges the colors of both neighbors, in increasing order and without repeats.
    private mtd gatherColors(plane: u32, colors: [*] u16)->u32
    {
        let block      = ref .block
        let above      = block.above
        let left       = block.left
        let aboveCount = above and block.row & 15 ? cast(u32, above.paletteSizes[plane]) : 0
        let leftCount  = left ? cast(u32, left.paletteSizes[plane]) : 0
        var aboveIndex: u32
        var leftIndex:  u32
        var count:      u32
        while aboveIndex < aboveCount or leftIndex < leftCount
        {
            let first = aboveIndex < aboveCount ? cast(u32, .abovePalettes[plane][block.column][aboveIndex]) : Swag.U32.Max
            let other = leftIndex < leftCount ? cast(u32, .leftPalettes[plane, block.row & 31][leftIndex]) : Swag.U32.Max
            let color = min(first, other)
            aboveIndex += cast(u32, first == color)
            leftIndex  += cast(u32, other == color)
            if not count or colors[count - 1] != color
            {
                colors[count] = cast(u16, color)
                count         += 1
            }
        }

        return count
    }

    // Reads the colors of luma or of the first chroma plane.
    private mtd readColors(plane, count: u32)
    {
        let reader          = ref .reader
        let depth           = .state.sequence.bitDepth
        let limit           = 1_u32 << depth
        let colors: [*] u16 = ref .palettes[plane, 0]
        var known:  [16] u16
        let knownCount      = .gatherColors(plane, ref known[0])
        var index:  u32
        for candidate in knownCount
        {
            if index == count
            {
                break
            }

            if reader.half()
            {
                colors[index] = known[candidate]
                index         += 1
            }
        }

        let reused = index
        if index < count
        {
            var color = reader.literal(depth)
            colors[index] = cast(u16, color)
            index         += 1
            if index < count
            {
                // Luma colors differ, and those of chroma may repeat.
                let least = plane ? 0_u32 : 1_u32
                var width = depth - 3 + reader.literal(2)
                while index < count
                {
                    color         = min(color + reader.literal(width) + least, limit - 1)
                    colors[index] = cast(u16, color)
                    width         = min(width, bitsFor(limit - color - least))
                    index         += 1
                }
            }
        }

        // Merge both increasing runs.
        for position in reused until count
        {
            let color = colors[position]
            var slot  = position
            while slot and colors[slot - 1] > color
            {
                colors[slot] = colors[slot - 1]
                slot         -= 1
            }

            colors[slot] = color
        }
    }

    // Reads the colors of the last chroma plane, which follow those of the first one.
    private mtd readLastColors(count: u32)
    {
        let reader = ref .reader
        let depth  = .state.sequence.bitDepth
        let limit  = 1_s32 << depth
        let colors: [*] u16 = ref .palettes[2, 0]
        if not reader.half()
        {
            for index in count
            {
                colors[index] = cast(u16, reader.literal(depth))
            }

            return
        }

        let width = depth - 4 + reader.literal(2)
        var color = cast(s32, reader.literal(depth))
        colors[0] = cast(u16, color)
        for index in 1_u32 until count
        {
            var step = cast(s32, reader.literal(width))
            step          = step and reader.half() ? -step : step
            color         = (color + step) & (limit - 1)
            colors[index] = cast(u16, color)
        }
    }

    // Reads which color each sample takes, along the diagonals of the part inside of the frame.
    private mtd readColorMaps()
    {
        let block    = ref .block
        let sequence = ref .state.sequence
        for plane in 2_u32 where block.info.paletteSizes[plane]
        {
            let shiftX      = plane ? sequence.shiftX : 0
            let shiftY      = plane ? sequence.shiftY : 0
            let padX        = (block.columns * 4) >> shiftX < 4 ? 2_u32 : 0_u32
            let padY        = (block.rows * 4) >> shiftY < 4 ? 2_u32 : 0_u32
            let width       = ((block.columns * 4) >> shiftX) + padX
            let height      = ((block.rows * 4) >> shiftY) + padY
            let known       = ((block.knownColumns * 4) >> shiftX) + padX
            let rows        = ((block.knownRows * 4) >> shiftY) + padY
            let map: [*] u8 = ref .colorMaps[plane, 0]
            let count       = cast(u32, block.info.paletteSizes[plane])
            map[0] = cast(u8, .reader.bounded(count))
            for diagonal in 1_u32 until known + rows - 1
            {
                let last   = min(diagonal, known - 1)
                let first  = diagonal + 1 > rows ? diagonal + 1 - rows : 0
                var column = last + 1
                while column > first
                {
                    column -= 1
                    let row = diagonal - column
                    map[row * 64 + column] = .readColorIndex(plane, map, column, row, count)
                }
            }

            for row in rows
            {
                Memory.set(map + row * 64 + known, map[row * 64 + known - 1], width - known)
            }

            for row in rows until height
            {
                Memory.copy(map + row * 64, map + (rows - 1) * 64, width)
            }
        }
    }

    // The colors of the decoded neighbors come first, the most frequent one before the others.
    private mtd readColorIndex(plane: u32, map: [*] const u8, column, row: u32, count: u32)->u8
    {
        var order:   [3] u8
        var ranked:  u32
        var context: u32
        let position = row * 64 + column
        if row and column
        {
            let left   = map[position - 1]
            let above  = map[position - 64]
            let corner = map[position - 65]
            if left == above
            {
                order[0] = left
                order[1] = corner
                ranked   = left == corner ? 1 : 2
                context  = left == corner ? 4 : 3
            }
            else if left == corner or above == corner
            {
                order[0] = corner
                order[1] = left == corner ? above : left
                ranked   = 2
                context  = 2
            }
            else
            {
                order[0] = min(left, above)
                order[1] = max(left, above)
                order[2] = corner
                ranked   = 3
                context  = 1
            }
        }
        else
        {
            order[0] = column ? map[position - 1] : map[position - 64]
            ranked   = 1
        }

        let index = .reader.read(ref .symbols.modes.paletteColor[plane, count - 2, context, 0], count)
        if index < ranked
        {
            return order[index]
        }

        // The remaining colors keep their order.
        var skipped = index - ranked
        for color in count
        {
            var isRanked: bool
            for rank in ranked
            {
                isRanked = isRanked or order[rank] == color
            }

            if isRanked
            {
                continue
            }

            if not skipped
            {
                return cast(u8, color)
            }

            skipped -= 1
        }

        unreachable
    }

    // Paints a plane of the block with its palette.
    mtd paintPalette!{T}(plane: u32, destination: [*] T, stride, width, height: u32)
    {
        let colors: [*] const u16 = ref .palettes[plane, 0]
        let map:    [*] const u8  = ref .colorMaps[cast(u32, plane != 0), 0]
        for row in height
        {
            let line = destination + cast(u64, row) * stride
            for column in width
            {
                line[column] = cast(T, colors[map[row * 64 + column]])
            }
        }
    }
}

// Returns how many bits hold every value below `count`.
private func bitsFor(count: u32)->u32
{
    return count < 2 ? 0 : 32 - Swag.leadingZeros(count - 1)
}
