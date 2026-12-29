// @LICENCE: LGPL-2.1-or-later
// @ORIGIN: FFmpeg n7.1, libavcodec/rv34dsp.c, rv40dsp.c and h264pred.c
// @MODIFIED: 2026-10-27, Scalar Swag reconstruction over bounded picture planes.
// @NOTICE: THIRDPARTY.md#ffmpeg-realvideo-decoder
#global namespace RealVideo
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Math

func clipped(value: s32)->u8 => cast(u8, Math.clamp(value, 0, 255))

#[Swag.Inline]
private func transformColumns(rows: *[4] Simd.U32x4, scale, rounding: s32, shift: u32)
{
    let row0 = cast #bit(Simd.S32x4, (deref rows)[0])
    let row1 = cast #bit(Simd.S32x4, (deref rows)[1])
    let row2 = cast #bit(Simd.S32x4, (deref rows)[2])
    let row3 = cast #bit(Simd.S32x4, (deref rows)[3])
    let a    = (row0 + row2) * (13 * scale) + rounding
    let b    = (row0 - row2) * (13 * scale) + rounding
    let c    = row1 * (7 * scale) - row3 * (17 * scale)
    let d    = row1 * (17 * scale) + row3 * (7 * scale)
    (deref rows)[0] = cast #bit(Simd.U32x4, (a + d) >> shift)
    (deref rows)[1] = cast #bit(Simd.U32x4, (b + c) >> shift)
    (deref rows)[2] = cast #bit(Simd.U32x4, (b - c) >> shift)
    (deref rows)[3] = cast #bit(Simd.U32x4, (a - d) >> shift)
}

func inverseTransform(block: *[16] s32, dc: bool)
{
    var rows: [4] Simd.U32x4
    for row in 4_u64
    {
        rows[row] = Slice.loadAt!{Simd.U32x4}(deref block, row * 4)
    }

    transformColumns(ref rows, 1, 0, 0)
    Simd.transpose4x4(ref rows)
    if dc
    {
        transformColumns(ref rows, 3, 0, 11)
    }
    else
    {
        transformColumns(ref rows, 1, 512, 10)
    }

    Simd.transpose4x4(ref rows)
    for row in 4_u64
    {
        Slice.storeAt(deref block, row * 4, rows[row])
    }
}

#[Swag.Inline]
private func addResidualRow(pixels: [..] u8, at: u64, changes: Simd.S32x4)
{
    let bytes      = cast #bit(Simd.U8x16, Simd.splat(Slice.loadAt!{u32}(pixels, at)))
    let prediction = cast #bit(Simd.S32x4, Simd.widenLow(Simd.widenLow(bytes)))
    let samples    = Simd.packSigned(changes + prediction, changes + prediction)
    Slice.storeAt(pixels, at, cast #bit(Simd.U32x4, Simd.packUnsigned(samples, samples))[0])
}

// `at` is where the block starts in `pixels`.
func addResidual(pixels: [..] u8, at: u64, stride: s32, block: *[16] s32)
{
    inverseTransform(block, false)
    for y in 4_u64
    {
        addResidualRow(pixels, at + y * cast(u64, stride), Slice.loadAt!{Simd.S32x4}(deref block, y * 4))
    }
}

// A pure DC coefficient sees the factor 13 in both transform passes.
func addDcResidual(pixels: [..] u8, at: u64, stride, coefficient: s32)
{
    let residual = Simd.splat((13 * 13 * coefficient + 512) >> 10)
    for y in 4_u64
    {
        addResidualRow(pixels, at + y * cast(u64, stride), residual)
    }
}

// `at` is where the block starts in `pixels`, which also holds the row above it and the column left of it.
func predictLarge(pixels: [..] u8, at: u64, stride, size, mode: s32, top, left: bool)
{
    let origin = cast(s64, at)
    let above  = origin - stride
    let before = origin - 1
    var actual = mode
    if not top and not left
    {
        actual = 0
    }
    else if not top and (actual == 1 or actual == 3)
    {
        actual = 2
    }
    else if not left and (actual == 2 or actual == 3)
    {
        actual = 1
    }

    if size == 8 and actual == 3
    {
        actual = 0
    }

    var dc = 128_s32
    var h: s32
    var v: s32
    var a: s32
    if actual == 0 and (top or left)
    {
        var sum: s32
        for i in size
        {
            if top
            {
                sum += cast(s32, pixels[cast(u64, above + i)])
            }

            if left
            {
                sum += cast(s32, pixels[cast(u64, before + i * stride)])
            }
        }

        let count = size * (cast(s32, top) + cast(s32, left))
        dc = (sum + count / 2) / count
    }

    if actual == 3
    {
        for k in 1_s32 until 9
        {
            h += k * (cast(s32, pixels[cast(u64, above + 7 + k)]) - cast(s32, pixels[cast(u64, above + 7 - k)]))
            v += k * (cast(s32, pixels[cast(u64, before + (7 + k) * stride)]) - cast(s32, pixels[cast(u64, before + (7 - k) * stride)]))
        }

        h = (h + (h >> 2)) >> 4
        v = (v + (v >> 2)) >> 4
        a = 16 * (cast(s32, pixels[cast(u64, before + 15 * stride)]) + cast(s32, pixels[cast(u64, above + 15)]) + 1) - 7 * (v + h)
    }

    for y in size
    {
        for x in size
        {
            var value = dc
            switch actual
            {
            case 1: value = cast(s32, pixels[cast(u64, above + cast(s64, x))])
            case 2: value = cast(s32, pixels[cast(u64, before + cast(s64, y * stride))])
            case 3: value = (a + y * v + x * h) >> 5
            }

            pixels[at + cast(u64, y * stride + x)] = clipped(value)
        }
    }
}

func predictSmall(pixels: [..] u8, at: u64, stride, mode: s32, top, left, down, right: bool)
{
    var actual = mode
    if not top and not left
    {
        actual = 0
    }
    else if not top and actual == 1
    {
        actual = 2
    }
    else if not left and actual == 2
    {
        actual = 1
    }

    if actual != 4 and actual != 6 and actual != 7
    {
        const Modes: [9] u32 = [2, 0, 1, 4, 3, 5, 7, 8, 6]
        H264.intraPredict4x4(Modes[actual], pixels[at - cast(u64, stride) - 1 to], cast(u64, stride), left, top, left and top, right and top)
        return
    }

    var t: [8] s32
    var l: [8] s32
    for i in 8_s32
    {
        t[i] = cast(s32, pixels[cast(u64, cast(s64, at) - stride + (i < 4 or right ? i : 3))])
        l[i] = cast(s32, pixels[cast(u64, cast(s64, at) - 1 + (i < 4 or down ? i : 3) * stride)])
    }

    for y in 4_s32
    {
        for x in 4_s32
        {
            var value: s32
            if actual == 4
            {
                let d = x + y
                value = d == 6 ? (t[6] + t[7] + l[6] + l[7] + 2) >> 2 :
                        (t[d] + 2 * t[d + 1] + t[d + 2] + l[d] + 2 * l[d + 1] + l[d + 2] + 4) >> 3
            }
            else if actual == 6
            {
                let d = x + y / 2
                value = (y & 1) != 0 ? (t[d] + 2 * t[d + 1] + t[d + 2] + 2) >> 2 : (t[d] + t[d + 1] + 1) >> 1
                if x == 0 and y == 0
                {
                    value = (2 * t[0] + 2 * t[1] + l[1] + 2 * l[2] + l[3] + 4) >> 3
                }

                if x == 0 and y == 1
                {
                    value = (t[0] + 2 * t[1] + t[2] + l[2] + 2 * l[3] + l[4] + 4) >> 3
                }
            }
            else
            {
                let d = x + y * 2
                switch d
                {
                case 0:  value = (t[1] + 2 * t[2] + t[3] + 2 * l[0] + 2 * l[1] + 4) >> 3
                case 1:  value = (t[2] + 2 * t[3] + t[4] + l[0] + 2 * l[1] + l[2] + 4) >> 3
                case 2:  value = (t[3] + 2 * t[4] + t[5] + 2 * l[1] + 2 * l[2] + 4) >> 3
                case 3:  value = (t[4] + 2 * t[5] + t[6] + l[1] + 2 * l[2] + l[3] + 4) >> 3
                case 4:  value = (t[5] + 2 * t[6] + t[7] + 2 * l[2] + 2 * l[3] + 4) >> 3
                case 5:  value = (t[6] + 3 * t[7] + l[2] + 3 * l[3] + 4) >> 3
                case 6:  value = (t[6] + t[7] + l[3] + l[4] + 2) >> 2
                case 7:  value = (l[3] + 2 * l[4] + l[5] + 2) >> 2
                case 8:  value = (l[4] + l[5] + 1) >> 1
                default: value = (l[4] + 2 * l[5] + l[6] + 2) >> 2
                }
            }

            pixels[at + cast(u64, y * stride + x)] = clipped(value)
        }
    }
}

private struct MotionFilter
{
    centerLeft:  s32
    centerRight: s32
    bias:        s32
    shift:       u32
}

private const MotionFilters: [4] MotionFilter = [
    {0, 0, 0, 0}, {52, 20, 32, 6}, {20, 20, 16, 5}, {20, 52, 32, 6}]

#[Swag.Inline]
private func filterMotion(a, b, c, d, e, f: s32, filter: MotionFilter)->u8
{
    return clipped((a + f - 5 * (b + e) + c * filter.centerLeft + d * filter.centerRight + filter.bias) >> filter.shift)
}

#[Swag.Inline]
private func motionTaps(source: [..] const u8, at: u64)->Simd.S16x8
{
    let bytes = cast #bit(Simd.U8x16, Simd.splat(Slice.loadAt!{u64}(source, at)))
    return cast #bit(Simd.S16x8, Simd.widenLow(bytes))
}

#[Swag.Inline]
private func filterMotionRow(a, b, c, d, e, f: Simd.S16x8, filter: MotionFilter)->Simd.U8x16
{
    // The largest positive tap sum is 74 and every input is a byte.
    let sum = a + f - (b + e) * 5_s16 +
              c * cast(s16, filter.centerLeft) + d * cast(s16, filter.centerRight) + cast(s16, filter.bias)
    let samples = sum >> filter.shift
    return Simd.packUnsigned(samples, samples)
}

#[Swag.Inline]
private func rowSample(row: [..] const u8, x, width: s32)->s32
{
    return cast(s32, row[Math.clamp(x, 0, width - 1)])
}

// `source` is a row of the reference from its first visible sample.
private func horizontalMotion(into: [..] u8, source: [..] const u8, x, size, width, fraction: s32)
{
    if not fraction
    {
        if x >= 0 and x + size <= width
        {
            Slice.copy(into[0 until cast(u64, size)], source[cast(u64, x) until cast(u64, x + size)])
            return
        }

        for i in size
        {
            into[i] = cast(u8, rowSample(source, x + i, width))
        }

        return
    }

    let filter = MotionFilters[fraction]
    if size == 8 and x >= 2 and x + size + 3 <= width
    {
        let first = cast(u64, x - 2)
        let row   = filterMotionRow(motionTaps(source, first), motionTaps(source, first + 1), motionTaps(source, first + 2), motionTaps(source, first + 3), motionTaps(source, first + 4), motionTaps(source, first + 5), filter)
        Slice.storeAt(into, 0, cast #bit(Simd.U64x2, row)[0])
        return
    }

    for i in size
    {
        let at = x + i
        into[i] = filterMotion(rowSample(source, at - 2, width), rowSample(source, at - 1, width), rowSample(source, at, width), rowSample(source, at + 1, width), rowSample(source, at + 2, width), rowSample(source, at + 3, width), filter)
    }
}

private func interpolateMotion(into: [..] u8, stride: s32, plane: *const Plane, x, y, size, fx, fy: s32, chroma: bool)
{
    const Bias = [0, 16, 32, 16, 32, 28, 32, 28, 0, 32, 16, 32, 32, 28, 32, 28]
    let a     = chroma ? (8 - fx) * (8 - fy) : 1
    let b     = chroma ? fx * (8 - fy) : 1
    let c     = chroma ? (8 - fx) * fy : 1
    let d     = chroma ? fx * fy : 1
    let bias  = chroma ? Bias[fy / 2 * 4 + fx / 2] : 2
    let shift = chroma ? 6_u32 : 2_u32

    // Interior columns share one filter across the four chroma or eight luma samples.
    // The chroma load can reach into the padded row. Only the four visible lanes are stored.
    if x >= 0 and x + size < plane.width
    {
        let weightA  = Simd.splat(cast(s16, a))
        let weightB  = Simd.splat(cast(s16, b))
        let weightC  = Simd.splat(cast(s16, c))
        let weightD  = Simd.splat(cast(s16, d))
        let rounding = Simd.splat(cast(s16, bias))
        let first    = plane.referenceRow(y)
        var topLeft  = motionTaps(first, cast(u64, x))
        var topRight = motionTaps(first, cast(u64, x + 1))
        for row in size
        {
            let bottom      = plane.referenceRow(y + row + 1)
            let bottomLeft  = motionTaps(bottom, cast(u64, x))
            let bottomRight = motionTaps(bottom, cast(u64, x + 1))
            let destination = cast(u64, row * stride)
            let value       = (topLeft * weightA + topRight * weightB + bottomLeft * weightC + bottomRight * weightD + rounding) >> shift
            let output      = Simd.packUnsigned(value, value)
            if chroma
            {
                Slice.storeAt(into, destination, cast #bit(Simd.U32x4, output)[0])
            }
            else
            {
                Slice.storeAt(into, destination, cast #bit(Simd.U64x2, output)[0])
            }

            topLeft  = bottomLeft
            topRight = bottomRight
        }

        return
    }

    for row in size
    {
        let top    = plane.referenceRow(y + row)
        let bottom = plane.referenceRow(y + row + 1)
        let dst    = into[cast(u64, row * stride) to]
        for column in size
        {
            let left  = Math.clamp(x + column, 0, plane.width - 1)
            let right = Math.clamp(x + column + 1, 0, plane.width - 1)
            dst[column] = cast(u8,
                               ((a * cast(s32, top[left]) + b * cast(s32, top[right]) +
                                 c * cast(s32, bottom[left]) + d * cast(s32, bottom[right]) + bias) >> shift))
        }
    }
}

// Mixes the two already reconstructed B predictions with the stream's rounding.
func blendMotion!{Size: s32}(destination: [..] u8, source: [..] const u8, stride: s32, average: bool, pastWeight, futureWeight: u16)
{
    #[Swag.Inline]
    func blendRows!{Average: bool}(dst: [..] u8, src: [..] const u8, stride: s32, pastWeight, futureWeight: u16)
    {
        let past   = Simd.splat(pastWeight)
        let future = Simd.splat(futureWeight)
        for row in Size
        {
            let output = cast(u64, row * stride)
            let input  = cast(u64, row * Size)
            var a, b: Simd.U8x16
            #static if Size == 4
            {
                a = cast #bit(Simd.U8x16, Simd.splat(Slice.loadAt!{u32}(dst, output)))
                b = cast #bit(Simd.U8x16, Simd.splat(Slice.loadAt!{u32}(src, input)))
            }
            else
            {
                a = cast #bit(Simd.U8x16, Simd.splat(Slice.loadAt!{u64}(dst, output)))
                b = cast #bit(Simd.U8x16, Simd.splat(Slice.loadAt!{u64}(src, input)))
            }

            var result: Simd.U8x16
            #static if Average
            {
                result = Simd.average(a, b)
            }
            else
            {
                // Taking the high word after scaling a byte by 128 preserves each >>9.
                let first  = Simd.mulHigh(Simd.widenLow(a) << 7, past)
                let second = Simd.mulHigh(Simd.widenLow(b) << 7, future)
                let value  = cast #bit(Simd.S16x8, ((first + second + 16_u16) >> 5))
                result = Simd.packUnsigned(value, value)
            }

            #static if Size == 4
            {
                Slice.storeAt(dst, output, cast #bit(Simd.U32x4, result)[0])
            }
            else
            {
                Slice.storeAt(dst, output, cast #bit(Simd.U64x2, result)[0])
            }
        }
    }

    if average
    {
        blendRows!{true}(destination, source, stride, pastWeight, futureWeight)
    }
    else
    {
        blendRows!{false}(destination, source, stride, pastWeight, futureWeight)
    }
}

// Reconstructs one 4x4 chroma or 8x8 luma motion partition.
func predictMotion(into: [..] u8, stride: s32, plane: *const Plane, x, y, size: s32, motion: Motion, chroma: bool)
{
    let dx = chroma ? motion.x / 2 : motion.x
    let dy = chroma ? motion.y / 2 : motion.y
    let sx = x + (dx >> 2)
    let sy = y + (dy >> 2)
    let fx = dx & 3
    let fy = dy & 3
    if chroma and (fx or fy)
    {
        // RV40 maps the 3/4-by-3/4 chroma phase to the half-sample filter.
        let diagonal = fx == 3 and fy == 3
        interpolateMotion(into, stride, plane, sx, sy, size, diagonal ? 4 : fx * 2, diagonal ? 4 : fy * 2, true)
        return
    }

    if fx == 3 and fy == 3
    {
        interpolateMotion(into, stride, plane, sx, sy, size, fx, fy, false)
        return
    }

    if not fy
    {
        for row in size
        {
            horizontalMotion(into[cast(u64, row * stride) to], plane.referenceRow(sy + row), sx, size, plane.width, fx)
        }

        return
    }

    // Each horizontal result is clipped before it contributes to the vertical filter.
    // Chroma has already taken its interpolation path, so these rows are eight luma samples.
    var horizontal: [13, 8] u8
    for row in size + 5
    {
        horizontalMotion(horizontal[row][0 to], plane.referenceRow(sy + row - 2), sx, size, plane.width, fx)
    }

    let filter = MotionFilters[fy]
    for row in size
    {
        let values = filterMotionRow(motionTaps(horizontal[row], 0),
                                     motionTaps(horizontal[row + 1], 0),
                                     motionTaps(horizontal[row + 2], 0),
                                     motionTaps(horizontal[row + 3], 0),
                                     motionTaps(horizontal[row + 4], 0),
                                     motionTaps(horizontal[row + 5], 0),
                                     filter)
        Slice.storeAt(into, cast(u64, row * stride), cast #bit(Simd.U64x2, values)[0])
    }
}
