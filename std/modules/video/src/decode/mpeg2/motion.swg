//! Format: MPEG-1 and MPEG-2 video (ISO/IEC 11172-2 and 13818-2) decoder component.
//! Supported: Frame, field, 16 by 8 and dual-prime prediction of frame and field pictures, in half samples, from one or two directions.
//! Not supported: Vectors that point outside the reference picture, which the format forbids.
//! Role: This file owns motion vectors: reading them, predicting them, and compensating with them.
//
#global #[Swag.StrictSafety]
#global namespace Mpeg2
#global internal

using Core, Core.Errors, Core.Math

// One motion vector, in half samples.
struct Vector
{
    x: s32
    y: s32
}

// How the vectors of a macroblock divide it, Tables 6-17 and 6-18.
enum MotionMode: u8
{
    Frame         // One vector over the lines of the whole frame.
    Field         // One vector a field: two in a frame picture, one in a field picture.
    Split         // Two vectors in a field picture, one for each half of the macroblock.
    DualPrime     // One vector and a small difference that reach both parities.
}

// Which lines of a frame a prediction reads or writes: all of them, or those of one field.
private struct Lines
{
    first: u64     // Line zero of the view, which is the parity of a field.
    step:  u64     // One for a frame, two for a field.
}

private const WholeFrame = Lines{0, 1}

#[Swag.Inline]
private func fieldLines(parity: u32)->Lines => {cast(u64, parity), 2}

// Divides by two and rounds halves away from zero, as `//` does in clause 7.6.3.6.
#[Swag.Inline]
private func halveAway(value: s32)->s32 => (value + cast(s32, value > 0)) >> 1

// Averages a line into what the destination holds, rounded up, when `Blend` is set: the mean of
// two references, clause 7.6.7.
#[Swag.Inline]
private func writeLine!{Width: u64, Blend: bool}(target: [..] u8, at: u64, pixels: Simd.U8x16)
{
    #static if Width == 16
    {
        #static if Blend
        {
            Slice.storeAt(target, at, Simd.average(Slice.loadAt!{Simd.U8x16}(target, at), pixels))
        }
        else
        {
            Slice.storeAt(target, at, pixels)
        }
    }
    else
    {
        #static if Blend
        {
            storeLow8(target, at, Simd.average(loadPixels(target, at), pixels))
        }
        else
        {
            storeLow8(target, at, pixels)
        }
    }
}

#[Swag.Inline]
private func loadLine!{Width: u64}(source: [..] const u8, at: u64)->Simd.U8x16
{
    #static if Width == 16
    {
        return Slice.loadAt!{Simd.U8x16}(source, at)
    }
    else
    {
        return loadPixels(source, at)
    }
}

// Eight samples from `at`, repeated in both halves of the vector.
#[Swag.Inline]
func loadPixels(source: [..] const u8, at: u64)->Simd.U8x16 => cast #bit(Simd.U8x16, Simd.splat(Slice.loadAt!{u64}(source, at)))

// Writes the low eight samples of `pixels` from `at`.
#[Swag.Inline]
func storeLow8(target: [..] u8, at: u64, pixels: Simd.U8x16)
{
    Slice.storeAt(target, at, cast #bit(Simd.U64x2, pixels)[0])
}

// Sums two horizontal neighbours of a line into sixteen-bit lanes.
#[Swag.Inline]
private func sumLine!{Width: u64}(source: [..] const u8, at: u64)->Simd.U16x16
{
    return Simd.widen(loadLine!{Width}(source, at)) + Simd.widen(loadLine!{Width}(source, at + 1))
}

// Predicts `rows` lines of `Width` samples, interpolating where the vector falls between samples,
// clause 7.6.4. `isHalfX` and `isHalfY` read one more sample and one more line.
private func interpolate!{Width: u64, Blend: bool}(target: [..] u8, targetStride: u64, source: [..] const u8, sourceStride, rows: u64, isHalfX, isHalfY: bool)
{
    if isHalfX and isHalfY
    {
        // Each line is summed across once and serves the row above it and the row below.
        let bias  = Simd.splatWide(2_u16)
        var above = sumLine!{Width}(source, 0)
        for row in rows
        {
            let below   = sumLine!{Width}(source, (row + 1) * sourceStride)
            let samples = cast #bit(Simd.S16x16, (above + below + bias) >> 2)
            writeLine!{Width, Blend}(target, row * targetStride, Simd.packUnsigned(samples))
            above = below
        }

        return
    }

    if isHalfX or isHalfY
    {
        let step = isHalfX ? 1_u64 : sourceStride
        for row in rows
        {
            let line = row * sourceStride
            writeLine!{Width, Blend}(target, row * targetStride, Simd.average(loadLine!{Width}(source, line), loadLine!{Width}(source, line + step)))
        }

        return
    }

    for row in rows
    {
        writeLine!{Width, Blend}(target, row * targetStride, loadLine!{Width}(source, row * sourceStride))
    }
}

impl SliceDecoder
{
    // Reads the vectors of one direction and moves its predictors, clause 7.6.3.
    mtd readVectors(direction: u64) fail
    {
        let count = .mode == .Split or (.mode == .Field and .isFrame) ? 2_u64 : 1_u64

        // Vectors of a field inside a frame count its lines, while their predictors count those
        // of the frame.
        let halvesY = .isFrame and .mode != .Frame
        for index in count
        {
            if .mode == .Field or .mode == .Split
            {
                .fieldSelects[direction, index] = .reader.read(1)
            }

            var dual: Vector
            let x = try .readComponent(.predictors[index, direction].x, .picture.codes[direction, 0])
            if .mode == .DualPrime
            {
                dual.x = .readDualDifference()
            }

            let before = .predictors[index, direction].y
            let y      = try .readComponent(halvesY ? before >> 1 : before, .picture.codes[direction, 1])
            if .mode == .DualPrime
            {
                dual.y = .readDualDifference()
            }

            .vectors[direction, index]    = {x, y}
            .predictors[index, direction] = {x, halvesY ? y * 2 : y}
            .dualDifference = dual
        }

        if count == 1
        {
            let single = .predictors[0, direction]
            .predictors[1, direction] = single
        }
    }

    // Reads one vector component and folds it into the range its code allows, clause 7.6.3.1.
    #[Swag.Inline]
    private mtd readComponent(predictor: s32, code: u32)->s32 fail
    {
        var delta: s32
        if not .reader.code(MotionDeltas, MotionCodeBits, ref delta)
        {
            fail InvalidFormatError{"MPEG-2 macroblock states an unknown motion code"}
        }

        let bits = code - 1
        if bits and delta
        {
            let residual  = cast(s32, .reader.read(bits))
            let magnitude = ((Math.abs(delta) - 1) << bits) + residual + 1
            delta = delta < 0 ? -magnitude : magnitude
        }

        let limit = 16_s32 << bits
        var value = predictor + delta
        if value < -limit
        {
            value += 2 * limit
        }
        else if value >= limit
        {
            value -= 2 * limit
        }

        return value
    }

    // Table B.11: nothing, one up, or one down.
    private mtd readDualDifference()->s32
    {
        if not .reader.flag()
        {
            return 0
        }

        return .reader.flag() ? -1 : 1
    }

    // Predicts the macroblock from every direction it uses, clause 7.6.4.
    mtd predict(flags: u32) fail
    {
        if flags & MbForward
        {
            try .predictFrom!{false}(0)
        }

        if flags & MbBackward
        {
            if flags & MbForward
            {
                try .predictFrom!{true}(1)
            }
            else
            {
                try .predictFrom!{false}(1)
            }
        }
    }

    private mtd predictFrom!{Blend: bool}(direction: u64) fail
    {
        let first = .vectors[direction, 0]
        let row   = .mbY * 16
        if .isFrame
        {
            switch .mode
            {
            case .Field:
                for parity in 2_u32
                {
                    let select = .fieldSelects[direction, parity]
                    try .predictPart!{Blend}(direction, fieldLines(select), fieldLines(parity), row / 2, 8, .vectors[direction, parity])
                }

            case .DualPrime:
                for parity in 2_u32
                {
                    // The other field of the reference is one field period nearer or farther.
                    let isNear   = (parity == 0) == .picture.topFieldFirst
                    let opposite = .dualVector(first, isNear ? 1 : 3, parity)
                    try .predictPart!{false}(direction, fieldLines(parity), fieldLines(parity), row / 2, 8, first)
                    try .predictPart!{true}(direction, fieldLines(1 - parity), fieldLines(parity), row / 2, 8, opposite)
                }

            default:
                try .predictPart!{Blend}(direction, WholeFrame, WholeFrame, row, 16, first)
            }

            return
        }

        let parity = .picture.structure == StructureBottom ? 1_u32 : 0_u32
        let target = fieldLines(parity)
        switch .mode
        {
        case .Split:
            for half in 2_u64
            {
                let source = fieldLines(.fieldSelects[direction, half])
                try .predictPart!{Blend}(direction, source, target, row + cast(s32, half) * 8, 8, .vectors[direction, half])
            }

        case .DualPrime:
            try .predictPart!{false}(direction, target, target, row, 16, first)
            try .predictPart!{true}(direction, fieldLines(1 - parity), target, row, 16, .dualVector(first, 1, parity))

        default:
            try .predictPart!{Blend}(direction, fieldLines(.fieldSelects[direction, 0]), target, row, 16, first)
        }
    }

    // The vector that reaches the opposite parity in dual-prime prediction, clause 7.6.3.6.
    //
    // `distance` is how many field periods separate the predicted field from it, and the last
    // term is the half line between the two parities.
    private mtd const dualVector(vector: Vector, distance: s32, parity: u32)->Vector
    {
        return {
            halveAway(vector.x * distance) + .dualDifference.x,
            halveAway(vector.y * distance) + .dualDifference.y + (parity ? 1 : -1)}
    }

    // Predicts `lines` luma lines of the macroblock, and the chroma beside them.
    private mtd predictPart!{Blend: bool}(direction: u64, source, target: Lines, y, lines: s32, coded: Vector) fail
    {
        // Only the second field of a frame can read the first, so the parity tells which frame
        // holds the reference.
        let reference = source.step == 1 ? .references[direction, 0] : .references[direction, source.first]
        if not reference
        {
            fail InvalidFormatError{"MPEG-2 picture refers to a picture the stream does not hold"}
        }

        var vector = coded
        if .picture.fullPel[direction]
        {
            vector = {vector.x * 2, vector.y * 2}
        }

        let frame   = unwrap .frame
        let height  = .codedHeight / cast(s32, source.step)
        let x       = .mbX * 16
        let across  = x + (vector.x >> 1)
        let down    = y + (vector.y >> 1)
        let isHalfX = (vector.x & 1) != 0
        let isHalfY = (vector.y & 1) != 0
        if across < 0 or
           down < 0 or
           across + 16 + cast(s32, isHalfX) > .codedWidth or
           down + lines + cast(s32, isHalfY) > height
        {
            fail InvalidFormatError{"MPEG-2 motion vector points outside its reference picture"}
        }

        let lumaStride = frame.strides[0]
        let lumaAt     = (target.first + cast(u64, y) * target.step) * lumaStride + cast(u64, x)
        let lumaFrom   = (source.first + cast(u64, down) * source.step) * lumaStride + cast(u64, across)
        let lumaTarget = frame.planes[0].toSlice()[lumaAt until frame.planes[0].count]
        let lumaSource = reference.planes[0].toSlice()[lumaFrom until reference.planes[0].count]
        interpolate!{16, Blend}(lumaTarget, target.step * lumaStride, lumaSource, source.step * lumaStride, cast(u64, lines), isHalfX, isHalfY)

        // Chroma vectors are the luma ones divided towards zero on every subsampled axis, clause
        // 7.6.3.7. That keeps them inside the picture whenever the luma vector is.
        let shiftY       = .is422 ? 0_s32 : 1_s32
        let chromaX      = vector.x / 2
        let chromaY      = .is422 ? vector.y : vector.y / 2
        let chromaAcross = cast(u64, x / 2 + (chromaX >> 1))
        let chromaDown   = cast(u64, (y >> shiftY) + (chromaY >> 1))
        let chromaStride = frame.strides[1]
        let targetAt     = (target.first + cast(u64, y >> shiftY) * target.step) * chromaStride + cast(u64, x / 2)
        let sourceAt     = (source.first + chromaDown * source.step) * chromaStride + chromaAcross
        for plane in 1_u64 to 2
        {
            interpolate!{8, Blend}(
                frame.planes[plane].toSlice()[targetAt until frame.planes[plane].count],
                target.step * chromaStride,
                reference.planes[plane].toSlice()[sourceAt until reference.planes[plane].count],
                source.step * chromaStride,
                cast(u64, lines >> shiftY),
                (chromaX & 1) != 0,
                (chromaY & 1) != 0)
        }
    }
}
