//! Format: MPEG-4 Part 2 (Simple and Advanced Simple Profile) decoder component.
//! Supported: Rectangular 8-bit 4:2:0 video object layers: I, P and B video object planes, half-sample motion, four motion vectors a macroblock, unrestricted vectors, intra AC/DC prediction, and both the H.263 and MPEG quantisers.
//! Not supported: Quarter-sample motion, global motion compensation, interlacing, data partitioning, reversible codes, sprites, and arbitrary object shapes.
//! Role: This file owns motion vectors: decoding them, predicting them, and compensating with them.
//
#global namespace Mpeg4
#global internal

using Core, Core.Errors

// One motion vector, in half samples.
struct Vector
{
    x: s32
    y: s32
}

// The middle of three values, which is what the format predicts a vector with.
func median(a, b, c: s32)->s32 => Math.max(Math.min(a, b), Math.min(Math.max(a, b), c))

// Reads one motion vector difference, clause 7.6.3.
//
// The code names a value on a coarse grid, and a residual of `fcode - 1` bits says where inside
// that step the vector sits. A code of zero carries no residual whatever the step.
func readVectorDelta(reader: *BitReader, fcode: u32, result: *Vector)->bool
{
    let step = 1_s32 << (fcode - 1)
    let bits = fcode - 1

    for component in 2_u32
    {
        let entry = reader.decodePrefixed(MvdPrefixes, MvdTree)
        if entry < 0
        {
            return false
        }

        let coded    = cast(s32, MvdDelta[cast(u64, entry)])
        var residual = 0_s32
        if step != 1 and coded != 0
        {
            residual = cast(s32, reader.read(bits))
        }

        var value = coded
        if step != 1 and coded != 0
        {
            let magnitude = (Math.abs(coded) - 1) * step + residual + 1
            value = coded < 0 ? -magnitude : magnitude
        }

        if not component
        {
            result.x = value
        }
        else
        {
            result.y = value
        }
    }

    return true
}

// Folds a predicted vector back into the range the code allows, clause 7.6.3.
func wrapVector(value: s32, fcode: u32)->s32
{
    let step  = 1_s32 << (fcode - 1)
    let low   = -32 * step
    let high  = 32 * step - 1
    let range = 64 * step

    var result = value
    if result < low
    {
        result += range
    }

    if result > high
    {
        result -= range
    }

    return result
}

// Turns the luminance vectors of one macroblock into the vector its chrominance uses,
// clause 7.6.5.
//
// The sum is divided by twice the number of contributing blocks, and what the division leaves
// over rounds through the table for that count. Vectors that all agree round as one block does,
// whatever their count: every table gives a multiple of its count the entry the one-block table
// gives the multiplier. That is the usual macroblock, and it needs no division.
func chromaVector(vectors: [..] const Vector)->Vector
{
    let count = vectors.count
    let first = vectors[0]
    var same  = true
    for vector in vectors
    {
        same = same and vector.x == first.x and vector.y == first.y
    }

    if same
    {
        return {reduceSingleChroma(first.x), reduceSingleChroma(first.y)}
    }

    var sum: Vector
    for vector in vectors
    {
        sum.x += vector.x
        sum.y += vector.y
    }

    let table: [..] const u8 = count == 4 ? ChromaRoundFourBlocks
                               : (count == 3 ? ChromaRoundThreeBlocks
                                  : (count == 2 ? ChromaRoundTwoBlocks : ChromaRoundOneBlock))
    let span = 4_s32 * cast(s32, count)

    var result: #returntype
    result.x = reduceChroma(sum.x, span, table)
    result.y = reduceChroma(sum.y, span, table)
    return result
}

// One component of the chrominance vector of a single block. The shift floors and the mask keeps
// the residue positive, as `reduceChroma` arranges for a general sum.
#[Swag.Inline]
private func reduceSingleChroma(value: s32)->s32
{
    return 2 * (value >> 2) + cast(s32, ChromaRoundOneBlock[cast(u64, value & 3)])
}

// One component of the chrominance vector: whole chrominance samples, plus the rounded residue.
//
// The residue has to stay positive for a vector pointing up or left, so the division floors
// rather than truncating.
private func reduceChroma(sum, span: s32, table: [..] const u8)->s32
{
    var whole   = sum / span
    var residue = sum % span
    if residue < 0
    {
        whole   -= 1
        residue += span
    }

    return 2 * whole + cast(s32, table[cast(u64, residue)])
}

#[Swag.Inline]
func loadPixels(source: [*] const u8)->Math.Simd.U8x16
{
    return cast #bit(Math.Simd.U8x16, Math.Simd.splat(cast([*] const u64, source)[0]))
}

// Stores the low eight pixels on one line and the high eight on the next.
#[Swag.Inline]
func storePixelPair(destination: [*] u8, stride: u64, pixels: Math.Simd.U8x16)
{
    let lines = cast #bit(Math.Simd.U64x2, pixels)
    cast([*] u64, destination)[0] = lines[0]
    cast([*] u64, (destination + stride))[0] = lines[1]
}

#[Swag.Inline]
private func interpolatePair(a, b: Math.Simd.U8x16, rounding: u32)->Math.Simd.U8x16
{
    let average = Math.Simd.average(a, b)

    // The hardware rounds up. Rounding control removes that increment from odd sums.
    return rounding ? average - ((a ^ b) & Math.Simd.splat(1_u8)) : average
}

// Reports whether the four luminance blocks of a macroblock move together.
//
// They do whenever the macroblock codes one vector, which is most of the time, and one sixteen
// sample prediction then stands for four of eight.
#[Swag.Inline]
func sameVectors(vectors: [4] Vector)->bool
{
    let first = vectors[0]
    for index in 1_u64 until 4_u64
    {
        if vectors[index].x != first.x or vectors[index].y != first.y
        {
            return false
        }
    }

    return true
}

// Writes one line of a prediction. With `Blend` the line is averaged, rounded up, into what the
// destination already holds: the mean of the two references of a bidirectional block, clause
// 7.6.7.
#[Swag.Inline]
private func writeLine!{Size: u64, Blend: bool}(destination: [*] u8, pixels: Math.Simd.U8x16)
{
    #static if Size == 16
    {
        #static if Blend
        {
            Math.Simd.store(destination, Math.Simd.average(Math.Simd.load(destination), pixels))
        }
        else
        {
            Math.Simd.store(destination, pixels)
        }
    }
    else
    {
        #static if Blend
        {
            Math.Simd.storeLow8(destination, Math.Simd.average(loadPixels(destination), pixels))
        }
        else
        {
            Math.Simd.storeLow8(destination, pixels)
        }
    }
}

// Predicts one square block of `Size` samples, 8 or 16, from a reference plane, interpolating
// where the vector points between samples, clause 7.6.2. The block is written outright, or with
// `Blend` averaged into the first prediction the destination already holds.
//
// Rounding control shifts every average by half a level, which is what keeps a long chain of
// predicted pictures from drifting.
func compensate!{Size: u64, Blend: bool}(destination: [*] u8, destinationStride: u64, source: [*] const u8, sourceOrigin, sourceStride: u64, x, y: s32, vector: Vector, rounding, planeWidth, planeHeight: u32)
{
    // A vector may point outside the picture. Clamp to where the replicated edge still
    // supplies a whole block and the extra sample needed for half-sample interpolation. A
    // clamped block lies wholly in the padding, where every position repeats the edge, so the
    // bound may depend on the block size without changing a sample.
    let limit = cast(s32, FramePadding) - cast(s32, Size) - 2
    let fullX = Math.clamp(x + (vector.x >> 1), -cast(s32, FramePadding), cast(s32, planeWidth) + limit)
    let fullY = Math.clamp(y + (vector.y >> 1), -cast(s32, FramePadding), cast(s32, planeHeight) + limit)
    let halfX = (vector.x & 1) != 0
    let halfY = (vector.y & 1) != 0
    let at    = cast(u64, (cast(s64, sourceOrigin) + cast(s64, fullY) * cast(s64, sourceStride) + cast(s64, fullX)))
    let first = source + at

    if not halfX and not halfY
    {
        for row in Size
        {
            #static if Size == 16
            {
                writeLine!{Size, Blend}(destination + row * destinationStride, Math.Simd.load(first + row * sourceStride))
            }
            else
            {
                writeLine!{Size, Blend}(destination + row * destinationStride, loadPixels(first + row * sourceStride))
            }
        }

        return
    }

    if halfX != halfY
    {
        let step = halfX ? 1_u64 : sourceStride
        for row in Size
        {
            let line = first + row * sourceStride
            #static if Size == 16
            {
                let pixels = interpolatePair(Math.Simd.load(line), Math.Simd.load(line + step), rounding)
                writeLine!{Size, Blend}(destination + row * destinationStride, pixels)
            }
            else
            {
                let pixels = interpolatePair(loadPixels(line), loadPixels(line + step), rounding)
                writeLine!{Size, Blend}(destination + row * destinationStride, pixels)
            }
        }

        return
    }

    #static if Size == 16
    {
        // Each line is summed across once and serves the row above it and the row below.
        let bias  = Math.Simd.splatWide(cast(u16, 2 - rounding))
        var above = Math.Simd.widen(Math.Simd.load(first)) + Math.Simd.widen(Math.Simd.load(first + 1))
        for row in Size
        {
            let line    = first + (row + 1) * sourceStride
            let below   = Math.Simd.widen(Math.Simd.load(line)) + Math.Simd.widen(Math.Simd.load(line + 1))
            let samples = cast #bit(Math.Simd.S16x16, ((above + below + bias) >> 2))
            writeLine!{Size, Blend}(destination + row * destinationStride, Math.Simd.packUnsigned(samples))
            above = below
        }
    }
    else
    {
        let bias  = Math.Simd.splat(cast(u16, 2 - rounding))
        var above = Math.Simd.widenLow(loadPixels(first)) + Math.Simd.widenLow(loadPixels(first + 1))
        for row in Size
        {
            let line    = first + (row + 1) * sourceStride
            let below   = Math.Simd.widenLow(loadPixels(line)) + Math.Simd.widenLow(loadPixels(line + 1))
            let samples = cast #bit(Math.Simd.S16x8, ((above + below + bias) >> 2))
            writeLine!{Size, Blend}(destination + row * destinationStride, Math.Simd.packUnsigned(samples, samples))
            above = below
        }
    }
}
