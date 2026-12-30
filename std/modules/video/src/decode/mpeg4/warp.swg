//! Format: MPEG-4 Part 2 (Simple and Advanced Simple Profile) decoder component.
//! Supported: Rectangular 8-bit 4:2:0 video object layers: I, P, B and GMC planes, half- and quarter-sample motion, four motion vectors a macroblock, unrestricted vectors, interlaced pictures, intra AC/DC prediction, data partitioning with reversible codes, and both the H.263 and MPEG quantisers.
//! Not supported: Static sprites, sprite brightness, scalability, reduced resolution, new prediction, complexity estimation, and arbitrary object shapes.
//! Role: This file owns the global motion of a sprite plane: its trajectory, its warp, and the vector its macroblocks stand for.
//
#global namespace Mpeg4
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Errors

// The warp one global motion plane states, clause 7.8.
//
// A position of the picture maps to `origin + across * x + down * y`, in units of
// `2 << accuracy` parts of a sample shifted left by `shift`. The chrominance planes share the
// steps and start from an origin of their own.
struct Warp
{
    origin:       [2] s64     // Of the luminance plane, across and down.
    chromaOrigin: [2] s64     // Of the chrominance planes, `ChromaWarpBits` further left.
    across:       [2] s64     // What one sample to the right adds to each coordinate.
    down:         [2] s64     // What one line down adds.
    accuracy:     u32
    shift:        u32
    translation:  bool     // The picture moves as a whole, and only the origins matter.
}

// How much finer the chrominance origins are than the luminance ones.
const ChromaWarpBits = 2_u32

// The range a warp has to stay in for the positions of the largest picture to stay exact.
private const WarpLimit = 1_s64 << 40

impl Warp
{
    // Reads the trajectories of the warping points and derives the warp, clauses 6.2.5.4 and 7.8.4.
    mtd read(layer: *const Layer, reader: *BitReader) fail
    {
        var moved: [3, 2] s64
        for point in cast(u64, layer.warpPoints)
        {
            for component in 2_u64
            {
                moved[point, component] = cast(s64, try readTrajectory(reader))
                try reader.marker()
            }
        }

        deref me  = {}
        .accuracy = layer.warpAccuracy

        // Each corner moves by its own trajectory on top of the one of the first corner.
        let unit   = 2_s64 << .accuracy
        let scale  = 16 / unit
        let width  = cast(s64, layer.width)
        let height = cast(s64, layer.height)
        var first:  [2] s64
        var second: [2] s64
        var third:  [2] s64
        for component in 2_u64
        {
            let base = moved[0, component]
            first[component]  = (unit / 2) * base
            second[component] = (unit / 2) * (2 * (component ? 0_s64 : width) + base + moved[1, component])
            third[component]  = (unit / 2) * (2 * (component ? height : 0_s64) + base + moved[2, component])
        }

        if layer.warpPoints < 2
        {
            .translate(first)
            return
        }

        // The warp is stated over the powers of two at or above the picture size, so that a
        // position needs shifts alone. Both corners are moved there along the edges they sit on.
        var alpha = 1_u32
        var beta  = 0_u32
        while (1_s64 << alpha) < width
        {
            alpha += 1
        }

        while (1_s64 << beta) < height
        {
            beta += 1
        }

        let spanX = 1_s64 << alpha
        let spanY = 1_s64 << beta
        var stepX: [2] s64
        var stepY: [2] s64
        for component in 2_u64
        {
            let edgeX = component ? 0_s64 : 16 * width
            let edgeY = component ? 16 * height : 0_s64
            let atX   = (component ? 0_s64 : 16 * spanX) + divideNearest((width - spanX) * scale * first[component] + spanX * (scale * second[component] - edgeX), width)
            let atY   = (component ? 16 * spanY : 0_s64) + divideNearest((height - spanY) * scale * first[component] + spanY * (scale * third[component] - edgeY), height)
            stepX[component] = atX - scale * first[component]
            stepY[component] = atY - scale * first[component]
        }

        let common = Math.min(alpha, beta)
        let rho    = 3 - .accuracy
        if layer.warpPoints == 2
        {
            // Two points turn and scale the picture: the lines follow the columns at a right angle.
            .shift   = alpha + rho
            .across  = stepX
            .down[0] = -stepX[1]
            .down[1] = stepX[0]
            for component in 2_u64
            {
                .origin[component]       = first[component] * (1_s64 << .shift) + (1_s64 << (.shift - 1))
                .chromaOrigin[component] = .across[component] + .down[component] + 2 * spanX * scale * first[component] - 16 * spanX + (1_s64 << (.shift + 1))
            }
        }
        else
        {
            let spreadX = spanX >> common
            let spreadY = spanY >> common
            .shift = alpha + beta + rho - common
            for component in 2_u64
            {
                .across[component]       = stepX[component] * spreadY
                .down[component]         = stepY[component] * spreadX
                .origin[component]       = first[component] * (1_s64 << .shift) + (1_s64 << (.shift - 1))
                .chromaOrigin[component] = .across[component] + .down[component] + 2 * spanX * spreadY * scale * first[component] - 16 * spanX * spreadY + (1_s64 << (.shift + 1))
            }
        }

        for component in 2_u64
        {
            let reach = Math.abs(.origin[component]) + Math.abs(.chromaOrigin[component]) + (Math.abs(.across[component]) + Math.abs(.down[component])) * (width + height + 32)
            if reach >= WarpLimit
            {
                fail InvalidFormatError{"MPEG-4 global motion points too far outside its picture"}
            }
        }

        // A warp that only moves the picture is resolved once and for all.
        let still = unit << .shift
        if .across[0] == still and not .across[1] and not .down[0] and .down[1] == still
        {
            for component in 2_u64
            {
                .origin[component]       >>= .shift
                .chromaOrigin[component] >>= .shift + ChromaWarpBits
            }

            .translation = true
        }
    }

    // The warp of a plane that moves as a whole.
    private mtd translate(first: [2] s64)
    {
        .translation = true
        for component in 2_u64
        {
            .origin[component]       = first[component]
            .chromaOrigin[component] = (first[component] >> 1) | (first[component] & 1)
        }
    }

    // The vector a macroblock under global motion leaves for its neighbours to predict from: the
    // mean over its samples, clause 7.8.7.3.
    mtd const averageVector(mbX, mbY: s32, fcode: u32, quarterSample: bool)->Vector
    {
        let finer = quarterSample ? 1_u32 : 0_u32
        let limit = 1_s64 << (fcode + 4)
        var result: [2] s32
        for component in 2_u64
        {
            var mean: s64
            if .translation
            {
                mean = roundWarp(.origin[component] << finer, .accuracy)
            }
            else
            {
                let unit   = 1_s64 << (.shift + .accuracy + 1)
                let across = .across[component] - (component ? 0_s64 : unit)
                let down   = .down[component] - (component ? unit : 0_s64)
                let corner = .origin[component] + across * cast(s64, mbX) * 16 + down * cast(s64, mbY) * 16
                for y in 16_s64
                {
                    for x in 16_s64
                    {
                        mean += (corner + down * y + across * x) >> .shift
                    }
                }

                mean = roundWarp(mean, .accuracy + 8 - finer)
            }

            result[component] = cast(s32, Math.clamp(mean, -limit, limit - 1))
        }

        return {result[0], result[1]}
    }
}

// Reads one component of a trajectory, Table B.33: how many bits it takes, then the bits, coded
// as a direct-current difference is.
private func readTrajectory(reader: *BitReader)->s32 fail
{
    var size = reader.read(2)
    if size
    {
        size = size * 2 + reader.bit() - 1
        if size == 6
        {
            while reader.bit() != 0
            {
                size += 1
                if size > 14
                {
                    fail InvalidFormatError{"MPEG-4 plane states an unknown trajectory length"}
                }
            }
        }
    }

    return size ? readSignedBits(reader, size) : 0
}

// A division by a power of two to the nearest integer, halves away from zero.
private func roundWarp(value: s64, bits: u32)->s64
{
    let half = (1_s64 << bits) >> 1
    return value > 0 ? (value + half) >> bits : (value + half - 1) >> bits
}

// Predicts a block of `Size` by `Size` samples of a plane under global motion, clause 7.8.5.
// `origin` maps the first sample of the block, and stands `finer` bits further left than the
// units of `warp`, as the chrominance origins do.
func compensateWarp!{Size: u64}(destination: [..] u8, destinationStride: u64, reference: *const Reference, x, y: s32, origin: [2] s64, warp: *const Warp, finer, rounding: u32)
{
    let samples = reference.samples
    let bits    = warp.accuracy + 1
    let mask    = cast(s32, (1_u32 << bits) - 1)
    if warp.translation
    {
        // Every sample sits at the same place between its neighbours, in sixteenths.
        let scale  = 3 - warp.accuracy
        let partX  = cast(u16, (cast(s32, origin[0] & cast(s64, mask))) << scale)
        let partY  = cast(u16, (cast(s32, origin[1] & cast(s64, mask))) << scale)
        let first  = reference.locateOffset(cast(s32, origin[0] >> bits) + x, cast(s32, origin[1] >> bits) + y, Size, Size)
        let weight = [Math.Simd.splatWide((16 - partX) * (16 - partY)), Math.Simd.splatWide(partX * (16 - partY)), Math.Simd.splatWide((16 - partX) * partY), Math.Simd.splatWide(partX * partY)]
        let bias   = Math.Simd.splatWide(cast(u16, 128 - rounding))
        for row in Size
        {
            let above = first + row * reference.stride
            let below = above + reference.stride
            let sum   = Math.Simd.widen(Slice.loadAt!{Math.Simd.U8x16}(samples, above)) * weight[0] +
                        Math.Simd.widen(Slice.loadAt!{Math.Simd.U8x16}(samples, above + 1)) * weight[1] +
                        Math.Simd.widen(Slice.loadAt!{Math.Simd.U8x16}(samples, below)) * weight[2] +
                        Math.Simd.widen(Slice.loadAt!{Math.Simd.U8x16}(samples, below + 1)) * weight[3]
            let pixels = Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x16, (sum + bias) >> 8_u32))
            let at     = row * destinationStride
            #static if Size == 16
            {
                Slice.storeAt(destination, at, pixels)
            }
            else
            {
                Slice.storeAt(destination, at, cast #bit(Math.Simd.U64x2, pixels)[0])
            }
        }

        return
    }

    let one   = 1_s32 << bits
    let shift = warp.shift + finer
    let half  = (1_s32 << (2 * bits - 1)) - cast(s32, rounding)
    let farX  = cast(s64, reference.width) + 1
    let farY  = cast(s64, reference.height) + 1
    for row in Size
    {
        var atX = origin[0] + (warp.down[0] << finer) * cast(s64, row)
        var atY = origin[1] + (warp.down[1] << finer) * cast(s64, row)
        for column in Size
        {
            // Clamping a position to the padding keeps the samples it reads: past the edge they
            // are all the same.
            let wholeX = Math.clamp(atX >> (shift + bits), -2_s64, farX)
            let wholeY = Math.clamp(atY >> (shift + bits), -2_s64, farY)
            let partX  = cast(s32, (atX >> shift) & cast(s64, mask))
            let partY  = cast(s32, (atY >> shift) & cast(s64, mask))
            let from   = cast(u64, cast(s64, reference.origin) + wholeY * cast(s64, reference.stride) + wholeX)
            let below  = from + reference.stride
            let top    = cast(s32, samples[from]) * (one - partX) + cast(s32, samples[from + 1]) * partX
            let bottom = cast(s32, samples[below]) * (one - partX) + cast(s32, samples[below + 1]) * partX
            destination[row * destinationStride + column] = cast(u8, (top * (one - partY) + bottom * partY + half) >> (2 * bits))
            atX += warp.across[0] << finer
            atY += warp.across[1] << finer
        }
    }
}
