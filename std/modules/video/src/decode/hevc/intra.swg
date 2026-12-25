//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to sixteen bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: separate colour planes, and the multilayer, 3D, and screen content extensions.
//! Role: This file owns intra luma and chroma prediction.
//
#global namespace Hevc
#global internal

using Core, Core.Math

// Table 8-4: above this distance from the horizontal and vertical directions, the neighbouring
// samples are smoothed before an angular prediction reads them.
const IntraSmoothingThreshold: [4] u8 = [0, 7, 1, 0]

// The reference samples of one intra prediction, in the order clause 8.4.4.2.2 substitutes them.
//
// Index `2 * nTbS` holds the corner. Below it the left column runs upward, and above it the top
// row runs rightward, so a single forward pass fills every sample that was not available.
struct IntraReference
{
    samples:   [129] u16
    available: [129] bool
    count:     u32     // Samples in use, which is `4 * nTbS + 1`.
    size:      u32     // nTbS.
}

// Keep the reference and the later filtered/angular workspace disjoint within
// Decoder.residual, which is no longer live while an intra block is predicted.
const IntraScratchOffset = 128_u32
#assert(#sizeof(IntraReference) <= IntraScratchOffset * #sizeof(s32))

impl IntraReference
{
    #[Swag.Inline]
    mtd const left(y: u32)->u16 => .samples[.size * 2 - 1 - y]

    #[Swag.Inline]
    mtd const corner()->u16 => .samples[.size * 2]

    #[Swag.Inline]
    mtd const top(x: u32)->u16 => .samples[.size * 2 + 1 + x]

    #[Swag.Inline]
    mtd setLeft(y: u32, value: u16) { .samples[.size * 2 - 1 - y] = value }

    #[Swag.Inline]
    mtd setCorner(value: u16) { .samples[.size * 2] = value }

    #[Swag.Inline]
    mtd setTop(x: u32, value: u16) { .samples[.size * 2 + 1 + x] = value }
}

// Four columns fit in the low lanes; the reference array owns the wider
// load, and each row writes exactly four samples to the prediction buffer.
#[Swag.NoInline]
func predictPlanar4(reference: *const IntraReference, destination: [*] u16)
{
    let top          = Simd.load(ref reference.samples[9])
    let leftWeights  = cast(Simd.U16x8, [3_u16, 2, 1, 0, 0, 0, 0, 0])
    let rightWeights = cast(Simd.U16x8, [1_u16, 2, 3, 4, 0, 0, 0, 0])
    let right        = Simd.splat(reference.top(4))
    let bottom       = cast(u32, reference.left(4))
    for y in 4_u32
    {
        let left      = Simd.splat(reference.left(y))
        let topWeight = Simd.splat(cast(u16, (3 - y)))
        let bias      = Simd.splat(cast(u16, ((y + 1) * bottom + 4)))
        let values    = (leftWeights * left + rightWeights * right + topWeight * top + bias) >> 3
        cast([*] u64, (destination + 4 * y))[0] = cast #bit(Simd.U64x2, values)[0]
    }
}

// The planar numerator is at most 2 * 32 * 1023 + 32, so unsigned
// 16-bit lanes hold every intermediate for the supported 8/10-bit profiles.
#[Swag.NoInline]
func predictPlanarPacked(reference: *const IntraReference, destination: [*] u16, size, log2Size: u32)
{
    let indices = cast(Simd.U16x8, [0_u16, 1, 2, 3, 4, 5, 6, 7])
    let right   = Simd.splat(reference.top(size))
    let bottom  = cast(u32, reference.left(size))
    let size8   = Simd.splat(cast(u16, size))
    let one     = Simd.splat(1_u16)
    for y in size
    {
        let left      = Simd.splat(reference.left(y))
        let topWeight = Simd.splat(cast(u16, (size - 1 - y)))
        let bias      = Simd.splat(cast(u16, ((y + 1) * bottom + size)))
        var x         = 0_u32
        while x < size
        {
            let rightWeight = indices + Simd.splat(cast(u16, x)) + one
            let leftWeight  = size8 - rightWeight
            let top         = Simd.load(ref reference.samples[2 * size + 1 + x])
            let values      = leftWeight * left + rightWeight * right + topWeight * top + bias
            Simd.store(destination + y * size + x, values >> (log2Size + 1))
            x += 8
        }
    }
}

// Write the vertical angular predictor by rows. Its weighted sum is at most
// 32 * 1023 + 16 for Main10, so unsigned 16-bit lanes are sufficient. The
// reference points into a 160-sample buffer, including for four-wide loads.
#[Swag.NoInline]
func predictAngularVertical(main: [*] const u16, destination: [*] u16, size: u32, angle: s32)
{
    for row in size
    {
        let step   = cast(s32, (row + 1)) * angle
        let shift  = step >> 5
        let blend  = step & 31
        let source = main + cast(s64, (shift + 1))
        let out    = destination + row * size
        if blend == 0
        {
            if size == 4
            {
                cast([*] u64, out)[0] = cast([*] const u64, source)[0]
            }
            else
            {
                var x = 0_u32
                while x < size
                {
                    Simd.store(out + x, Simd.load(source + x))
                    x += 8
                }
            }

            continue
        }

        let firstWeight  = Simd.splat(cast(u16, (32 - blend)))
        let secondWeight = Simd.splat(cast(u16, blend))
        let rounding     = Simd.splat(16_u16)
        if size == 4
        {
            let values = (Simd.load(source) * firstWeight + Simd.load(source + 1) * secondWeight + rounding) >> 5
            cast([*] u64, out)[0] = cast #bit(Simd.U64x2, values)[0]
        }
        else
        {
            var x = 0_u32
            while x < size
            {
                let values = (Simd.load(source + x) * firstWeight + Simd.load(source + x + 1) * secondWeight + rounding) >> 5
                Simd.store(out + x, values)
                x += 8
            }
        }
    }
}

// Compute up to eight samples of one horizontal column. The source points
// into the same padded angular reference used by vertical prediction.
#[Swag.Inline]
private func angularColumn(main: [*] const u16, position: u32, angle: s32)->Simd.U16x8
{
    let step         = cast(s32, (position + 1)) * angle
    let blend        = step & 31
    let source       = main + cast(s64, ((step >> 5) + 1))
    let firstWeight  = Simd.splat(cast(u16, (32 - blend)))
    let secondWeight = Simd.splat(cast(u16, blend))
    return (Simd.load(source) * firstWeight + Simd.load(source + 1) * secondWeight + Simd.splat(16_u16)) >> 5
}

// Transpose four predicted columns into four consecutive four-sample rows.
#[Swag.NoInline]
func predictAngularHorizontal4(main: [*] const u16, destination: [*] u16, angle: s32)
{
    let c0 = angularColumn(main, 0, angle)
    let c1 = angularColumn(main, 1, angle)
    let c2 = angularColumn(main, 2, angle)
    let c3 = angularColumn(main, 3, angle)
    let p0 = cast #bit(Simd.U32x4, Simd.interleaveLow(c0, c1))
    let p1 = cast #bit(Simd.U32x4, Simd.interleaveLow(c2, c3))
    Simd.store(destination, cast #bit(Simd.U16x8, Simd.interleaveLow(p0, p1)))
    Simd.store(destination + 8, cast #bit(Simd.U16x8, Simd.interleaveHigh(p0, p1)))
}

// A zero-angle horizontal prediction repeats one reference sample per row.
#[Swag.NoInline]
func predictAngularHorizontalZero(main: [*] const u16, destination: [*] u16, size: u32)
{
    for y in size
    {
        let values = Simd.splat(main[y + 1])
        let out    = destination + y * size
        if size == 4
        {
            cast([*] u64, out)[0] = cast #bit(Simd.U64x2, values)[0]
        }
        else
        {
            var x = 0_u32
            while x < size
            {
                Simd.store(out + x, values)
                x += 8
            }
        }
    }
}

// Predict an 8x8 tile as eight columns, then transpose it into destination
// rows without a temporary tile. All supported larger sizes are multiples of eight.
#[Swag.NoInline]
func predictAngularHorizontalPacked(main: [*] const u16, destination: [*] u16, size: u32, angle: s32)
{
    var y = 0_u32
    while y < size
    {
        var x = 0_u32
        while x < size
        {
            let referenceSamples = main + y
            let c0 = angularColumn(referenceSamples, x, angle)
            let c1 = angularColumn(referenceSamples, x + 1, angle)
            let c2 = angularColumn(referenceSamples, x + 2, angle)
            let c3 = angularColumn(referenceSamples, x + 3, angle)
            let c4 = angularColumn(referenceSamples, x + 4, angle)
            let c5 = angularColumn(referenceSamples, x + 5, angle)
            let c6 = angularColumn(referenceSamples, x + 6, angle)
            let c7 = angularColumn(referenceSamples, x + 7, angle)
            let a0 = Simd.interleaveLow(c0, c1)
            let a1 = Simd.interleaveLow(c2, c3)
            let a2 = Simd.interleaveLow(c4, c5)
            let a3 = Simd.interleaveLow(c6, c7)
            let a4 = Simd.interleaveHigh(c0, c1)
            let a5 = Simd.interleaveHigh(c2, c3)
            let a6 = Simd.interleaveHigh(c4, c5)
            let a7 = Simd.interleaveHigh(c6, c7)
            let b0 = Simd.interleaveLow(cast #bit(Simd.U32x4, a0), cast #bit(Simd.U32x4, a1))
            let b1 = Simd.interleaveHigh(cast #bit(Simd.U32x4, a0), cast #bit(Simd.U32x4, a1))
            let b2 = Simd.interleaveLow(cast #bit(Simd.U32x4, a2), cast #bit(Simd.U32x4, a3))
            let b3 = Simd.interleaveHigh(cast #bit(Simd.U32x4, a2), cast #bit(Simd.U32x4, a3))
            let b4 = Simd.interleaveLow(cast #bit(Simd.U32x4, a4), cast #bit(Simd.U32x4, a5))
            let b5 = Simd.interleaveHigh(cast #bit(Simd.U32x4, a4), cast #bit(Simd.U32x4, a5))
            let b6 = Simd.interleaveLow(cast #bit(Simd.U32x4, a6), cast #bit(Simd.U32x4, a7))
            let b7 = Simd.interleaveHigh(cast #bit(Simd.U32x4, a6), cast #bit(Simd.U32x4, a7))
            Simd.store(destination + (y + 0) * size + x, cast #bit(Simd.U16x8, Simd.interleaveLow(cast #bit(Simd.U64x2, b0), cast #bit(Simd.U64x2, b2))))
            Simd.store(destination + (y + 1) * size + x, cast #bit(Simd.U16x8, Simd.interleaveHigh(cast #bit(Simd.U64x2, b0), cast #bit(Simd.U64x2, b2))))
            Simd.store(destination + (y + 2) * size + x, cast #bit(Simd.U16x8, Simd.interleaveLow(cast #bit(Simd.U64x2, b1), cast #bit(Simd.U64x2, b3))))
            Simd.store(destination + (y + 3) * size + x, cast #bit(Simd.U16x8, Simd.interleaveHigh(cast #bit(Simd.U64x2, b1), cast #bit(Simd.U64x2, b3))))
            Simd.store(destination + (y + 4) * size + x, cast #bit(Simd.U16x8, Simd.interleaveLow(cast #bit(Simd.U64x2, b4), cast #bit(Simd.U64x2, b6))))
            Simd.store(destination + (y + 5) * size + x, cast #bit(Simd.U16x8, Simd.interleaveHigh(cast #bit(Simd.U64x2, b4), cast #bit(Simd.U64x2, b6))))
            Simd.store(destination + (y + 6) * size + x, cast #bit(Simd.U16x8, Simd.interleaveLow(cast #bit(Simd.U64x2, b5), cast #bit(Simd.U64x2, b7))))
            Simd.store(destination + (y + 7) * size + x, cast #bit(Simd.U16x8, Simd.interleaveHigh(cast #bit(Simd.U64x2, b5), cast #bit(Simd.U64x2, b7))))
            x += 8
        }

        y += 8
    }
}

// Strong smoothing interpolates 63 positions between each edge's endpoints.
// At ten bits the numerator is at most 64 * 1023 + 32, within u16.
#[Swag.NoInline]
func smoothStrongReference(reference: *IntraReference, corner, lastTop, lastLeft: u16, bitDepth = 10_u32)
{
    var index = 0_u32
    if bitDepth <= 10
    {
        let ascending  = cast(Simd.U16x8, [1_u16, 2, 3, 4, 5, 6, 7, 8])
        let descending = cast(Simd.U16x8, [8_u16, 7, 6, 5, 4, 3, 2, 1])
        let full       = Simd.splat(64_u16)
        let corner8    = Simd.splat(corner)
        let top8       = Simd.splat(lastTop)
        let left8      = Simd.splat(lastLeft)
        let rounding   = Simd.splat(32_u16)
        while index + 8 <= 63
        {
            let base       = Simd.splat(cast(u16, index))
            let topWeight  = base + ascending
            let leftWeight = base + descending
            let top        = ((full - topWeight) * corner8 + topWeight * top8 + rounding) >> 6
            let left       = ((full - leftWeight) * corner8 + leftWeight * left8 + rounding) >> 6
            Simd.store(ref reference.samples[65 + index], top)
            Simd.store(ref reference.samples[56 - index], left)
            index += 8
        }
    }

    while index < 63
    {
        let weight = index + 1
        reference.setLeft(index, cast(u16, (((64 - weight) * cast(u32, corner) + weight * cast(u32, lastLeft) + 32) >> 6)))
        reference.setTop(index, cast(u16, (((64 - weight) * cast(u32, corner) + weight * cast(u32, lastTop) + 32) >> 6)))
        index += 1
    }
}

const ReverseIntraWords = cast(Simd.U8x16, [14_u8, 15, 12, 13, 10, 11, 8, 9, 6, 7, 4, 5, 2, 3, 0, 1])
const ReverseIntraFour  = cast(Simd.U8x16, [6_u8, 7, 4, 5, 2, 3, 0, 1, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])

// Copy the main angular reference in prediction order; the left reference is
// stored in reverse, so reverse eight words per step. The only shorter case
// is a four-sample negative-angle block and uses an exact eight-byte load.
#[Swag.NoInline]
func prepareAngularMain(reference: *const IntraReference, main: [*] u16, size: u32, vertical, extended: bool)
{
    main[0] = reference.corner()
    let count = extended ? 2 * size : size
    if count == 4
    {
        if vertical
        {
            cast([*] u64, (main + 1))[0] = cast([*] const u64, ref reference.samples[2 * size + 1])[0]
        }
        else
        {
            let input    = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, ref reference.samples[2 * size - 4])[0]))
            let reversed = Simd.shuffle(input, ReverseIntraFour)
            cast([*] u64, (main + 1))[0] = cast #bit(Simd.U64x2, reversed)[0]
        }

        return
    }

    var index = 0_u32
    while index < count
    {
        if vertical
        {
            Simd.store(main + 1 + index, Simd.load(ref reference.samples[2 * size + 1 + index]))
        }
        else
        {
            let input = cast #bit(Simd.U8x16, Simd.load(ref reference.samples[2 * size - index - 8]))
            Simd.store(main + 1 + index, cast #bit(Simd.U16x8, Simd.shuffle(input, ReverseIntraWords)))
        }

        index += 8
    }
}

// The corresponding vertical edge is strided in the output block. Reverse
// the contiguous reference lanes, then scatter only the corrected column.
#[Swag.NoInline]
func blendAngularLeftEdge(reference: *const IntraReference, destination: [*] u16, size: u32, maximum: s32)
{
    let top    = Simd.splat(cast(s16, reference.top(0)))
    let corner = Simd.splat(cast(s16, reference.corner()))
    let zero   = Simd.splat(0_s16)
    let max    = Simd.splat(cast(s16, maximum))
    if size == 4
    {
        let input  = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, ref reference.samples[2 * size - 4])[0]))
        let left   = cast #bit(Simd.S16x8, Simd.shuffle(input, ReverseIntraFour))
        let values = cast #bit(Simd.U16x8, Math.clamp(top + ((left - corner) >> 1), zero, max))
        let packed = cast #bit(Simd.U64x2, values)[0]
        destination[0]        = cast #wrap(u16, packed)
        destination[size]     = cast #wrap(u16, (packed >> 16))
        destination[2 * size] = cast #wrap(u16, (packed >> 32))
        destination[3 * size] = cast #wrap(u16, (packed >> 48))
        return
    }

    var y = 0_u32
    while y < size
    {
        let input  = cast #bit(Simd.U8x16, Simd.load(ref reference.samples[2 * size - y - 8]))
        let left   = cast #bit(Simd.S16x8, Simd.shuffle(input, ReverseIntraWords))
        let values = cast #bit(Simd.U16x8, Math.clamp(top + ((left - corner) >> 1), zero, max))
        let packed = cast #bit(Simd.U64x2, values)
        let low    = packed[0]
        let high   = packed[1]
        let out    = destination + y * size
        out[0]        = cast #wrap(u16, low)
        out[size]     = cast #wrap(u16, (low >> 16))
        out[2 * size] = cast #wrap(u16, (low >> 32))
        out[3 * size] = cast #wrap(u16, (low >> 48))
        out[4 * size] = cast #wrap(u16, high)
        out[5 * size] = cast #wrap(u16, (high >> 16))
        out[6 * size] = cast #wrap(u16, (high >> 32))
        out[7 * size] = cast #wrap(u16, (high >> 48))
        y             += 8
    }
}

// The pure horizontal mode corrects its top row from the opposite reference.
// Samples and differences stay within signed 16-bit lanes at ten bits.
#[Swag.NoInline]
func blendAngularTopEdge(reference: *const IntraReference, destination: [*] u16, size: u32, maximum: s32)
{
    let left   = Simd.splat(cast(s16, reference.left(0)))
    let corner = Simd.splat(cast(s16, reference.corner()))
    let zero   = Simd.splat(0_s16)
    let max    = Simd.splat(cast(s16, maximum))
    let source = cast([*] const u16, ref reference.samples[2 * size + 1])
    if size == 4
    {
        let top    = cast #bit(Simd.S16x8, Simd.splat(cast([*] const u64, source)[0]))
        let values = Math.clamp(left + ((top - corner) >> 1), zero, max)
        cast([*] u64, destination)[0] = cast #bit(Simd.U64x2, values)[0]
        return
    }

    var x = 0_u32
    while x < size
    {
        let top    = cast #bit(Simd.S16x8, Simd.load(source + x))
        let values = Math.clamp(left + ((top - corner) >> 1), zero, max)
        Simd.store(destination + x, cast #bit(Simd.U16x8, values))
        x += 8
    }
}

impl Decoder
{
    // The planar numerators of more than ten bits can exceed an unsigned sixteen-bit lane.
    private mtd predictPlanarWide(reference: *const IntraReference, size, log2Size: u32)
    {
        let right  = cast(u32, reference.top(size))
        let bottom = cast(u32, reference.left(size))
        for y in size
        {
            let left = cast(u32, reference.left(y))
            let bias = (y + 1) * bottom + size
            for x in size
            {
                let top   = cast(u32, reference.top(x))
                let value = (size - 1 - x) * left + (x + 1) * right + (size - 1 - y) * top + bias
                .predSamples[y * size + x] = cast(u16, (value >> (log2Size + 1)))
            }
        }
    }

    private mtd predictAngular12(main: [*] const u16, size: u32, angle: s32, vertical: bool)
    {
        let destination = cast([*] u16, ref .predSamples[0])
        if vertical
        {
            for y in size
            {
                let step   = cast(s32, (y + 1)) * angle
                let source = main + cast(s64, ((step >> 5) + 1))
                let blend  = step & 31
                let out    = destination + y * size
                if size == 4
                {
                    cast([*] u64, out)[0] = cast #bit(Simd.U64x2, angularSamples12(source, blend))[0]
                    continue
                }

                var x = 0_u32
                while x < size
                {
                    Simd.store(out + x, angularSamples12(source + x, blend))
                    x += 8
                }
            }

            return
        }

        if size == 4
        {
            let c0 = angularColumn12(main, 0, angle)
            let c1 = angularColumn12(main, 1, angle)
            let c2 = angularColumn12(main, 2, angle)
            let c3 = angularColumn12(main, 3, angle)
            let p0 = cast #bit(Simd.U32x4, Simd.interleaveLow(c0, c1))
            let p1 = cast #bit(Simd.U32x4, Simd.interleaveLow(c2, c3))
            Simd.store(destination, cast #bit(Simd.U16x8, Simd.interleaveLow(p0, p1)))
            Simd.store(destination + 8, cast #bit(Simd.U16x8, Simd.interleaveHigh(p0, p1)))
            return
        }

        var y = 0_u32
        while y < size
        {
            var x = 0_u32
            while x < size
            {
                let source  = main + y
                var columns = [
                    angularColumn12(source, x, angle),
                    angularColumn12(source, x + 1, angle),
                    angularColumn12(source, x + 2, angle),
                    angularColumn12(source, x + 3, angle),
                    angularColumn12(source, x + 4, angle),
                    angularColumn12(source, x + 5, angle),
                    angularColumn12(source, x + 6, angle),
                    angularColumn12(source, x + 7, angle)]
                Simd.transpose8x8(ref columns)
                Simd.store(destination + y * size + x, columns[0])
                Simd.store(destination + (y + 1) * size + x, columns[1])
                Simd.store(destination + (y + 2) * size + x, columns[2])
                Simd.store(destination + (y + 3) * size + x, columns[3])
                Simd.store(destination + (y + 4) * size + x, columns[4])
                Simd.store(destination + (y + 5) * size + x, columns[5])
                Simd.store(destination + (y + 6) * size + x, columns[6])
                Simd.store(destination + (y + 7) * size + x, columns[7])
                x += 8
            }

            y += 8
        }
    }

    // Predicts one intra transform block into `.predSamples`, clause 8.4.4.2.
    //
    // `(x, y)` is the position of the block in samples of its own component, and `xLuma`,
    // `yLuma` the same position in luma samples, which is what availability is answered in.
    mtd intraPredict(x, y, xLuma, yLuma: s32, log2Size, component, mode: u32)
    {
        let sps      = unwrap .activeSps
        let size     = 1_u32 << log2Size
        let bitDepth = component == 0 ? sps.bitDepthLuma : sps.bitDepthChroma

        let reference = cast(*IntraReference, ref .residual[0])
        .gatherReference(reference, x, y, xLuma, yLuma, size, component, bitDepth)
        .filterReference(reference, size, log2Size, component, mode, bitDepth)

        switch
        {
        case mode == IntraPlanar:
            if bitDepth > 12 or (bitDepth > 10 and size >= 8)
            {
                .predictPlanarWide(reference, size, log2Size)
            }
            else if size >= 8
            {
                predictPlanarPacked(reference, ref .predSamples[0], size, log2Size)
            }
            else
            {
                predictPlanar4(reference, ref .predSamples[0])
            }

        case mode == IntraDc:
            .predictDc(reference, size, log2Size, component, bitDepth)

        default:
            .predictAngular(reference, size, component, mode, bitDepth)
        }
    }

    // Collects the neighbouring samples of one block and substitutes the ones that are missing,
    // clauses 8.4.4.2.1 and 8.4.4.2.2.
    mtd gatherReference(reference: *IntraReference, x, y, xLuma, yLuma: s32, size, component, bitDepth: u32)
    {
        let sps    = unwrap .activeSps
        let pps    = unwrap .activePps
        let frame  = unwrap .current
        let total  = size * 2
        let scaleX = component == 0 ? 1_s32 : cast(s32, sps.subWidthC)
        let scaleY = component == 0 ? 1_s32 : cast(s32, sps.subHeightC)

        reference.size  = size
        reference.count = total * 2 + 1

        // A group is the samples of one luma block of four, the grain of the prediction modes.
        let stepX       = component == 0 ? 4_u32 : 2_u32
        let stepY       = scaleY == 1 ? 4_u32 : 2_u32
        let stride      = component == 0 ? frame.strideLuma : frame.strideChroma
        let constrained = pps.constrainedIntraPred
        var missing     = false

        // The corner.
        let cornerAvailable = .isIntraNeighbourAvailable(xLuma, yLuma, xLuma - 1, yLuma - 1, constrained)
        reference.available[total] = cornerAvailable
        if cornerAvailable
        {
            reference.setCorner(.reconstructedSample(component, x - 1, y - 1))
        }
        else
        {
            missing = true
        }

        // Each side is the length of two blocks. What borders one of them is decoded as a whole
        // before or after this block, so it is asked once, and only the picture edge cuts it short.
        let left = component == 0 ? unwrap frame.lumaAt(x - 1, y) : frame.chromaAtMutable(component - 1, x - 1, y)
        for half in 2_u32
        {
            let first = half * size
            let yNb   = yLuma + cast(s32, first) * scaleY
            let run   = .isAvailable(xLuma, yLuma, xLuma - 1, yNb) ? Math.min(size, cast(u32, (cast(s32, sps.height) - yNb) / scaleY)) : 0_u32
            missing = missing or run != size or constrained

            // Left samples come from successive rows and land in reverse order.
            var offset = first
            while offset < first + size
            {
                let index     = total - offset - stepY
                let available = offset - first < run and (not constrained or .predMode[.blockIndex(xLuma - 1, yLuma + cast(s32, offset) * scaleY)] == ModeIntra)
                let samples   = left + cast(u64, offset) * stride
                if stepY == 4
                {
                    cast([*] u32, ref reference.available[index])[0] = available ? 0x01010101_u32 : 0_u32
                    if available
                    {
                        let values = (cast(u64, samples[0]) << 48) | (cast(u64, samples[stride]) << 32) |
                                     (cast(u64, samples[2 * stride]) << 16) | cast(u64, samples[3 * stride])
                        cast([*] u64, ref reference.samples[index])[0] = values
                    }
                }
                else
                {
                    cast([*] u16, ref reference.available[index])[0] = available ? 0x0101_u16 : 0_u16
                    if available
                    {
                        cast([*] u32, ref reference.samples[index])[0] = (cast(u32, samples[0]) << 16) | cast(u32, samples[stride])
                    }
                }

                offset += stepY
            }
        }

        // The top row, rightward. Its samples are contiguous in the plane and in the reference.
        let top = component == 0 ? unwrap frame.lumaAt(x, y - 1) : frame.chromaAtMutable(component - 1, x, y - 1)
        for half in 2_u32
        {
            let first = half * size
            let xNb   = xLuma + cast(s32, first) * scaleX
            let run   = .isAvailable(xLuma, yLuma, xNb, yLuma - 1) ? Math.min(size, cast(u32, (cast(s32, sps.width) - xNb) / scaleX)) : 0_u32
            missing = missing or run != size or constrained

            var offset = first
            while offset < first + size
            {
                let index     = total + 1 + offset
                let available = offset - first < run and (not constrained or .predMode[.blockIndex(xLuma + cast(s32, offset) * scaleX, yLuma - 1)] == ModeIntra)
                if component == 0
                {
                    cast([*] u32, ref reference.available[index])[0] = available ? 0x01010101_u32 : 0_u32
                    if available
                    {
                        cast([*] u64, ref reference.samples[index])[0] = cast([*] const u64, top + offset)[0]
                    }
                }
                else
                {
                    cast([*] u16, ref reference.available[index])[0] = available ? 0x0101_u16 : 0_u16
                    if available
                    {
                        cast([*] u32, ref reference.samples[index])[0] = cast([*] const u32, top + offset)[0]
                    }
                }

                offset += stepX
            }
        }

        if missing
        {
            .substituteReference(reference, bitDepth)
        }
    }

    // Reports whether a neighbouring sample may be used for intra prediction, clause 8.4.4.2.1.
    //
    // Constrained intra prediction refuses everything an inter block reconstructed, so a picture
    // stays decodable when the pictures it predicted from were lost.
    private mtd const isIntraNeighbourAvailable(xCurr, yCurr, xNb, yNb: s32, constrained: bool)->bool
        => .isAvailable(xCurr, yCurr, xNb, yNb) and (not constrained or .predMode[.blockIndex(xNb, yNb)] == ModeIntra)

    // Fills the reference samples that were not available, clause 8.4.4.2.2.
    private mtd const substituteReference(reference: *IntraReference, bitDepth: u32)
    {
        let count = reference.count

        var firstAvailable = count
        for index in count where reference.available[index]
        {
            firstAvailable = index
            break
        }

        if firstAvailable == count
        {
            // Nothing around the block was decoded: the whole reference is the midpoint of the
            // sample range.
            let midpoint = cast(u16, (1_u32 << (bitDepth - 1)))
            for index in count
            {
                reference.samples[index] = midpoint
            }

            return
        }

        // The search runs from the bottom of the left column upward and then along the top row,
        // which is exactly the order the array is laid out in.
        for index in firstAvailable
        {
            reference.samples[index] = reference.samples[firstAvailable]
        }

        for index in firstAvailable + 1 until count
        {
            if not reference.available[index]
            {
                reference.samples[index] = reference.samples[index - 1]
            }
        }
    }

    // Smooths the reference samples when the prediction direction calls for it, clause 8.4.4.2.3.
    mtd filterReference(reference: *IntraReference, size, log2Size, component, mode, bitDepth: u32)
    {
        let sps = unwrap .activeSps
        if (component != 0 and sps.chromaFormatIdc != 3) or
           size == 4 or
           mode == IntraDc or
           sps.intraSmoothingDisabled
        {
            return
        }

        let distance = Math.min(Math.abs(cast(s32, mode) - 26), Math.abs(cast(s32, mode) - 10))
        if distance <= cast(s32, IntraSmoothingThreshold[log2Size - 2])
        {
            return
        }

        let total = size * 2

        // A large flat block is interpolated between its corners instead of smoothed, which is
        // what keeps a gradient from banding, clause 8-37.
        if component == 0 and sps.strongIntraSmoothing and size == 32
        {
            let limit    = 1_s32 << (bitDepth - 5)
            let corner   = cast(s32, reference.corner())
            let flatTop  = Math.abs(corner + cast(s32, reference.top(total - 1)) - 2 * cast(s32, reference.top(size - 1))) < limit
            let flatLeft = Math.abs(corner + cast(s32, reference.left(total - 1)) - 2 * cast(s32, reference.left(size - 1))) < limit
            if flatTop and flatLeft
            {
                smoothStrongReference(reference, cast(u16, corner), reference.top(63), reference.left(63), bitDepth)

                return
            }
        }

        // The left edge is stored in reverse order and the top edge in forward
        // order, but the three-tap kernel is symmetric on the whole sequence.
        let filtered = cast([*] u16, ref .residual[IntraScratchOffset])
        filtered[0] = reference.samples[0]
        var index    = 1_u32
        let end      = reference.count - 1
        let rounding = Simd.splat(2_u16)
        while bitDepth <= 12 and index + 8 <= end
        {
            let previous = Simd.load(ref reference.samples[index - 1])
            let current  = Simd.load(ref reference.samples[index])
            let next     = Simd.load(ref reference.samples[index + 1])
            Simd.store(filtered + index, (previous + current + current + next + rounding) >> 2)
            index += 8
        }

        while index < end
        {
            let value = cast(u32, reference.samples[index - 1]) + 2 * cast(u32, reference.samples[index]) + cast(u32, reference.samples[index + 1]) + 2
            filtered[index] = cast(u16, (value >> 2))
            index += 1
        }

        filtered[end] = reference.samples[end]
        Memory.copy(ref reference.samples, filtered, cast(u64, reference.count) * #sizeof(u16))
    }

    // Predicts a flat block, clause 8.4.4.2.5.
    mtd predictDc(reference: *const IntraReference, size, log2Size, component: u32, bitDepth = 10_u32)
    {
        // The left samples run in reverse order, but their sum is unchanged.
        // Eight 10-bit top/left pairs accumulated over a 32-wide block sum
        // to at most 65472, which fits in unsigned 16-bit lanes.
        var total = 0_u32
        if bitDepth > 10
        {
            for index in size
            {
                total += cast(u32, reference.top(index)) + cast(u32, reference.left(index))
            }
        }
        else
        {
            var sums = Simd.splat(0_u16)
            if size == 4
            {
                let top  = cast #bit(Simd.U16x8, Simd.splat(cast([*] const u64, ref reference.samples[2 * size + 1])[0]))
                let left = cast #bit(Simd.U16x8, Simd.splat(cast([*] const u64, ref reference.samples[size])[0]))
                sums = top + left
            }
            else
            {
                var index = 0_u32
                while index < size
                {
                    sums  += Simd.load(ref reference.samples[2 * size + 1 + index]) + Simd.load(ref reference.samples[size + index])
                    index += 8
                }
            }

            total = cast(u32, Simd.sum(sums))
            if size == 4
            {
                total >>= 1
            }
        }

        let sum = size + total
        let dc  = sum >> (log2Size + 1)

        let values = Simd.splat(cast(u16, dc))
        var index  = 0_u32
        while index < size * size
        {
            Simd.store(ref .predSamples[index], values)
            index += 8
        }

        // The edges of a small luma block are blended with their neighbours, which is what keeps
        // a flat prediction from showing its own boundary.
        if component != 0 or size >= 32
        {
            return
        }

        .predSamples[0] = cast(u16, ((cast(u32, reference.left(0)) + 2 * dc + cast(u32, reference.top(0)) + 2) >> 2))
        var x = 1_u32
        if size == 16 and bitDepth <= 12
        {
            let bias = Simd.splat(cast(u16, (3 * dc + 2)))
            let top  = Simd.load(ref reference.samples[2 * size + 2])
            Simd.store(ref .predSamples[1], (top + bias) >> 2)
            x = 9
        }

        while x < size
        {
            .predSamples[x] = cast(u16, ((cast(u32, reference.top(x)) + 3 * dc + 2) >> 2))
            x += 1
        }

        for y in 1 until size
        {
            .predSamples[y * size] = cast(u16, ((cast(u32, reference.left(y)) + 3 * dc + 2) >> 2))
        }
    }

    // Predicts a directional block, clause 8.4.4.2.6.
    mtd predictAngular(reference: *const IntraReference, size, component, mode, bitDepth: u32)
    {
        let angle    = cast(s32, IntraPredAngle[mode])
        let vertical = mode >= 18
        let maximum  = cast(s32, ((1_u32 << bitDepth) - 1))

        // The main reference runs along the direction the prediction comes from, and is extended
        // backwards through the other edge when the angle is negative.
        // Residual samples are consumed before the next prediction and are
        // reconstructed again afterwards. Reuse their storage for this reference
        // rather than clearing a fresh 160-sample temporary for every block.
        let main   = cast([*] u16, ref .residual[IntraScratchOffset])
        let origin = 64_u32     // Index of ref[0] inside the array, leaving room for ref[-32..-1].

        prepareAngularMain(reference, ref main[origin], size, vertical, angle >= 0)

        if angle < 0
        {
            let limit = (cast(s32, size) * angle) >> 5
            if limit < -1
            {
                let inverse = cast(s32, IntraInvAngle[mode])
                var index   = -1_s32
                while index >= limit
                {
                    let position = -1 + ((index * inverse + 128) >> 8)
                    var value: u16
                    if position < 0
                    {
                        value = reference.corner()
                    }
                    else
                    {
                        value = vertical ? reference.left(cast(u32, position)) : reference.top(cast(u32, position))
                    }

                    main[cast(u32, (cast(s32, origin) + index))] = value
                    index -= 1
                }
            }
        }

        if bitDepth > 12 and angle != 0
        {
            predictDeepAngular(ref main[origin], ref .predSamples[0], size, angle, vertical)
        }
        else if bitDepth > 10 and angle != 0
        {
            .predictAngular12(ref main[origin], size, angle, vertical)
        }
        else if vertical
        {
            predictAngularVertical(ref main[origin], ref .predSamples[0], size, angle)
        }
        else if angle == 0
        {
            predictAngularHorizontalZero(ref main[origin], ref .predSamples[0], size)
        }
        else if size == 4
        {
            predictAngularHorizontal4(ref main[origin], ref .predSamples[0], angle)
        }
        else
        {
            predictAngularHorizontalPacked(ref main[origin], ref .predSamples[0], size, angle)
        }

        // The edge next to the reference the prediction did not read is blended with it, which is
        // what keeps a purely horizontal or vertical prediction from showing a step.
        // An exact block that predicts its residual along the same direction keeps the step.
        if component != 0 or size >= 32 or (.isExactUnit and .activeSps!.implicitRdpcm)
        {
            return
        }

        if bitDepth > 12
        {
            blendDeepEdge(reference, ref .predSamples[0], size, mode, maximum)
        }
        else if mode == IntraAngular26
        {
            blendAngularLeftEdge(reference, ref .predSamples[0], size, maximum)
        }
        else if mode == IntraAngular10
        {
            blendAngularTopEdge(reference, ref .predSamples[0], size, maximum)
        }
    }
}

// The high half of (end - start) * 4 times (blend << 10) is the
// difference weighted by blend / 16 and rounded down. Then round its
// division by two. The four-times difference fits a signed 16-bit lane.
#[Swag.Inline]
private func angularSamples12(source: [*] const u16, blend: s32)->Simd.U16x8
{
    let samples = Simd.load(source)
    if not blend
    {
        return samples
    }

    let start  = cast #bit(Simd.S16x8, samples)
    let end    = cast #bit(Simd.S16x8, Simd.load(source + 1))
    let weight = Simd.splat(cast(s16, (blend << 10)))
    let half   = Simd.mulHigh((end - start) << 2, weight)
    return cast #bit(Simd.U16x8, (start + ((half + Simd.splat(1_s16)) >> 1)))
}

#[Swag.Inline]
private func angularColumn12(main: [*] const u16, position: u32, angle: s32)->Simd.U16x8
{
    let step = cast(s32, (position + 1)) * angle
    return angularSamples12(main + cast(s64, ((step >> 5) + 1)), step & 31)
}
