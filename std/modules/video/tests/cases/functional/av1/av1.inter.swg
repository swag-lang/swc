#global private

using Core, Core.Math

// The expected sums come from the reference decoder of the format, run on the same draws.

// Draws a block of a reference of 90 by 80 samples and where to read it.
struct Read
{
    position:   Av1.ReferencePosition
    horizontal: Av1.Interpolation
    vertical:   Av1.Interpolation
}

const ReferenceStride = 96_u32
const LargestBlock    = 128_u32
const Sides: [7] u32  = [2, 4, 8, 16, 32, 64, 128]

func drawHeight(probe: *Av1Probe, shape: u32)->u32
{
    let first = shape > 3 ? cast(s32, shape) - 2 : 0_s32
    let last  = shape > 4 ? 6_s32 : cast(s32, shape) + 2
    return Sides[cast(u32, probe.between(first, last))]
}

func checkSingle!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 7] u32 = [
        [0x35DBE5EC, 0x5905320F, 0xB65CCDCD, 0x045EEB49, 0x16A3EB58, 0xC9309167, 0x68C1B11D],
        [0x9E0B101D, 0xA96BD87B, 0x5D14F808, 0x0F42D726, 0x81ADB55C, 0xDA55BD64, 0xB24456DD],
        [0x3837B1B1, 0x708B1C16, 0x5AF3DD3D, 0x535BB731, 0xB062CEA7, 0x6B0D18F3, 0xDB0BB084]]
    var samples: [ReferenceStride * 96] T
    var output:  [LargestBlock * LargestBlock] T
    var scratch: Av1.InterScratch
    for shape in 7_u32
    {
        probe.begin("inter", depth, shape, 901 + shape)
        let width = Sides[shape]
        for _ in 60
        {
            let height = drawHeight(probe, shape)
            probe.fill!{T}(samples.buffer, ReferenceStride * 96, depth)
            let kind = probe.below(4)
            var read: Read
            read.horizontal     = av1Case!{Av1.Interpolation}(probe.below(3))
            read.vertical       = av1Case!{Av1.Interpolation}(probe.below(3))
            read.position.x     = probe.between(-40 * 1024, 120 * 1024)
            read.position.y     = probe.between(-40 * 1024, 120 * 1024)
            read.position.stepX = 1024
            read.position.stepY = 1024
            if kind == 0
            {
                read.position.stepX = probe.between(64, 2048)
                read.position.stepY = probe.between(64, 2048)
            }
            else if kind == 1
            {
                // A block copy within a frame moves by half samples at most.
                read.horizontal = .Bilinear
                read.vertical   = .Bilinear
                read.position.x = ((read.position.x >> 9) << 9) + 32
                read.position.y = ((read.position.y >> 9) << 9) + 32
            }

            let reference = Av1.ReferencePlane{cast([*] const u8, samples.buffer), ReferenceStride, 89, 79}
            Av1.predictBlock!{T}(output.buffer, width, ref reference, read.position, width, height, read.horizontal, read.vertical, depth, ref scratch)
            probe.addSamples!{T}(output.buffer, width, width, height)
        }

        probe.end(Expected[(depth - 8) / 2, shape])
    }
}

func checkCompound!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 7] u32 = [
        [0x6B51400B, 0x055A38A2, 0x9F38CB91, 0x16F0304E, 0x8273A69B, 0x3AB84DE4, 0x85EFE4B0],
        [0xB376C658, 0xC4724887, 0x8360F526, 0x5A159B62, 0x3C365CBC, 0x15F16A0D, 0x57E78788],
        [0xFFA3585A, 0xA2311007, 0x12193635, 0x8086E300, 0x541641C6, 0xAB5207D5, 0xF3739014]]
    const Weights: [8] Av1.PartWeights = [{9, 7}, {7, 9}, {11, 5}, {5, 11}, {12, 4}, {4, 12}, {13, 3}, {3, 13}]
    const MaskStride = 256_u32
    var samples: [ReferenceStride * 96] T
    var output:  [LargestBlock * LargestBlock] T
    var parts:   [2, LargestBlock * LargestBlock] s16
    var mask:    [MaskStride * 256] u8
    var scratch: Av1.InterScratch
    for shape in 7_u32
    {
        probe.begin("compound", depth, shape, 910 + shape)
        let width = Sides[shape]
        for _ in 60
        {
            let height = drawHeight(probe, shape)
            probe.fill!{T}(samples.buffer, ReferenceStride * 96, depth)
            var reads: [2] Read
            for index in 2
            {
                let scaled = probe.below(4) == 0
                reads[index].horizontal     = av1Case!{Av1.Interpolation}(probe.below(3))
                reads[index].vertical       = av1Case!{Av1.Interpolation}(probe.below(3))
                reads[index].position.x     = probe.between(-20 * 1024, 100 * 1024)
                reads[index].position.y     = probe.between(-20 * 1024, 100 * 1024)
                reads[index].position.stepX = scaled ? probe.between(64, 2048) : 1024
                reads[index].position.stepY = scaled ? probe.between(64, 2048) : 1024
            }

            let way       = probe.below(3)
            let choice    = probe.below(8)
            let reference = Av1.ReferencePlane{cast([*] const u8, samples.buffer), ReferenceStride, 89, 79}
            let first     = parts.buffer
            let second    = parts.buffer + LargestBlock * LargestBlock
            for index in 2_u32
            {
                Av1.predictPart!{T}(index ? second : first, ref reference, reads[index].position, width, height, reads[index].horizontal, reads[index].vertical, depth, ref scratch)
            }

            switch way
            {
            case 0:
                Av1.averageParts!{T}(output.buffer, width, first, second, width, height, depth)

            case 1:
                Av1.weighParts!{T}(output.buffer, width, first, second, width, height, Weights[choice], depth)

            default:
                let subsamplingX = probe.below(2)
                let subsamplingY = subsamplingX ? probe.below(2) : 0_u32
                if not subsamplingX
                {
                    Av1.fillDifferenceMask!{T}(mask.buffer, width, first, second, width, height, (choice & 1) != 0, depth)
                    probe.add!{u8}(mask.buffer, width * height)
                    Av1.maskParts!{T}(output.buffer, width, first, second, width, height, mask.buffer, width, 0, 0, depth)
                }
                else
                {
                    for index in MaskStride * (height << subsamplingY)
                    {
                        mask[index] = cast(u8, probe.below(65))
                    }

                    Av1.maskParts!{T}(output.buffer, width, first, second, width, height, mask.buffer, MaskStride, subsamplingX, subsamplingY, depth)
                }
            }

            probe.addSamples!{T}(output.buffer, width, width, height)
        }

        probe.end(Expected[(depth - 8) / 2, shape])
    }
}

func checkBlends!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 1] u32 = [
        [0x7943F7C2],
        [0x4455A305],
        [0x44556F72]]
    const Stride     = 64_u32
    const MaskStride = 128_u32
    var samples: [Stride * 64] T
    var other:   [Stride * 64] T
    var mask:    [MaskStride * 128] u8
    probe.begin("blend", depth, 0, 1010)
    for _ in 300
    {
        let width  = 1_u32 << cast(u32, probe.between(1, 5))
        let height = 1_u32 << cast(u32, probe.between(1, 5))
        probe.fill!{T}(samples.buffer, Stride * 64, depth)
        probe.fill!{T}(other.buffer, Stride * 64, depth)
        let way = probe.below(3)
        if way == 0
        {
            let subsamplingX = probe.below(2)
            let subsamplingY = subsamplingX ? probe.below(2) : 0_u32
            for index in MaskStride * (height << subsamplingY)
            {
                mask[index] = cast(u8, probe.below(65))
            }

            Av1.blendInterIntra!{T}(samples.buffer, Stride, other.buffer, Stride, width, height, mask.buffer, MaskStride, subsamplingX, subsamplingY)
        }
        else
        {
            Av1.blendOverlap!{T}(samples.buffer, Stride, other.buffer, Stride, width, height, above: way == 1)
        }

        probe.addSamples!{T}(samples.buffer, Stride, Stride, height)
    }

    probe.end(Expected[(depth - 8) / 2, 0])
}

func checkWarp!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 2] u32 = [
        [0xF744A7D5, 0x7A46326F],
        [0x6985F676, 0x23F2E4B3],
        [0x05A2D4AB, 0x97B6E605]]
    var samples: [ReferenceStride * 96] T
    var output:  [LargestBlock * LargestBlock] T
    var part:    [LargestBlock * LargestBlock] s16
    for compound in 2_u32
    {
        probe.begin("warp", depth, compound, 1200 + compound)
        var made = 0_u32
        while made < 200
        {
            var model: Av1.WarpModel
            let spread = 1_s32 << cast(u32, probe.between(6, 13))
            model.values[0] = probe.between(-(1_s32 << 21), 1_s32 << 21)
            model.values[1] = probe.between(-(1_s32 << 21), 1_s32 << 21)
            model.values[2] = 65536 + probe.between(-spread, spread)
            model.values[3] = probe.between(-spread, spread)
            model.values[4] = probe.between(-spread, spread)
            model.values[5] = 65536 + probe.between(-spread, spread)
            Av1.deriveShears(ref model)
            if not model.valid
            {
                continue
            }

            made += 1
            let width        = 8_u32 << probe.below(4)
            let height       = 8_u32 << probe.below(4)
            let subsamplingX = probe.below(2)
            let subsamplingY = subsamplingX ? probe.below(2) : 0_u32
            let column       = 8 * probe.below(10)
            let row          = 8 * probe.below(10)
            probe.fill!{T}(samples.buffer, ReferenceStride * 96, depth)
            let reference = Av1.ReferencePlane{cast([*] const u8, samples.buffer), ReferenceStride, 89, 79}
            if compound
            {
                // The average of a part with itself gives its samples.
                Av1.warpPart!{T}(part.buffer, ref reference, ref model, column, row, width, height, subsamplingX, subsamplingY, depth)
                Av1.averageParts!{T}(output.buffer, width, part.buffer, part.buffer, width, height, depth)
            }
            else
            {
                Av1.warpBlock!{T}(output.buffer, width, ref reference, ref model, column, row, width, height, subsamplingX, subsamplingY, depth)
            }

            probe.addSamples!{T}(output.buffer, width, width, height)
        }

        probe.end(Expected[(depth - 8) / 2, compound])
    }
}

func checkInter!{T}(probe: *Av1Probe, depth: u32)
{
    checkSingle!{T}(probe, depth)
    checkCompound!{T}(probe, depth)
    checkBlends!{T}(probe, depth)
    checkWarp!{T}(probe, depth)
}

#test
{
    var probe: Av1Probe
    checkInter!{u8}(ref probe, 8)
    checkInter!{u16}(ref probe, 10)
    checkInter!{u16}(ref probe, 12)
    Swag.require(probe.failed == 0)
}

// Positions follow the scale of references of other sizes.
#test
{
    var probe: Av1Probe
    probe.begin("position", 8, 0, 900)
    for _ in 2000
    {
        let width           = cast(u32, probe.between(16, 8192))
        let height          = cast(u32, probe.between(16, 8192))
        let referenceWidth  = cast(u32, probe.between(cast(s32, (width + 15) / 16), cast(s32, 2 * width)))
        let referenceHeight = cast(u32, probe.between(cast(s32, (height + 15) / 16), cast(s32, 2 * height)))
        let scale           = Av1.referenceScale(referenceWidth, referenceHeight, width, height)
        let column          = probe.below(width)
        let row             = probe.below(height)
        let vectorRow       = probe.between(-16384, 16383)
        let vectorColumn    = probe.between(-16384, 16383)
        let subsamplingX    = probe.below(2)
        let subsamplingY    = probe.below(2)
        let position        = Av1.referencePosition(scale, column, row, vectorRow, vectorColumn, subsamplingX, subsamplingY)
        let result          = [scale.x, scale.y, position.x, position.y, position.stepX, position.stepY]
        probe.add!{s32}(result.buffer, 6)
    }

    probe.end(0xF16A409F)
    Swag.require(probe.failed == 0)
}

// A reference beyond the ratios of the format has no scale.
#test
{
    for scale in [Av1.referenceScale(33, 16, 16, 16), Av1.referenceScale(16, 33, 16, 16),
                  Av1.referenceScale(1, 16, 17, 16), Av1.referenceScale(16, 1, 16, 17)]
    {
        Swag.require(scale.x == 0 and scale.y == 0)
    }
}

// Models fitted to neighbours, then the shears of any model.
#test
{
    const Blocks: [12, 2] u32 = [[8, 8], [8, 16], [16, 8], [16, 16], [32, 16], [32, 64], [64, 64], [128, 64], [128, 128], [16, 64], [8, 32], [64, 16]]
    var probe: Av1Probe
    probe.begin("model", 0, 0, 1100)
    for _ in 4000
    {
        let block        = probe.below(12)
        let width        = Blocks[block, 0]
        let height       = Blocks[block, 1]
        let column       = 4 * (probe.below(500) & ~1_u32)
        let row          = 4 * (probe.below(500) & ~1_u32)
        let count        = cast(u32, probe.between(1, 8))
        let vectorRow    = probe.between(-600, 600)
        let vectorColumn = probe.between(-600, 600)
        let spread       = 1_s32 << cast(u32, probe.between(1, 8))
        var samples: [8, 4] s32
        for index in count
        {
            let y = cast(s32, row * 8) + probe.between(-64, cast(s32, height * 8))
            let x = cast(s32, column * 8) + probe.between(-64, cast(s32, width * 8))
            samples[index, 0] = y
            samples[index, 1] = x
            samples[index, 3] = x + vectorColumn + probe.between(-spread, spread)
            samples[index, 2] = y + vectorRow + probe.between(-spread, spread)
        }

        let model = Av1.fitWarpModel(ref samples, count, column, row, width, height, vectorRow, vectorColumn)
        var result: [11] s32
        if model.valid
        {
            for index in 6
            {
                result[index] = model.values[index]
            }

            result[6]  = model.alpha
            result[7]  = model.beta
            result[8]  = model.gamma
            result[9]  = model.delta
            result[10] = 1
        }

        probe.add!{s32}(result.buffer, 11)
    }

    probe.end(0x9F2E6E97)
    probe.begin("shears", 0, 0, 1101)
    for _ in 4000
    {
        let spread = 1_s32 << cast(u32, probe.between(6, 15))
        var model: Av1.WarpModel
        model.values[2] = 65536 + probe.between(-spread, spread)
        model.values[3] = probe.between(-spread, spread)
        model.values[4] = probe.between(-spread, spread)
        model.values[5] = 65536 + probe.between(-spread, spread)
        Av1.deriveShears(ref model)
        var result: [5] s32
        if model.valid
        {
            result = [model.alpha, model.beta, model.gamma, model.delta, 1]
        }

        probe.add!{s32}(result.buffer, 5)
    }

    probe.end(0xAA89EAF4)
    Swag.require(probe.failed == 0)
}

// The masks of wedges and inter-intra blocks, and the weights of distances.
#test
{
    const Wedges: [9, 2] u32 = [[8, 8], [8, 16], [16, 8], [16, 16], [16, 32], [32, 16], [32, 32], [8, 32], [32, 8]]
    const Blocks: [9, 2] u32 = [[4, 4], [4, 8], [8, 4], [8, 8], [8, 16], [16, 8], [16, 16], [16, 32], [32, 32]]
    var probe: Av1Probe
    var mask:  [32 * 32] u8
    probe.begin("wedge", 0, 0, 0)
    for shape in 9_u32
    {
        for index in 16_u32
        {
            for sign in 2_u32
            {
                Av1.fillWedgeMask(mask.buffer, Wedges[shape, 0], Wedges[shape, 0], Wedges[shape, 1], index, sign != 0)
                probe.add!{u8}(mask.buffer, Wedges[shape, 0] * Wedges[shape, 1])
            }
        }
    }

    probe.end(0x6C255930)
    probe.begin("interintra", 0, 0, 0)
    for shape in 9_u32
    {
        for mode in 4_u32
        {
            Av1.fillInterIntraMask(mask.buffer, Blocks[shape, 0], av1Case!{Av1.InterIntraMode}(mode), Blocks[shape, 0], Blocks[shape, 1])
            probe.add!{u8}(mask.buffer, Blocks[shape, 0] * Blocks[shape, 1])
        }
    }

    probe.end(0x3AD40928)
    probe.begin("distance", 0, 0, 0)
    for first in 40_u32
    {
        for second in 40_u32
        {
            let weights = Av1.distanceWeights(first, second)
            let result  = [weights.first, weights.second]
            probe.add!{u8}(result.buffer, 2)
        }
    }

    probe.end(0xB254DD1B)
    Swag.require(probe.failed == 0)
}
