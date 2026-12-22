//! Format: AV1 inter prediction.
//! Role: Interpolates blocks out of the reference frames, at their own scale or resampled.
//
#global namespace Av1
#global internal

using Core, Core.Math

// Numbered as in the format.
enum Interpolation: u8
{
    Regular
    Smooth
    Sharp
    Bilinear
}

// One plane of a reference frame. Samples outside of it repeat its nearest edge sample.
struct ReferencePlane
{
    samples:    maybe [*] const u8     // Native samples, whose strides count samples.
    stride:     u32
    lastColumn: s32
    lastRow:    s32
}

// The size of a reference over the one of the frame, in units of 1 / 16384.
struct ReferenceScale
{
    x: s32
    y: s32
}

// Where a block starts in a reference and the distance between two of its samples, in units of 1 / 1024
// of a sample.
struct ReferencePosition
{
    x:     s32
    y:     s32
    stepX: s32
    stepY: s32
}

const MaxBlock = 128_u32

// A block spans at most twice its rows in the reference.
struct InterScratch
{
    rows: [MaxBlock * (2 * MaxBlock + 16)] s16     // Horizontal results the vertical filter reads.
}

// Scales a reference to the frame, both in luma samples. The reference width is the upscaled one.
//
// Returns zeros for a reference larger than twice the frame or smaller than its sixteenth, which the
// format forbids and no prediction accepts.
func referenceScale(referenceWidth, referenceHeight, width, height: u32)->ReferenceScale
{
    if 2 * width < referenceWidth or
       2 * height < referenceHeight or
       width > 16 * referenceWidth or
       height > 16 * referenceHeight
    {
        return {0, 0}
    }

    return {cast(s32, ((cast(u64, referenceWidth) << 14) + width / 2) / width), cast(s32, ((cast(u64, referenceHeight) << 14) + height / 2) / height)}
}

// Places the block at `column` and `row` of a plane in a reference, moved by a vector in eighths of a
// luma sample.
func referencePosition(scale: ReferenceScale, column, row: u32, vectorRow, vectorColumn: s32, subsamplingX, subsamplingY: u32)->ReferencePosition
{
    #[Swag.Inline]
    func start(at: u32, vector: s32, subsampling: u32, scale: s32)->s32
    {
        let center = (cast(s64, at) << 4) + ((2 * vector) >> cast(u8, subsampling)) + 8
        return cast(s32, roundShiftSymmetric(center * scale - (8_s64 << 14), 8)) + 32
    }

    return {x: start(column, vectorColumn, subsamplingX, scale.x), y: start(row, vectorRow, subsamplingY, scale.y),
            stepX: (scale.x + 8) >> 4, stepY: (scale.y + 8) >> 4}
}

// Bits both passes drop: the first one, then the second one for samples and for a compound part.
#[Swag.Inline]
private func firstRound(bitDepth: u32)->u32 => bitDepth == 12 ? 5 : 3

// Compound parts of deep samples exceed 15 bits, so they are stored below their value by this much.
#[Swag.Inline]
private func compoundBias!{T}()->s32 => T == u8 ? 0 : 8192

// The bits of precision a compound part has over samples.
#[Swag.Inline]
private func compoundExtra(bitDepth: u32)->u32 => bitDepth == 12 ? 2 : 4

private func subpixelKernel(filter: Interpolation, side: u32, position: s32)->[*] const s16
{
    var index = cast(u32, filter)
    if side <= 4 and filter != .Bilinear
    {
        index = filter == .Smooth ? 5 : 4
    }

    return cast([*] const s16, SubpixelKernels.buffer) + index * 128 + cast(u32, (position >> 6) & 15) * 8
}

private func interpolate!{T, Compound: bool, D}(destination: [*] D, stride: u32, reference: *const ReferencePlane, position: ReferencePosition, width, height: u32, horizontal, vertical: Interpolation, bitDepth: u32, scratch: *InterScratch)
{
    let maximum   = maximumSample!{T}(bitDepth)
    let first     = firstRound(bitDepth)
    let second    = Compound ? 7_u32 : 14 - first
    let samples   = cast([*] const T, unwrap reference.samples)
    let fractionY = position.y & 1023
    let rows      = cast(u32, (fractionY + cast(s32, height - 1) * position.stepY) >> 10) + 8
    for row in rows
    {
        let line   = samples + cast(u64, clamp((position.y >> 10) + cast(s32, row) - 3, 0, reference.lastRow)) * reference.stride
        let output = scratch.rows.buffer + row * MaxBlock
        var at     = position.x
        for column in width
        {
            let kernel = subpixelKernel(horizontal, width, at)
            var sum    = 0_s32
            for tap in 8_s32
            {
                sum += line[clamp((at >> 10) + tap - 3, 0, reference.lastColumn)] * cast(s32, kernel[tap])
            }

            output[column] = cast(s16, roundShift(sum, first))
            at += position.stepX
        }
    }

    var at = fractionY
    for row in height
    {
        let kernel = subpixelKernel(vertical, height, at)
        let input  = scratch.rows.buffer + cast(u32, at >> 10) * MaxBlock
        let output = destination + cast(u64, row) * stride
        for column in width
        {
            var sum = 0_s32
            for tap in 8_u32
            {
                sum += cast(s32, input[tap * MaxBlock + column]) * kernel[tap]
            }

            let value = roundShift(sum, second)
            output[column] = Compound ? cast(D, value - compoundBias!{T}()) : cast(D, clamp(value, 0, maximum))
        }

        at += position.stepY
    }
}

// Predicts a block of 2 to 128 samples a side from one reference.
//
// For an intra block copy, `reference` is the plane being decoded, extended to its whole coding units,
// and both filters are `Bilinear`.
func predictBlock!{T}(destination: [*] T, stride: u32, reference: *const ReferencePlane, position: ReferencePosition, width, height: u32, horizontal, vertical: Interpolation, bitDepth: u32, scratch: *InterScratch)
{
    interpolate!{T, false, T}(destination, stride, reference, position, width, height, horizontal, vertical, bitDepth, scratch)
}

// Predicts one part of a compound block, `width` values a row, for the functions that blend two of them.
func predictPart!{T}(part: [*] s16, reference: *const ReferencePlane, position: ReferencePosition, width, height: u32, horizontal, vertical: Interpolation, bitDepth: u32, scratch: *InterScratch)
{
    interpolate!{T, true, s16}(part, width, reference, position, width, height, horizontal, vertical, bitDepth, scratch)
}

private func warp!{T, Compound: bool, D}(destination: [*] D, stride: u32, reference: *const ReferencePlane, model: *const WarpModel, column, row, width, height, subsamplingX, subsamplingY, bitDepth: u32)
{
    let maximum = maximumSample!{T}(bitDepth)
    let first   = firstRound(bitDepth)
    let second  = Compound ? 7_u32 : 14 - first
    let samples = cast([*] const T, unwrap reference.samples)
    for blockRow in height / 8
    {
        for blockColumn in width / 8
        {
            // The model moves the center of each block of eight samples a side, in luma samples.
            let sourceX = cast(s64, (column + blockColumn * 8 + 4) << subsamplingX)
            let sourceY = cast(s64, (row + blockRow * 8 + 4) << subsamplingY)
            let targetX = (model.values[2] * sourceX + model.values[3] * sourceY + model.values[0]) >> cast(u8, subsamplingX)
            let targetY = (model.values[4] * sourceX + model.values[5] * sourceY + model.values[1]) >> cast(u8, subsamplingY)
            let centerX = cast(s32, targetX >> 16)
            let centerY = cast(s32, targetY >> 16)
            let startX  = cast(s32, targetX & 0xFFFF)
            let startY  = cast(s32, targetY & 0xFFFF)

            var rows: [15, 8] s32
            for y in 15_s32
            {
                let line = samples + cast(u64, clamp(centerY + y - 7, 0, reference.lastRow)) * reference.stride
                for x in 8_s32
                {
                    let shift  = startX + model.alpha * (x - 4) + model.beta * (y - 7)
                    let kernel = cast([*] const s8, WarpKernels.buffer) + cast(u32, ((shift + 512) >> 10) + 64) * 8
                    var sum    = 0_s32
                    for tap in 8_s32
                    {
                        sum += line[clamp(centerX + x - 7 + tap, 0, reference.lastColumn)] * cast(s32, kernel[tap])
                    }

                    rows[y, x] = roundShift(sum, first)
                }
            }

            for y in 8_s32
            {
                let output = destination + (cast(u64, blockRow) * 8 + y) * stride + blockColumn * 8
                for x in 8_s32
                {
                    let shift  = startY + model.gamma * (x - 4) + model.delta * (y - 4)
                    let kernel = cast([*] const s8, WarpKernels.buffer) + cast(u32, ((shift + 512) >> 10) + 64) * 8
                    var sum    = 0_s32
                    for tap in 8_s32
                    {
                        sum += rows[y + tap, x] * kernel[tap]
                    }

                    let value = roundShift(sum, second)
                    output[x] = Compound ? cast(D, value - compoundBias!{T}()) : cast(D, clamp(value, 0, maximum))
                }
            }
        }
    }
}

// Predicts a block of 8 to 128 samples a side through a warp model, which must be `valid`.
//
// `column` and `row` place the block in the plane.
func warpBlock!{T}(destination: [*] T, stride: u32, reference: *const ReferencePlane, model: *const WarpModel, column, row, width, height, subsamplingX, subsamplingY, bitDepth: u32)
{
    warp!{T, false, T}(destination, stride, reference, model, column, row, width, height, subsamplingX, subsamplingY, bitDepth)
}

// Predicts one part of a compound block through a warp model, like [[predictPart]].
func warpPart!{T}(part: [*] s16, reference: *const ReferencePlane, model: *const WarpModel, column, row, width, height, subsamplingX, subsamplingY, bitDepth: u32)
{
    warp!{T, true, s16}(part, width, reference, model, column, row, width, height, subsamplingX, subsamplingY, bitDepth)
}
