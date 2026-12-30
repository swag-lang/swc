//! Format: MPEG-4 Part 2 (Simple and Advanced Simple Profile) decoder component.
//! Supported: Rectangular 8-bit 4:2:0 video object layers: I, P, B and GMC planes, half- and quarter-sample motion, four motion vectors a macroblock, unrestricted vectors, interlaced pictures, intra AC/DC prediction, data partitioning with reversible codes, and both the H.263 and MPEG quantisers.
//! Not supported: Static sprites, sprite brightness, scalability, reduced resolution, new prediction, complexity estimation, and arbitrary object shapes.
//! Role: This file owns motion vectors: decoding them, predicting them, and compensating with them.
//
#global namespace Mpeg4
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Errors

// One motion vector, in half samples or, in a layer that says so, in quarter samples.
struct Vector
{
    x: s32
    y: s32
}

// How the motion of one macroblock is stated.
enum MotionShape: u8
{
    One        // One vector for the macroblock.
    Four       // One for each luminance block.
    Fields     // One for each field.
    Global     // The motion the plane states for the whole picture.
}

// The motion of one macroblock from one reference.
struct Motion
{
    vectors: [4] Vector     // What the neighbours predict from, whatever the shape.
    fields:  [2] Vector     // The vectors of the two fields, counting lines of a field.
    selects: [2] u8         // The reference field each field is taken from.
    shape:   MotionShape
}

impl Motion
{
    // One vector for the whole macroblock.
    func uniform(vector: Vector)->Motion
    {
        var result: #returntype
        for index in 4_u64
        {
            result.vectors[index] = vector
        }

        return result
    }

    // The two vectors of field motion, clause 7.6.5. The neighbours predict from their mean, in
    // lines of the frame.
    func ofFields(fields: [2] Vector, selects: [2] u8)->Motion
    {
        let x = fields[0].x + fields[1].x
        var result: #returntype = Motion.uniform(Vector{(x >> 1) | (x & 1), fields[0].y + fields[1].y})
        result.fields  = fields
        result.selects = selects
        result.shape   = .Fields
        return result
    }
}

// One plane of a reference, or one field of it with the stride of two lines.
struct Reference
{
    #[Swag.View]
    samples: [..] const u8
    origin:  u64     // The first sample of the picture inside the padded plane.
    stride:  u64
    width:   u32
    height:  u32
    rows:    u32 = FramePadding     // Lines of padding above and below.
}

impl Reference
{
    // The same plane reduced to one of its two fields.
    mtd const field(bottom: u8)->Reference
        where result from .samples
    {
        return Reference{samples: .samples, origin: .origin + (bottom ? .stride : 0), stride: .stride * 2, width: .width, height: .height / 2, rows: .rows / 2}
    }

    // Where a block of `width` by `height` samples starts in the plane.
    //
    // A vector may point outside the picture. The position is clamped to where the replicated
    // edge still supplies a whole block and the extra sample interpolation needs. A clamped
    // block lies wholly in the padding, where every position repeats the edge, so the bound may
    // depend on the block size without changing a sample.
    #[Swag.Inline]
    mtd const locateOffset(x, y: s32, width, height: s32)->u64
    {
        let atX = Math.clamp(x, -cast(s32, FramePadding), cast(s32, .width + FramePadding) - width - 2)
        let atY = Math.clamp(y, -cast(s32, .rows), cast(s32, .height + .rows) - height - 2)
        return cast(u64, cast(s64, .origin) + cast(s64, atY) * cast(s64, .stride) + cast(s64, atX))
    }
}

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

// A predicted vector moved by a coded difference.
func addVectors(predicted, delta: Vector, fcode: u32)->Vector
{
    return {wrapVector(predicted.x + delta.x, fcode), wrapVector(predicted.y + delta.y, fcode)}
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
        return singleChromaVector(first)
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

// The chrominance vector of a macroblock that has one vector, in half samples.
#[Swag.Inline]
func singleChromaVector(vector: Vector)->Vector => {reduceSingleChroma(vector.x), reduceSingleChroma(vector.y)}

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
func loadPixels(source: [..] const u8, at: u64)->Math.Simd.U8x16
{
    return cast #bit(Math.Simd.U8x16, Math.Simd.splat(Slice.loadAt!{u64}(source, at)))
}

#[Swag.Inline]
func storeLow8(destination: [..] u8, at: u64, pixels: Math.Simd.U8x16)
{
    Slice.storeAt(destination, at, cast #bit(Math.Simd.U64x2, pixels)[0])
}

// Stores the low eight pixels on one line and the high eight on the next.
#[Swag.Inline]
func storePixelPair(destination: [..] u8, at, stride: u64, pixels: Math.Simd.U8x16)
{
    let lines = cast #bit(Math.Simd.U64x2, pixels)
    Slice.storeAt(destination, at, lines[0])
    Slice.storeAt(destination, at + stride, lines[1])
}

#[Swag.Inline]
private func interpolatePair(a, b, control: Math.Simd.U8x16)->Math.Simd.U8x16
{
    // The hardware rounds up. Rounding control, one in every lane, removes that increment from
    // odd sums.
    return Math.Simd.average(a, b) - ((a ^ b) & control)
}

// Adds each sample of `a` to the one of `b`, for the low or the high eight.
#[Swag.Inline]
private func addPixels!{High: bool}(a, b: Math.Simd.U8x16)->Math.Simd.S16x8
{
    #static if High
    {
        return Math.Simd.mulAddPairs(Math.Simd.interleaveHigh(a, b), Math.Simd.splat(1_s8))
    }
    else
    {
        return Math.Simd.mulAddPairs(Math.Simd.interleaveLow(a, b), Math.Simd.splat(1_s8))
    }
}

// The chrominance vector of a macroblock, clause 7.6.5. Quarter-sample vectors are halved first,
// towards zero, so the same rounding serves both. `habit` is how the encoder halved the vector
// of a macroblock that has one.
func chromaVectorOf(motion: *const Motion, quarterSample: bool, habit: QuarterChroma)->Vector
{
    if not quarterSample
    {
        return chromaVector(motion.vectors)
    }

    if habit != .Standard and motion.shape == .One
    {
        let vector = motion.vectors[0]
        return {reduceSingleChroma(halveQuarter(vector.x, habit)), reduceSingleChroma(halveQuarter(vector.y, habit))}
    }

    var halves: [4] Vector
    for index in 4_u64
    {
        halves[index] = {motion.vectors[index].x / 2, motion.vectors[index].y / 2}
    }

    return chromaVector(halves)
}

// The chrominance vector of one field. The lines of a quarter-sample field vector are halved
// towards the top of the picture rather than towards zero. With `plainLines` the encoder dropped
// the last bit of the lines of a half-sample vector instead of rounding it.
func chromaFieldVector(vector: Vector, quarterSample, plainLines: bool)->Vector
{
    if plainLines and not quarterSample
    {
        return {reduceSingleChroma(vector.x), vector.y >> 1}
    }

    let halved = quarterSample ? Vector{vector.x / 2, vector.y >> 1} : vector
    return {reduceSingleChroma(halved.x), reduceSingleChroma(halved.y)}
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
func writeLine!{Size: u64, Blend: bool}(destination: [..] u8, at: u64, pixels: Math.Simd.U8x16)
{
    #static if Size == 16
    {
        #static if Blend
        {
            Slice.storeAt(destination, at, Math.Simd.average(Slice.loadAt!{Math.Simd.U8x16}(destination, at), pixels))
        }
        else
        {
            Slice.storeAt(destination, at, pixels)
        }
    }
    else
    {
        #static if Blend
        {
            let blended = Math.Simd.average(loadPixels(destination, at), pixels)
            storeLow8(destination, at, blended)
        }
        else
        {
            storeLow8(destination, at, pixels)
        }
    }
}

// Predicts one block of `Size` by `Rows` samples, 16 or 8 wide, from a reference plane,
// interpolating where the vector points between samples, clause 7.6.2. The block is written
// outright, or with `Blend` averaged into the first prediction the destination already holds.
//
// Rounding control shifts every average by half a level, which is what keeps a long chain of
// predicted pictures from drifting.
func compensate!{Size: u64, Rows: u64, Blend: bool}(destination: [..] u8, destinationStride: u64, reference: *const Reference, x, y: s32, vector: Vector, rounding: u32)
{
    let halfX        = (vector.x & 1) != 0
    let halfY        = (vector.y & 1) != 0
    let sourceStride = reference.stride
    let source       = reference.samples
    let first        = reference.locateOffset(x + (vector.x >> 1), y + (vector.y >> 1), Size, Rows)

    if not halfX and not halfY
    {
        for row in Rows
        {
            #static if Size == 16
            {
                writeLine!{Size, Blend}(destination, row * destinationStride, Slice.loadAt!{Math.Simd.U8x16}(source, first + row * sourceStride))
            }
            else
            {
                writeLine!{Size, Blend}(destination, row * destinationStride, loadPixels(source, first + row * sourceStride))
            }
        }

        return
    }

    if halfX != halfY
    {
        let step    = halfX ? 1_u64 : sourceStride
        let control = Math.Simd.splat(cast(u8, rounding))
        for row in Rows
        {
            let line = first + row * sourceStride
            #static if Size == 16
            {
                let pixels = interpolatePair(Slice.loadAt!{Math.Simd.U8x16}(source, line), Slice.loadAt!{Math.Simd.U8x16}(source, line + step), control)
                writeLine!{Size, Blend}(destination, row * destinationStride, pixels)
            }
            else
            {
                let pixels = interpolatePair(loadPixels(source, line), loadPixels(source, line + step), control)
                writeLine!{Size, Blend}(destination, row * destinationStride, pixels)
            }
        }

        return
    }

    // Each line is summed across once and serves the row above it and the row below.
    let bias = Math.Simd.splat(cast(s16, 2 - rounding))
    #static if Size == 16
    {
        let top       = Slice.loadAt!{Math.Simd.U8x16}(source, first)
        let topNext   = Slice.loadAt!{Math.Simd.U8x16}(source, first + 1)
        var aboveLow  = addPixels!{false}(top, topNext)
        var aboveHigh = addPixels!{true}(top, topNext)
        for row in Rows
        {
            let line      = first + (row + 1) * sourceStride
            let pixels    = Slice.loadAt!{Math.Simd.U8x16}(source, line)
            let next      = Slice.loadAt!{Math.Simd.U8x16}(source, line + 1)
            let belowLow  = addPixels!{false}(pixels, next)
            let belowHigh = addPixels!{true}(pixels, next)
            writeLine!{Size, Blend}(destination, row * destinationStride, Math.Simd.packUnsigned((aboveLow + belowLow + bias) >> 2, (aboveHigh + belowHigh + bias) >> 2))
            aboveLow  = belowLow
            aboveHigh = belowHigh
        }
    }
    else
    {
        var above = addPixels!{false}(loadPixels(source, first), loadPixels(source, first + 1))
        for row in Rows
        {
            let line    = first + (row + 1) * sourceStride
            let below   = addPixels!{false}(loadPixels(source, line), loadPixels(source, line + 1))
            let samples = (above + below + bias) >> 2
            writeLine!{Size, Blend}(destination, row * destinationStride, Math.Simd.packUnsigned(samples, samples))
            above = below
        }
    }
}

// Filters `lines` rows of `Size` samples between their neighbours with the eight taps of clause
// 7.6.2.2. `Step` is the distance between two taps: one sample across, one row of the working
// block down. The caller has mirrored the block at both ends, three samples each way.
#[Swag.Inline]
private func filterQuarter!{Size: u64, Step: u64}(destination: [..] u8, source: [..] const u8, origin: u64, lines, rounding: u32)
{
    let bias = Math.Simd.splat(cast(s16, 16 - rounding))
    for row in cast(u64, lines)
    {
        let at   = row * QuarterStride
        let line = origin + at
        #static if Size == 16
        {
            let low  = quarterSamples!{Step, false}(source, line)
            let high = quarterSamples!{Step, true}(source, line)
            Slice.storeAt(destination, at, Math.Simd.packUnsigned((low + bias) >> 5, (high + bias) >> 5))
        }
        else
        {
            let samples = (quarterSamples!{Step, false}(source, line) + bias) >> 5
            Slice.storeAt(destination, at, Math.Simd.packUnsigned(samples, samples))
        }
    }
}

// Applies the eight taps to the low or the high eight samples of a line, before rounding. The taps
// mirror around the half sample, so the same pair of weights serves each side of it.
#[Swag.Inline]
private func quarterSamples!{Step: u64, High: bool}(source: [..] const u8, line: u64)->Math.Simd.S16x8
{
    const Near: Math.Simd.S8x16 = [20, -6, 20, -6, 20, -6, 20, -6, 20, -6, 20, -6, 20, -6, 20, -6]
    const Far:  Math.Simd.S8x16 = [3, -1, 3, -1, 3, -1, 3, -1, 3, -1, 3, -1, 3, -1, 3, -1]
    return quarterPair!{High}(source, line, line - Step, Near) +
           quarterPair!{High}(source, line + Step, line + 2 * Step, Near) +
           quarterPair!{High}(source, line - 2 * Step, line - 3 * Step, Far) +
           quarterPair!{High}(source, line + 3 * Step, line + 4 * Step, Far)
}

#[Swag.Inline]
private func quarterPair!{High: bool}(source: [..] const u8, first, second: u64, weights: Math.Simd.S8x16)->Math.Simd.S16x8
{
    let a = Slice.loadAt!{Math.Simd.U8x16}(source, first)
    let b = Slice.loadAt!{Math.Simd.U8x16}(source, second)
    #static if High
    {
        return Math.Simd.mulAddPairs(Math.Simd.interleaveHigh(a, b), weights)
    }
    else
    {
        return Math.Simd.mulAddPairs(Math.Simd.interleaveLow(a, b), weights)
    }
}

// Averages a second set of rows into the first.
#[Swag.Inline]
private func averageRows(rows: [..] u8, others: [..] const u8, lines, rounding: u32)
{
    let control = Math.Simd.splat(cast(u8, rounding))
    for row in cast(u64, lines)
    {
        let at = row * QuarterStride
        let a  = Slice.loadAt!{Math.Simd.U8x16}(rows, at)
        let b  = Slice.loadAt!{Math.Simd.U8x16}(others, at)
        Slice.storeAt(rows, at, interpolatePair(a, b, control))
    }
}

// The rows of a working block of `compensateQuarter` stand this far apart: a block, its extra
// column, and the mirrored samples at both ends.
private const QuarterStride = 32_u64

// Predicts one block of `Size` by `Rows` samples from a reference plane at a quarter-sample
// position, clause 7.6.2.2.
//
// The half samples come from an eight-tap filter that never reads outside the block and its one
// extra row and column: past them it reads the block back in reverse. A quarter sample is the
// mean of the half sample and the whole sample beside it. The rows are resolved first, and the
// columns are filtered from the result.
func compensateQuarter!{Size: u64, Rows: u64, Blend: bool}(destination: [..] u8, destinationStride: u64, reference: *const Reference, x, y: s32, vector: Vector, rounding: u32)
{
    let quarterX = vector.x & 3
    let quarterY = vector.y & 3
    if not quarterX and not quarterY
    {
        compensate!{Size, Rows, Blend}(destination, destinationStride, reference, x, y, Vector{vector.x >> 1, vector.y >> 1}, rounding)
        return
    }

    // The block sits three rows and three columns into its working copy.
    const Origin = 3 * QuarterStride + 3
    var whole: [(Rows + 8) * QuarterStride] u8
    let source = reference.samples
    let first  = reference.locateOffset(x + (vector.x >> 2), y + (vector.y >> 2), Size, Rows)

    // Only the filter down reads the extra row, and only the one across the extra column.
    let lines = cast(u32, Rows) + (quarterY ? 1_u32 : 0_u32)
    for row in cast(u64, lines)
    {
        let from = first + row * reference.stride
        let into = Origin + row * QuarterStride
        Slice.storeAt(whole, into, Slice.loadAt!{Math.Simd.U8x16}(source, from))
        if quarterX
        {
            // Four samples read backwards from each end. The fourth lies past what the filter reads.
            whole[into + Size] = source[from + Size]
            Slice.storeAt(whole, into - 4, Swag.byteSwap(Slice.loadAt!{u32}(source, from)))
            Slice.storeAt(whole, into + Size + 1, Swag.byteSwap(Slice.loadAt!{u32}(source, from + Size - 3)))
        }
    }

    var across: [(Rows + 8) * QuarterStride] u8
    var rows = whole[until]
    if quarterX
    {
        rows = across[until]
        filterQuarter!{Size, 1}(rows[Origin until], whole, Origin, lines, rounding)
        if quarterX & 1
        {
            averageRows(rows[Origin until], whole[Origin + (quarterX >> 1) until], lines, rounding)
        }
    }

    var start = Origin
    var down: [Rows * QuarterStride] u8
    if quarterY
    {
        for index in 3_u64
        {
            let top    = Slice.loadAt!{Math.Simd.U8x16}(rows, Origin + index * QuarterStride)
            let bottom = Slice.loadAt!{Math.Simd.U8x16}(rows, Origin + (Rows - index) * QuarterStride)
            Slice.storeAt(rows, Origin - (index + 1) * QuarterStride, top)
            Slice.storeAt(rows, Origin + (Rows + 1 + index) * QuarterStride, bottom)
        }

        filterQuarter!{Size, QuarterStride}(down, rows, Origin, Rows, rounding)
        if quarterY & 1
        {
            averageRows(down, rows[Origin + cast(u64, quarterY >> 1) * QuarterStride until], Rows, rounding)
        }

        rows  = down[until]
        start = 0
    }

    for row in Rows
    {
        let pixels = Slice.loadAt!{Math.Simd.U8x16}(rows, start + row * QuarterStride)
        writeLine!{Size, Blend}(destination, row * destinationStride, pixels)
    }
}

// Predicts one block in the units of the plane, and as a first or a second prediction.
#[Swag.Inline]
func fetch!{Size: u64, Rows: u64}(destination: [..] u8, destinationStride: u64, reference: *const Reference, x, y: s32, vector: Vector, rounding: u32, quarterSample, average: bool)
{
    if quarterSample
    {
        if average
        {
            compensateQuarter!{Size, Rows, true}(destination, destinationStride, reference, x, y, vector, rounding)
        }
        else
        {
            compensateQuarter!{Size, Rows, false}(destination, destinationStride, reference, x, y, vector, rounding)
        }
    }
    else if average
    {
        compensate!{Size, Rows, true}(destination, destinationStride, reference, x, y, vector, rounding)
    }
    else
    {
        compensate!{Size, Rows, false}(destination, destinationStride, reference, x, y, vector, rounding)
    }
}
