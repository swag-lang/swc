#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: The macroblocks of predicted and bidirectional interlaced frames, moved whole, by field or by block.
//! Not supported: The macroblocks of intra frames, which those of every intra picture are like.
//! Role: This file owns the syntax of the macroblocks of interlaced frames and the prediction of their samples.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

// What MBMODE states, tables 160 to 167.
private struct FrameMode
{
    isIntra:          bool
    isField:          bool     // Vectors move the lines of one field.
    isFour:           bool     // There is one vector for each block.
    hasVector:        bool
    hasPattern:       bool
    isFieldTransform: bool
}

impl SliceDecoder
{
    private mtd readFrameMode()->FrameMode fail
    {
        const FourModes = 15_s32
        const TwoModes  = 9_s32
        let hasFour = .header.fourVectors and not .header.isBidirectional()
        let entry   = hasFour ? .tables.fourVectorMode[.header.modeTable].read(ref .bits) : .tables.frameMode[.header.modeTable].read(ref .bits)
        if entry < 0
        {
            fail InvalidFormatError{"VC-1 macroblock has an invalid mode"}
        }

        if entry == (hasFour ? FourModes : TwoModes) - 1
        {
            return {isIntra: true}
        }

        if entry < 5
        {
            // One vector.
            return {hasVector: entry < 3, hasPattern: entry != 2, isFieldTransform: entry == 1 or entry == 4}
        }

        let group   = (entry - 5) / 3
        let coding  = (entry - 5) % 3
        let isField = group != 1
        return {isField: isField, isFour: group > 0, hasPattern: coding != 2, isFieldTransform: coding == 1 or (coding == 2 and isField)}
    }

    // Decodes a macroblock of an interlaced frame, tables 94 and 95.
    mtd decodeFrameMacroblock() fail
    {
        let place     = .place()
        let isSkipped = .header.skipPlane.flag(ref .bits, place)
        let mode      = isSkipped ? FrameMode{} : try .readFrameMode()
        if mode.isIntra
        {
            .setVectors(Forward, {isIntra: true})
            .setVectors(Backward, {isIntra: true})
            .macro.isFieldTransform = .bits.flag()
            if .bits.flag()
            {
                try .readPattern()
            }

            let predicts = .bits.flag()
            try .readQuantizer()
            try .decodeIntraBlocks(predicts)
            return
        }

        .macro.isFieldTransform = mode.isFieldTransform
        if .header.isBidirectional()
        {
            try .moveBidirectionalFrame(mode, isSkipped)
        }
        else
        {
            if mode.hasPattern
            {
                try .readPattern()
            }

            try .movePredictedFrame(mode)
        }

        if mode.hasPattern
        {
            try .readQuantizer()
            try .decodeInterBlocks()
        }
    }

    // Reads the vectors that a pattern announces, whose first bit is the highest of `count`.
    private mtd readVectorPattern(count: u32)->s32 fail
    {
        let coded = count == 4 ? .tables.fourBlocks[.header.fourTable].read(ref .bits) : .tables.twoBlocks[.header.twoTable].read(ref .bits)
        if coded < 0
        {
            fail InvalidFormatError{"VC-1 macroblock has an invalid set of vectors"}
        }

        return coded
    }

    private mtd readFrameMotion(direction: u64, block: u32, isField, isCoded: bool)->Vector fail
    {
        let code      = isCoded ? try .readFieldVector(false) : VectorCode{}
        let predictor = .predictFrame(direction, block, isField)
        var vector    = .addVector(predictor, code)
        vector.isField = isField
        return vector
    }

    private mtd movePredictedFrame(mode: FrameMode) fail
    {
        if not mode.isField and not mode.isFour
        {
            let vector = try .readFrameMotion(Forward, 0, false, mode.hasVector)
            .setVectors(Forward, vector)
            .compensateFrame(Forward, vector, false)
            return
        }

        if not mode.isFour
        {
            let coded = try .readVectorPattern(2)
            for field in 2_u32
            {
                let vector = try .readFrameMotion(Forward, field * 2, true, coded & (2_s32 >> field) != 0)
                .setVector(Forward, field * 2, vector)
                .setVector(Forward, field * 2 + 1, vector)
                .compensateFrameField(Forward, field, vector, false)
            }

            return
        }

        let coded = try .readVectorPattern(4)
        for block in 4_u32
        {
            let vector = try .readFrameMotion(Forward, block, mode.isField, coded & (8_s32 >> block) != 0)
            .setVector(Forward, block, vector)
            .compensateFrameBlock(block, vector)
        }
    }

    private mtd moveBidirectionalFrame(mode: FrameMode, isSkipped: bool) fail
    {
        var blend = BlendMode.Direct
        if not .header.directPlane.flag(ref .bits, .place())
        {
            blend = .readBlendMode()
        }

        let isBoth     = blend == .Direct or blend == .Interpolated
        let isSwitched = mode.isField and not isBoth and .bits.flag()
        if mode.hasPattern and not isSkipped
        {
            try .readPattern()
        }

        // Vectors by direction, then for the top and the bottom field.
        var vectors: [2, 2] Vector
        let own = blend == .Backward ? Backward : Forward
        if blend == .Direct
        {
            vectors = .directFrameVectors(mode.isField)
        }
        else if mode.isField
        {
            let coded = try .readVectorPattern(isBoth ? 4 : 2)
            for field in 2_u32
            {
                let first = isSwitched and field == 1 ? 1 - own : own
                if isBoth
                {
                    vectors[Forward, field]  = try .readFrameMotion(Forward, field * 2, true, coded & (8_s32 >> (field * 2)) != 0)
                    vectors[Backward, field] = try .readFrameMotion(Backward, field * 2, true, coded & (4_s32 >> (field * 2)) != 0)
                }
                else
                {
                    vectors[first, field] = try .readFrameMotion(first, field * 2, true, coded & (2_s32 >> field) != 0)
                }
            }
        }
        else if isBoth
        {
            let coded = isSkipped ? 0_s32 : try .readVectorPattern(2)
            for direction in 2_u64
            {
                vectors[direction, 0] = try .readFrameMotion(direction, 0, false, coded & (2_s32 >> cast(u32, direction)) != 0)
            }
        }
        else
        {
            vectors[own, 0] = try .readFrameMotion(own, 0, false, mode.hasVector)
        }

        for direction in 2_u64
        {
            let isUsed = isBoth or isSwitched or direction == own
            if isSwitched
            {
                // Both fields of a context take the vector of its direction, section 10.8.6.7.1.
                let field = direction == own ? 0_u64 : 1_u64
                vectors[direction, 1 - field] = vectors[direction, field]
            }

            if not isUsed
            {
                for field in 2_u32
                {
                    vectors[direction, field]         = .predictFrame(direction, field * 2, true)
                    vectors[direction, field].isField = mode.isField
                }
            }

            if not mode.isField
            {
                vectors[direction, 1] = vectors[direction, 0]
            }
        }

        var blends = false
        for direction in 2_u64
        {
            for field in 2_u32
            {
                let vector = vectors[direction, field]
                .setVector(direction, field * 2, vector)
                .setVector(direction, field * 2 + 1, vector)
                let isMoved = isBoth or direction == (isSwitched and field == 1 ? 1 - own : own)
                if mode.isField and isMoved
                {
                    .compensateFrameField(direction, field, vector, blends)
                }
            }

            if not mode.isField and (isBoth or direction == own)
            {
                .compensateFrame(direction, vectors[direction, 0], blends)
            }

            blends = isBoth
        }
    }

    // Figures 149 and 150.
    private mtd const directFrameVectors(isField: bool)->[2, 2] Vector
    {
        let grid  = .next.vectors.toSlice()
        let at    = cast(u64, .row * 2) * .vectorStride + cast(u64, .column * 2)
        let scale = .scaleFactor()
        var result: #returntype
        for field in 2_u64
        {
            let vector = grid[at + field * .vectorStride]
            for direction in 2_u64
            {
                let factor = direction == Backward ? scale - 256 : scale
                if not vector.isIntra
                {
                    result[direction, field] = makeVector((vector.x * factor + 128) >> 8, (vector.y * factor + 128) >> 8)
                }

                result[direction, field].isField = isField
            }
        }

        return result
    }

    // Derives the vector of the color samples, figure 148.
    private func frameChroma(vector: Vector)->Vector
    {
        const Rounded = [0_s32, 0, 1, 2, 4, 4, 5, 6, 2, 2, 3, 8, 6, 6, 7, 12]
        return makeVector(halve(vector.x), vector.isField ? (vector.y >> 4) * 8 + Rounded[vector.y & 15] : halve(vector.y))
    }

    // Moves the whole macroblock.
    private mtd compensateFrame(direction: u64, vector: Vector, blends: bool)
    {
        let chroma = frameChroma(vector)
        for plane in 3_u64
        {
            .predictLines(plane, direction, 0, 0, plane ? chroma : vector, plane ? 8 : 16, plane ? 8 : 16, 1, blends)
        }
    }

    // Moves the lines of one field.
    private mtd compensateFrameField(direction: u64, field: u32, vector: Vector, blends: bool)
    {
        let chroma = frameChroma(vector)
        for plane in 3_u64
        {
            .predictLines(plane, direction, 0, cast(s32, field), plane ? chroma : vector, plane ? 8 : 16, plane ? 4 : 8, 2, blends)
        }
    }

    // Moves one of four blocks, of the frame or of a field.
    private mtd compensateFrameBlock(block: u32, vector: Vector)
    {
        let chroma = frameChroma(vector)
        let side   = cast(s32, block & 1)
        let half   = cast(s32, block >> 1)
        let step   = vector.isField ? 2_s32 : 1_s32
        for plane in 3_u64
        {
            let size = plane ? 4_s32 : 8_s32
            .predictLines(plane, Forward, side * size, vector.isField ? half : half * size, plane ? chroma : vector, cast(u64, size), cast(u64, size), step, false)
        }
    }

    // Predicts a part of the macroblock that starts at `x`, `y` in it, from every `step` lines.
    private mtd predictLines(plane, direction: u64, x, y: s32, vector: Vector, width, rows: u64, step: s32, blends: bool)
    {
        let how    = Interpolation{.header.rounding, not plane and .header.mode != .Bilinear}
        let side   = plane ? 8_s32 : 16_s32
        let atX    = .column * side + x
        let atY    = .row * side + y
        let source = ref .references[direction, 0, plane]
        let stride = .strides[plane]
        let target = .targets[plane][cast(u64, atY) * stride + cast(u64, atX) to]
        let fromX  = atX + (vector.x >> 2)
        let fromY  = atY + (vector.y >> 2)
        let partX  = cast(s32, vector.x & 3)
        let partY  = cast(s32, vector.y & 3)
        let lines  = stride * cast(u64, step)
        switch width
        {
        case 16:
            if blends
            {
                predict!{16, true}(target, lines, source, fromX, fromY, partX, partY, rows, step, how)
            }
            else
            {
                predict!{16, false}(target, lines, source, fromX, fromY, partX, partY, rows, step, how)
            }

        case 8:
            if blends
            {
                predict!{8, true}(target, lines, source, fromX, fromY, partX, partY, rows, step, how)
            }
            else
            {
                predict!{8, false}(target, lines, source, fromX, fromY, partX, partY, rows, step, how)
            }

        default:
            predict!{4, false}(target, lines, source, fromX, fromY, partX, partY, rows, step, how)
        }
    }
}
