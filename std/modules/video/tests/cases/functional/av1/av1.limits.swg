#global private

using Core, Core.Math

const BandStride = 176_u32
const BandSize   = BandStride * 176

// A plane whose samples around a block have to keep their values.
struct Band!{T}
{
    samples: [BandSize] T
    before:  [BandSize] T
}

impl Band
{
    mtd fill(probe: *Av1Probe)
    {
        probe.fill!{T}(.samples.buffer, BandSize, probe.depth)
        .before = .samples
    }

    // The sample at a place, far enough from the ends for the widest block.
    mtd at(column, row: u32)->[*] T => .sliceAt(column, row).buffer

    mtd sliceAt(column, row: u32)->[..] T => .samples[(row + 16) * BandStride + column + 16 until]

    // Checks what a kernel wrote for a block that starts at a place.
    mtd check(probe: *Av1Probe, column, row, width, height: u32)
    {
        let maximum = (1_u32 << probe.depth) - 1
        for index in BandSize
        {
            let x      = index % BandStride
            let y      = index / BandStride
            let inside = x >= column + 16 and x < column + 16 + width and y >= row + 16 and y < row + 16 + height
            let valid  = inside ? .samples[index] <= maximum : .samples[index] == .before[index]
            if not valid
            {
                Console.println(probe.name, " ", probe.depth, " ", probe.index, " writes ", .samples[index], " at ", index, " for ", width, "x", height)
                probe.failed += 1
                return
            }
        }
    }
}

// Coefficients as large as they may get, which only corrupt streams have together.
func checkLargeCoefficients!{T}(probe: *Av1Probe, band: *Band!{T}, depth: u32)
{
    var coefficients: [1024] s32
    let largest = 1_s32 << (depth + 7)
    for size in 19_u32
    {
        probe.begin("large coefficients", depth, size, 2000 + size)
        let width  = 1_u32 << Av1.TransformWidthLog2[size]
        let height = 1_u32 << Av1.TransformHeightLog2[size]
        let coded  = min(width, 32_u32)
        let rows   = min(height, 32_u32)
        let sides  = max(width, height)
        for kind in 16_u32
        {
            if kind and (sides == 64 or sides == 32 and kind != 9)
            {
                continue
            }

            let same = probe.flag()
            for index in coded * rows
            {
                coefficients[index] = same or probe.flag() ? largest - 1 : -largest
            }

            band.fill(probe)
            Av1.addInverseTransform!{T}(band.at(0, 0), BandStride, coefficients.buffer, av1Case!{Av1.TransformSize}(size), av1Case!{Av1.TransformType}((kind)), size == 0 and kind == 15, coded, rows, depth)
            band.check(probe, 0, 0, width, height)
        }
    }
}

// Vectors far out of planes of any size, down to a sample.
func checkFarReferences!{T}(probe: *Av1Probe, band: *Band!{T}, depth: u32)
{
    var output:  Band!{T}
    var scratch: Av1.InterScratch
    for shape in 7_u32
    {
        probe.begin("far references", depth, shape, 2100 + shape)
        let width = 2_u32 << shape
        for _ in 40
        {
            let height   = 2_u32 << cast(u32, probe.between(shape > 3 ? cast(s32, shape) - 2 : 0, shape > 4 ? 6 : cast(s32, shape) + 2))
            let reach    = 1_s32 << cast(u32, probe.between(10, 29))
            let scaled   = probe.flag()
            let position = Av1.ReferencePosition{probe.between(-reach, reach), probe.between(-reach, reach), scaled ? probe.between(64, 2048) : 1024_s32, scaled ? probe.between(64, 2048) : 1024_s32}
            band.fill(probe)
            output.fill(probe)
            let reference = Av1.ReferencePlane{cast([*] const u8, band.at(0, 0)), BandStride, probe.between(0, 40), probe.between(0, 40)}
            Av1.predictBlock!{T}(output.at(0, 0), BandStride, ref reference, position, width, height, av1Case!{Av1.Interpolation}(probe.below(4)), av1Case!{Av1.Interpolation}(probe.below(4)), depth, ref scratch)
            output.check(probe, 0, 0, width, height)
        }
    }

    probe.begin("far warps", depth, 0, 2200)
    for _ in 200
    {
        var model: Av1.WarpModel
        let reach = 1_s32 << cast(u32, probe.between(10, 29))
        model.values[0] = probe.between(-reach, reach)
        model.values[1] = probe.between(-reach, reach)
        model.values[2] = 65536 + probe.between(-8192, 8192)
        model.values[3] = probe.between(-8192, 8192)
        model.values[4] = probe.between(-8192, 8192)
        model.values[5] = 65536 + probe.between(-8192, 8192)
        Av1.deriveShears(ref model)
        if not model.valid
        {
            continue
        }

        let width     = 8_u32 << probe.below(5)
        let height    = 8_u32 << probe.below(5)
        let reference = Av1.ReferencePlane{cast([*] const u8, band.at(0, 0)), BandStride, probe.between(0, 40), probe.between(0, 40)}
        output.fill(probe)
        Av1.warpBlock!{T}(output.at(0, 0), BandStride, ref reference, ref model, 8 * probe.below(8192), 8 * probe.below(8192), width, height, 0, 0, depth)
        output.check(probe, 0, 0, width, height)
    }
}

// Every prediction and filter leaves the samples around its block alone.
func checkBlocks!{T}(probe: *Av1Probe, band: *Band!{T}, depth: u32)
{
    var intra: Av1.IntraScratch
    for size in 19_u32
    {
        probe.begin("intra block", depth, size, 2300 + size)
        for mode in 14_u32
        {
            var block: Av1.IntraBlock
            block.widthLog2  = Av1.TransformWidthLog2[size]
            block.heightLog2 = Av1.TransformHeightLog2[size]
            if mode == 13 and max(block.widthLog2, block.heightLog2) == 6
            {
                continue
            }

            block.bitDepth       = depth
            block.recursive      = mode == 13
            block.recursiveMode  = cast(u8, probe.below(5))
            block.mode           = mode == 13 ? .Dc : av1Case!{Av1.IntraMode}((mode))
            block.haveAbove      = probe.below(4) != 0
            block.haveLeft       = probe.below(4) != 0
            block.haveAboveRight = block.haveAbove and probe.flag()
            block.haveBelowLeft  = block.haveLeft and probe.flag()
            block.column         = 8
            block.row            = 8
            block.lastColumn     = 8 + probe.below(130)
            block.lastRow        = 8 + probe.below(130)
            block.filterEdges    = probe.flag()
            block.angleDelta     = cast(s8, probe.between(-3, 3))
            band.fill(probe)
            Av1.predictIntra!{T}(band.at(0, 0), BandStride, ref block, ref intra)
            band.check(probe, 8, 8, 1_u32 << block.widthLog2, 1_u32 << block.heightLog2)
        }
    }

    var output: Band!{T}
    let scratch = Memory.new!{Av1.RestorationScratch}()
    defer Memory.delete(scratch)
    for turn in 100_u32
    {
        probe.begin("filtered block", depth, turn, 2400 + turn)
        let width  = cast(u32, probe.between(1, 128))
        let height = cast(u32, probe.between(1, 64))
        var stripe: Av1.RestorationStripe
        band.fill(probe)
        stripe.samples       = cast([*] const u8, band.at(0, 2))
        stripe.stride        = BandStride
        stripe.above[0]      = cast([*] const u8, band.at(0, 1))
        stripe.above[1]      = cast([*] const u8, band.at(0, 0))
        stripe.below[0]      = cast([*] const u8, band.at(0, 2 + height))
        stripe.below[1]      = cast([*] const u8, band.at(0, 3 + height))
        stripe.width         = width
        stripe.height        = height
        stripe.columnsBefore = probe.below(4)
        stripe.columnsAfter  = probe.below(4)

        output.fill(probe)
        Av1.restoreWiener!{T}(output.at(0, 0), BandStride, ref stripe, {[10, 8, 46], [-5, -23, -17]}, depth, scratch)
        output.check(probe, 0, 0, width, height)

        output.fill(probe)
        Av1.restoreGuided!{T}(output.at(0, 0), BandStride, ref stripe, turn & 15, probe.between(-96, 31), probe.between(-32, 95), depth, scratch)
        output.check(probe, 0, 0, width, height)

        // The narrowest plane that may have been reduced.
        output.fill(probe)
        let target  = cast(u32, probe.between(1, 128))
        let reduced = max((target * 8 + 8) / 16, 1_u32)
        Av1.upscaleRows!{T}(Slice.asMutableBytes(output.sliceAt(0, 0)), BandStride, Slice.asBytes(band.sliceAt(0, 0)), BandStride, target, reduced, reduced - 1, height, depth)
        output.check(probe, 0, 0, target, height)

        output.fill(probe)
        let side = turn & 1 ? 8_u32 : 4_u32
        Av1.filterDirectional!{T}(output.at(0, 0), BandStride, band.at(0, 0), BandStride, side, side, probe.below(16) << (depth - 8), 4_u32 << (depth - 8), probe.below(7) + depth - 8, probe.below(8), av1Case!{Av1.BlockSides}(probe.below(16)), depth)
        output.check(probe, 0, 0, side, side)
    }
}

#test
{
    var probe: Av1Probe
    let bytes = Memory.new!{Band!{u8}}()
    let words = Memory.new!{Band!{u16}}()
    defer Memory.delete(bytes)
    defer Memory.delete(words)
    checkLargeCoefficients!{u8}(ref probe, bytes, 8)
    checkFarReferences!{u8}(ref probe, bytes, 8)
    checkBlocks!{u8}(ref probe, bytes, 8)
    for depth in [10_u32, 12]
    {
        checkLargeCoefficients!{u16}(ref probe, words, depth)
        checkFarReferences!{u16}(ref probe, words, depth)
        checkBlocks!{u16}(ref probe, words, depth)
    }

    Swag.require(probe.failed == 0)
}

// Grain with parameters at the ends of their ranges and points out of order, on a picture of any size.
// An odd one gets the same noise as the even one that repeats its last column.
func checkLooseGrain!{T}(probe: *Av1Probe, depth: u32)
{
    var scratch: Av1.GrainScratch
    var planes:  [3] Band!{T}
    var wider:   [3] Band!{T}
    for turn in 60_u32
    {
        probe.begin("loose grain", depth, turn, 2500 + turn)
        var picture: Av1.GrainPicture
        var grain:   Av1.FilmGrain
        picture.width          = cast(u32, probe.between(1, 140))
        picture.height         = cast(u32, probe.between(1, 140))
        picture.subsamplingX   = turn % 3 ? 1 : 0
        picture.subsamplingY   = turn % 3 == 1 ? 1 : 0
        picture.bitDepth       = depth
        grain.seed             = cast(u16, probe.next() & 0xFFFF)
        grain.lumaPointCount   = probe.below(15)
        grain.chromaFromLuma   = probe.below(4) == 0
        grain.lag              = probe.below(4)
        grain.coefficientShift = cast(u32, probe.between(6, 9))
        grain.grainShift       = probe.below(4)
        grain.scalingShift     = cast(u32, probe.between(8, 11))
        grain.overlap          = probe.flag()
        grain.restrictedRange  = probe.flag()
        for ref point in grain.lumaPoints
        {
            deref point = {cast(u8, probe.below(256)), cast(u8, probe.below(256))}
        }

        for ref value in grain.lumaCoefficients
        {
            deref value = probe.flag() ? 127 : -128
        }

        for ref chroma in grain.chroma
        {
            chroma.pointCount     = probe.below(11)
            chroma.multiplier     = probe.flag() ? 127 : -128
            chroma.lumaMultiplier = probe.flag() ? 127 : -128
            chroma.offset         = probe.flag() ? 255 : -256
            for ref point in chroma.points
            {
                deref point = {cast(u8, probe.below(256)), cast(u8, probe.below(256))}
            }

            for ref value in chroma.coefficients
            {
                deref value = probe.flag() ? 127 : -128
            }
        }

        var even = picture
        even.width = (picture.width + 1) & ~1_u32
        for plane in 3_u32
        {
            planes[plane].fill(probe)
            for row in 144_u32
            {
                let line = planes[plane].at(0, row)
                line[picture.width] = line[picture.width - 1]
            }

            planes[plane].before   = planes[plane].samples
            wider[plane]           = planes[plane]
            picture.strides[plane] = BandStride
            even.strides[plane]    = BandStride
            picture.planes[plane]  = cast([*] u8, planes[plane].at(0, 0))
            even.planes[plane]     = cast([*] u8, wider[plane].at(0, 0))
        }

        Av1.applyFilmGrain!{T}(ref picture, ref grain, ref scratch)
        Av1.applyFilmGrain!{T}(ref even, ref grain, ref scratch)
        for plane in 3_u32
        {
            let subX   = plane ? picture.subsamplingX : 0_u32
            let subY   = plane ? picture.subsamplingY : 0_u32
            let width  = (picture.width + subX) >> subX
            let height = (picture.height + subY) >> subY
            planes[plane].check(probe, 0, 0, width, height)
            for row in height
            {
                for column in width
                {
                    if planes[plane].at(column, row)[0] != wider[plane].at(column, row)[0]
                    {
                        probe.failed += 1
                    }
                }
            }
        }
    }
}

#test
{
    var probe: Av1Probe
    checkLooseGrain!{u8}(ref probe, 8)
    checkLooseGrain!{u16}(ref probe, 10)
    checkLooseGrain!{u16}(ref probe, 12)
    Swag.require(probe.failed == 0)
}
