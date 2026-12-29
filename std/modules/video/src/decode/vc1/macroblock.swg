#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: The macroblocks of intra pictures of every coding mode, and of predicted and bidirectional progressive pictures.
//! Not supported: The predicted macroblocks of fields and of interlaced frames, which have their own files.
//! Role: This file owns the syntax of progressive macroblocks and the prediction of their samples.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

const AllBlocks = 0x3F_u8

// How a bidirectional macroblock is predicted.
enum BlendMode: u8
{
    Forward
    Backward
    Interpolated
    Direct
}

#[Swag.Inline]
func halve(value: s32)->s32 => (value + (value & 3 == 3 ? 1_s32 : 0_s32)) >> 1

impl SliceDecoder
{
    // Decodes a macroblock of an intra picture, tables 25, 26 and 90.
    mtd decodeIntraMacroblock() fail
    {
        .macro.intra = AllBlocks
        let place = .place()
        if .header.coding == .Frame
        {
            .macro.isFieldTransform = .header.fieldPlane.flag(ref .bits, place)
        }

        let entry = .tables.intraPattern.read(ref .bits)
        if entry < 0
        {
            fail InvalidFormatError{"VC-1 macroblock has an invalid set of coded blocks"}
        }

        .macro.pattern = cast(u8, entry)
        .predictPattern()
        let predicts = .header.predictionPlane.flag(ref .bits, place)
        .macro.isSmoothed = .header.overlaps
        if .header.overlapFlags
        {
            .macro.isSmoothed = .header.overlapPlane.flag(ref .bits, place)
        }

        if .sequence.profile == .Advanced
        {
            try .readQuantizer()
        }

        .setVectors(Forward, {isIntra: true})
        for block in 6_u32
        {
            try .decodeIntraBlock(block, .isCoded(block), predicts)
        }
    }

    // Undoes the prediction of the coded luma blocks, figure 34.
    private mtd predictPattern()
    {
        let above  = .row > .firstRow
        let left   = .column > 0
        let place  = .place()
        let up     = above ? .macroblocks[place - cast(u64, .columns)].pattern : 0_u8
        let beside = left ? .macroblocks[place - 1].pattern : 0_u8
        let corner = above and left ? .macroblocks[place - cast(u64, .columns) - 1].pattern : 0_u8
        func predict(corner, above, left: bool)->bool => corner == above ? left : above

        var bits: [4] bool
        bits[0]        = .isCoded(0) != predict(corner & 4 != 0, up & 8 != 0, beside & 16 != 0)
        bits[1]        = .isCoded(1) != predict(up & 8 != 0, up & 4 != 0, bits[0])
        bits[2]        = .isCoded(2) != predict(beside & 16 != 0, bits[0], beside & 4 != 0)
        bits[3]        = .isCoded(3) != predict(bits[0], bits[1], bits[2])
        .macro.pattern &= 3
        for isCoded, block in bits where isCoded
        {
            .macro.pattern |= 0x20_u8 >> cast(u32, block)
        }
    }

    // Decodes the blocks of an intra macroblock among predicted ones.
    mtd decodeIntraBlocks(predicts: bool) fail
    {
        .macro.intra      = AllBlocks
        .macro.isSmoothed = .smooths
        for block in 6_u32
        {
            try .decodeIntraBlock(block, .isCoded(block), predicts)
        }
    }

    // Decodes the coded blocks of a macroblock that is all predicted.
    mtd decodeInterBlocks() fail
    {
        if not .macro.pattern
        {
            return
        }

        try .readTransform()
        for block in 6_u32 where .isCoded(block)
        {
            try .decodeInterBlock(block)
        }
    }

    // Decodes a macroblock of a predicted progressive picture, tables 27 and 28.
    mtd decodePredicted() fail
    {
        let place     = .place()
        let isFour    = .header.fourPlane.flag(ref .bits, place)
        let isSkipped = .header.skipPlane.flag(ref .bits, place)
        if isFour
        {
            try .decodeFourVectors(isSkipped)
            return
        }

        .macro.isWhole = true
        var code: VectorCode
        if not isSkipped
        {
            code = try .readVector()
        }

        if code.isIntra
        {
            .setVectors(Forward, {isIntra: true})
            var predicts = false
            if code.hasMore
            {
                predicts = .bits.flag()
                try .readPattern()
                try .readQuantizer()
            }
            else
            {
                try .readQuantizer()
                predicts = .bits.flag()
            }

            try .decodeIntraBlocks(predicts)
            return
        }

        let vector = .addVector(.predictVector(Forward, 0, true), code)
        .setVectors(Forward, vector)
        .compensate(Forward, vector, false)
        if code.hasMore
        {
            try .readPattern()
            try .readQuantizer()
            try .decodeInterBlocks()
        }
    }

    // Decodes a macroblock whose four luma blocks have their own vector or are intra.
    private mtd decodeFourVectors(isSkipped: bool) fail
    {
        if not isSkipped
        {
            try .readPattern()
        }

        var vectors: [4] Vector
        var hasCoefficients = .macro.pattern & 3 != 0
        var pattern         = .macro.pattern & 3
        for ref vector, index in vectors
        {
            let block = cast(u32, index)
            var code: VectorCode
            if .isCoded(block)
            {
                code = try .readVector()
                if code.hasMore
                {
                    pattern |= 0x20_u8 >> block
                }
            }

            if code.isIntra
            {
                deref vector = {isIntra: true}
                .macro.intra |= 1_u8 << block
            }
            else
            {
                deref vector = .addVector(.predictVector(Forward, block, false), code)
            }

            hasCoefficients = hasCoefficients or code.hasMore
            .setVector(Forward, block, deref vector)
        }

        .macro.pattern = pattern
        .compensateFour(vectors)
        if not hasCoefficients and not .macro.intra
        {
            return
        }

        try .readQuantizer()
        var predicts = false
        for block in 6_u32 where .macro.intra & (1_u8 << block) and .hasPredictor(block)
        {
            predicts = .bits.flag()
            break
        }

        for block in 6_u32 where .macro.intra & (1_u8 << block) == 0 and .isCoded(block)
        {
            try .readTransform()
            break
        }

        .macro.isSmoothed = .smooths
        for block in 6_u32
        {
            if .macro.intra & (1_u8 << block)
            {
                try .decodeIntraBlock(block, .isCoded(block), predicts)
            }
            else if .isCoded(block)
            {
                try .decodeInterBlock(block)
            }
        }
    }

    // Writes one luma prediction of 16 or 8 samples a side.
    private mtd predictLuma(direction: u64, x, y: s32, vector: Vector, isWhole, blends: bool)
    {
        let how    = Interpolation{.header.rounding, .header.mode != .Bilinear}
        let source = ref .references[direction, 0, 0]
        let target = .targets[0][cast(u64, y) * .strides[0] + cast(u64, x) to]
        let fromX  = x + (vector.x >> 2)
        let fromY  = y + (vector.y >> 2)
        let partX  = cast(s32, vector.x & 3)
        let partY  = cast(s32, vector.y & 3)
        if isWhole
        {
            if blends
            {
                predict!{16, true}(target, .strides[0], source, fromX, fromY, partX, partY, 16, 1, how)
            }
            else
            {
                predict!{16, false}(target, .strides[0], source, fromX, fromY, partX, partY, 16, 1, how)
            }
        }
        else
        {
            predict!{8, false}(target, .strides[0], source, fromX, fromY, partX, partY, 8, 1, how)
        }
    }

    // Writes the prediction of both color blocks.
    private mtd predictChroma(direction: u64, vector: Vector, blends: bool)
    {
        let how = Interpolation{.header.rounding, false}
        let x   = .column * 8
        let y   = .row * 8
        for plane in 1_u64 to 2
        {
            let source = ref .references[direction, 0, plane]
            let target = .targets[plane][cast(u64, y) * .strides[plane] + cast(u64, x) to]
            let fromX  = x + (vector.x >> 2)
            let fromY  = y + (vector.y >> 2)
            let partX  = cast(s32, vector.x & 3)
            let partY  = cast(s32, vector.y & 3)
            if blends
            {
                predict!{8, true}(target, .strides[plane], source, fromX, fromY, partX, partY, 8, 1, how)
            }
            else
            {
                predict!{8, false}(target, .strides[plane], source, fromX, fromY, partX, partY, 8, 1, how)
            }
        }
    }

    // Keeps the block a vector points to close to the picture, figures 61, 62 and 73. `size` is the
    // side of a macroblock in the plane.
    private mtd const pullBack(vector: Vector, size: s32)->Vector
    {
        if .sequence.profile == .Advanced
        {
            return vector
        }

        let x = Math.clamp(cast(s32, vector.x) >> 2, -(.column + 1) * size, (.columns - .column) * size)
        let y = Math.clamp(cast(s32, vector.y) >> 2, -(.row + 1) * size, (.pictureRows - .row) * size)
        return makeVector(x * 4 + (vector.x & 3), y * 4 + (vector.y & 3))
    }

    // Derives the vector of the color blocks, section 8.3.5.4.4.
    mtd const chromaVector(vector: Vector)->Vector
    {
        var x = halve(vector.x)
        var y = halve(vector.y)
        if .sequence.fastChroma
        {
            x -= x & 1 ? (x > 0 ? 1_s32 : -1_s32) : 0
            y -= y & 1 ? (y > 0 ? 1_s32 : -1_s32) : 0
        }

        return makeVector(x, y, vector.isOpposite)
    }

    // Predicts the whole macroblock with one vector.
    private mtd compensate(direction: u64, vector: Vector, blends: bool)
    {
        let luma = .pullBack(vector, 16)
        .predictLuma(direction, .column * 16, .row * 16, luma, true, blends)

        // Bidirectional pictures derive the color vector from the vector pulled back.
        let chroma = .header.isBidirectional() ? .chromaVector(luma) : .pullBack(.chromaVector(vector), 8)
        .macro.chroma = chroma
        .predictChroma(direction, chroma, blends)
    }

    // Predicts the blocks of a macroblock that are not intra.
    private mtd compensateFour(vectors: [4] Vector)
    {
        var moved: [4] Vector
        var count = 0_u64
        for vector, index in vectors where not vector.isIntra
        {
            let block = cast(s32, index)
            .predictLuma(Forward, .column * 16 + (block & 1) * 8, .row * 16 + (block >> 1) * 8, .pullBack(vector, 16), false, false)
            moved[count] = vector
            count        += 1
        }

        if count < 2
        {
            .macro.intra |= 0x30
            return
        }

        let chroma = .pullBack(.chromaVector(medianOf(moved, count)), 8)
        .macro.chroma = chroma
        .predictChroma(Forward, chroma, false)
    }

    // Decodes a macroblock of a bidirectional progressive picture, table 29.
    mtd decodeBidirectional() fail
    {
        let place     = .place()
        let isDirect  = .header.directPlane.flag(ref .bits, place)
        let isSkipped = .header.skipPlane.flag(ref .bits, place)
        .macro.isWhole = true
        var first, second: VectorCode
        var mode = BlendMode.Direct
        if not isDirect
        {
            if not isSkipped
            {
                first = try .readVector()
            }

            if first.isIntra
            {
                .setVectors(Forward, {isIntra: true})
                .setVectors(Backward, {isIntra: true})
                var predicts = false
                if first.hasMore
                {
                    predicts = .bits.flag()
                    try .readPattern()
                    try .readQuantizer()
                }
                else
                {
                    try .readQuantizer()
                    predicts = .bits.flag()
                }

                try .decodeIntraBlocks(predicts)
                return
            }

            mode = .readBlendMode()
        }

        let colocated = .colocatedVector()
        var forward, backward: Vector
        if colocated.isIntra
        {
            forward.isIntra  = true
            backward.isIntra = true
        }
        else
        {
            let scale = .scaleFactor()
            forward  = .scaleDirect(colocated, scale)
            backward = .scaleDirect(colocated, scale - 256)
        }

        var hasMore = isDirect and not isSkipped
        if not isDirect
        {
            hasMore = first.hasMore
            if mode == .Interpolated and first.hasMore
            {
                second = try .readVector()
                if second.isIntra
                {
                    fail InvalidFormatError{"VC-1 macroblock has an intra code for its second vector"}
                }

                hasMore = second.hasMore
            }

            if mode != .Forward
            {
                backward = .addVector(.predictVector(Backward, 0, true), first)
            }

            if mode != .Backward
            {
                forward = .addVector(.predictVector(Forward, 0, true), mode == .Forward ? first : second)
            }
        }

        .setVectors(Forward, forward)
        .setVectors(Backward, backward)
        if mode != .Backward
        {
            .compensate(Forward, forward, false)
        }

        if mode != .Forward
        {
            .compensate(Backward, backward, mode != .Backward)
        }

        if hasMore
        {
            try .readPattern()
            try .readQuantizer()
            try .decodeInterBlocks()
        }
    }

    // Reads BMVTYPE of a frame, table 57.
    mtd readBlendMode()->BlendMode
    {
        let isLate = .header.numerator * 2 >= .header.denominator
        if not .bits.flag()
        {
            return isLate ? .Backward : .Forward
        }

        return .bits.flag() ? .Interpolated : (isLate ? .Forward : .Backward)
    }

    // Returns the vector that the next reference picture has at the same place, section 8.4.5.4.
    private mtd const colocatedVector()->Vector
    {
        let grid  = .next.vectors.toSlice()
        let at    = cast(u64, .row * 2) * .vectorStride + cast(u64, .column * 2)
        var moved: [4] Vector
        var count = 0_u64
        for vector in [grid[at], grid[at + 1], grid[at + .vectorStride], grid[at + .vectorStride + 1]] where not vector.isIntra
        {
            moved[count] = vector
            count        += 1
        }

        if count < 2
        {
            return {isIntra: true}
        }

        let vector = medianOf(moved, count)
        if .sequence.profile == .Advanced
        {
            return vector
        }

        // Figure 68.
        let x = Math.clamp(cast(s32, vector.x) >> 2, -(.column + 1) * 8, (.columns - .column) * 8)
        let y = Math.clamp(cast(s32, vector.y) >> 2, -(.row + 1) * 8, (.pictureRows - .row) * 8)
        return makeVector(x * 4 + (vector.x & 3), y * 4 + (vector.y & 3))
    }

    // Figure 69.
    private mtd const scaleDirect(vector: Vector, scale: s32)->Vector
    {
        const Unit = 64_s32
        var x, y: s32
        if .header.isHalf()
        {
            x = 2 * ((vector.x * scale + 255) >> 9)
            y = 2 * ((vector.y * scale + 255) >> 9)
        }
        else
        {
            x = (vector.x * scale + 128) >> 8
            y = (vector.y * scale + 128) >> 8
        }

        x = Math.clamp(x, -60 - .column * Unit, (.columns - .column) * Unit - 4)
        y = Math.clamp(y, -60 - .row * Unit, (.pictureRows - .row) * Unit - 4)
        return makeVector(x, y)
    }
}
