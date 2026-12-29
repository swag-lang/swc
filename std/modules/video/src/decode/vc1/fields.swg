#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: The macroblocks of predicted and bidirectional field pictures.
//! Not supported: The macroblocks of intra fields, which those of every intra picture are like.
//! Role: This file owns the syntax of field macroblocks and the prediction of their samples from fields.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

impl SliceDecoder
{
    // Decodes a macroblock of a field, tables 91 to 93.
    mtd decodeFieldMacroblock() fail
    {
        // Table 108: the modes with an odd number carry a vector.
        const ModeIntraCoded = 1_s32
        const FirstFour      = 6_s32
        let table = .header.mode == .Mixed ? ref .tables.mixedMode[.header.modeTable] : ref .tables.singleMode[.header.modeTable]
        let mode  = table.read(ref .bits)
        if mode < 0
        {
            fail InvalidFormatError{"VC-1 macroblock has an invalid mode"}
        }

        if mode <= ModeIntraCoded
        {
            .setVectors(Forward, {isIntra: true})
            .setVectors(Backward, {isIntra: true})
            try .readQuantizer()
            let predicts = .bits.flag()
            if mode == ModeIntraCoded
            {
                try .readPattern()
            }

            try .decodeIntraBlocks(predicts)
            return
        }

        let isFour     = mode >= FirstFour
        let hasVector  = not isFour and mode & 1 != 0
        let hasPattern = isFour ? mode & 1 != 0 : mode >= 4
        .macro.isWhole = not isFour
        if .header.isBidirectional()
        {
            try .moveBidirectionalField(isFour, hasVector)
        }
        else if isFour
        {
            try .moveFourFieldBlocks(Forward)
        }
        else
        {
            let vector = try .readFieldMotion(Forward, 0, true, hasVector)
            .setVectors(Forward, vector)
            .compensateField(Forward, vector, false)
        }

        if hasPattern
        {
            try .readPattern()
            try .readQuantizer()
            try .decodeInterBlocks()
        }
    }

    private mtd readFieldMotion(direction: u64, block: u32, isWhole, isCoded: bool)->Vector fail
    {
        let code      = isCoded ? try .readFieldVector(.header.twoFields) : VectorCode{}
        let predictor = .predictField(direction, block, isWhole)
        return .finishField(ref predictor, code)
    }

    private mtd moveFourFieldBlocks(direction: u64) fail
    {
        let coded = .tables.fourBlocks[.header.fourTable].read(ref .bits)
        if coded < 0
        {
            fail InvalidFormatError{"VC-1 macroblock has an invalid set of vectors"}
        }

        var vectors: [4] Vector
        for ref vector, index in vectors
        {
            let block = cast(u32, index)
            deref vector = try .readFieldMotion(direction, block, false, coded & (8_s32 >> block) != 0)
            .setVector(direction, block, deref vector)
        }

        for vector, index in vectors
        {
            let block = cast(s32, index)
            .predictFieldLuma(direction, .column * 16 + (block & 1) * 8, .row * 16 + (block >> 1) * 8, vector, false, false)
        }

        // Figures 122 and 123: the color follows the field that most blocks refer to.
        var opposites = 0_u32
        for vector in vectors where vector.isOpposite
        {
            opposites += 1
        }

        let isOpposite = opposites > 2
        var moved: [4] Vector
        var count      = 0_u64
        for vector in vectors where vector.isOpposite == isOpposite
        {
            moved[count] = .quarterVector(vector)
            count        += 1
        }

        var chroma = medianOf(moved, count)
        chroma.isOpposite = isOpposite
        .predictFieldChroma(direction, .chromaVector(chroma), false)
    }

    private mtd moveBidirectionalField(isFour, hasVector: bool) fail
    {
        var mode = BlendMode.Forward
        if not .header.forwardPlane.flag(ref .bits, .place())
        {
            // Table 110.
            mode = .Backward
            if not isFour and .bits.flag()
            {
                mode = .bits.flag() ? .Interpolated : .Direct
            }
        }

        let own = mode == .Backward ? Backward : Forward
        if isFour
        {
            .fillContext(1 - own)
            try .moveFourFieldBlocks(own)
            return
        }

        var vectors: [2] Vector
        if mode == .Direct
        {
            vectors = .directFieldVectors()
        }
        else
        {
            let hasSecond = mode == .Interpolated and .bits.flag()
            vectors[own] = try .readFieldMotion(own, 0, true, hasVector)
            if mode == .Interpolated
            {
                vectors[Backward] = try .readFieldMotion(Backward, 0, true, hasSecond)
            }
            else
            {
                .fillContext(1 - own)
            }
        }

        let isBoth = mode == .Direct or mode == .Interpolated
        var blends = false
        for direction in 2_u64 where isBoth or direction == own
        {
            .setVectors(direction, vectors[direction])
            .compensateField(direction, vectors[direction], blends)
            blends = true
        }
    }

    // Stores the predictor of a direction that the macroblock does not use.
    private mtd fillContext(direction: u64)
    {
        let predictor = .predictField(direction, 0, true)
        .setVectors(direction, predictor.vectors[predictor.prefersOpposite ? 1 : 0])
    }

    // Derives both vectors from the field of the same parity in the next reference picture, figures
    // 125 and 126.
    private mtd const directFieldVectors()->[2] Vector
    {
        let parity = .header.isBottom ? 1_u64 : 0_u64
        let grid   = .next.vectors.toSlice()[.next.vectorBase(.header.isBottom) to]
        let at     = cast(u64, .row * 2) * .vectorStride + cast(u64, .column * 2)
        let blocks = [grid[at], grid[at + 1], grid[at + .vectorStride], grid[at + .vectorStride + 1]]
        var result: #returntype
        if blocks[0].isIntra
        {
            return result
        }

        var opposites = 0_u32
        for vector in blocks where vector.isOpposite
        {
            opposites += 1
        }

        let isOpposite = opposites > 2
        var moved: [4] Vector
        var count      = 0_u64
        for vector in blocks where vector.isOpposite == isOpposite
        {
            moved[count] = vector
            count        += 1
        }

        let vector = medianOf(moved, count)
        let unit   = .next.isHalf[parity] ? 2_s32 : 1_s32
        let scale  = .scaleFactor()
        for direction in 2_u64
        {
            let factor = (direction == Backward ? scale - 256 : scale) * unit
            if .header.isHalf()
            {
                result[direction] = makeVector((vector.x * factor + 255) >> 9, (vector.y * factor + 255) >> 9, isOpposite)
            }
            else
            {
                result[direction] = makeVector((vector.x * factor + 128) >> 8, (vector.y * factor + 128) >> 8, isOpposite)
            }
        }

        return result
    }

    // Returns a vector in quarters of a sample.
    private mtd const quarterVector(vector: Vector)->Vector => .header.isHalf() ? makeVector(vector.x * 2, vector.y * 2, vector.isOpposite) : vector

    // Predicts the whole macroblock with one vector.
    private mtd compensateField(direction: u64, vector: Vector, blends: bool)
    {
        .predictFieldLuma(direction, .column * 16, .row * 16, vector, true, blends)
        .predictFieldChroma(direction, .chromaVector(.quarterVector(vector)), blends)
    }

    // Returns the first line of the frame that a vector reads from, and the fraction after it. The
    // lines of the two fields stand half a line apart, figure 112.
    private mtd const fieldLine(line: s32, vector: Vector)->struct {line, fraction: s32}
    {
        let shift  = vector.isOpposite ? (.header.isBottom ? 2_s32 : -2_s32) : 0
        let at     = line * 4 + vector.y + shift
        let parity = .header.isBottom != vector.isOpposite ? 1_s32 : 0_s32
        return {(at >> 2) * 2 + parity, at & 3}
    }

    private mtd predictFieldLuma(direction: u64, x, y: s32, moved: Vector, isWhole, blends: bool)
    {
        let vector = .quarterVector(moved)
        let how    = Interpolation{.header.rounding, .header.mode != .Bilinear}
        let parity = .header.isBottom != vector.isOpposite ? 1_u64 : 0_u64
        let source = ref .references[direction, parity, 0]
        let target = .targets[0][cast(u64, y) * .strides[0] + cast(u64, x) to]
        let fromX  = x + (vector.x >> 2)
        let partX  = cast(s32, vector.x & 3)
        let from   = .fieldLine(y, vector)
        if not isWhole
        {
            predict!{8, false}(target, .strides[0], source, fromX, from.line, partX, from.fraction, 8, 2, how)
        }
        else if blends
        {
            predict!{16, true}(target, .strides[0], source, fromX, from.line, partX, from.fraction, 16, 2, how)
        }
        else
        {
            predict!{16, false}(target, .strides[0], source, fromX, from.line, partX, from.fraction, 16, 2, how)
        }
    }

    private mtd predictFieldChroma(direction: u64, vector: Vector, blends: bool)
    {
        let how    = Interpolation{.header.rounding, false}
        let parity = .header.isBottom != vector.isOpposite ? 1_u64 : 0_u64
        let x      = .column * 8
        let y      = .row * 8
        let from   = .fieldLine(y, vector)
        let fromX  = x + (vector.x >> 2)
        let partX  = cast(s32, vector.x & 3)
        .macro.chroma = vector
        for plane in 1_u64 to 2
        {
            let source = ref .references[direction, parity, plane]
            let target = .targets[plane][cast(u64, y) * .strides[plane] + cast(u64, x) to]
            if blends
            {
                predict!{8, true}(target, .strides[plane], source, fromX, from.line, partX, from.fraction, 8, 2, how)
            }
            else
            {
                predict!{8, false}(target, .strides[plane], source, fromX, from.line, partX, from.fraction, 8, 2, how)
            }
        }
    }
}
