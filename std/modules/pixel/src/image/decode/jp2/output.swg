#global #[Swag.StrictSafety]
//! Format: JPEG 2000 decoded component samples.
//! Role: Inverts the component transform and packs display pixels.

#global namespace Jp2

using Core, Core.Errors

internal struct OutputPlane
{
    // One top-down sample plane. Both transform variants are still centered at zero.
    samples53: maybe [..] const s32
    samples97: maybe [..] const f32
    precision: u32
}

internal enum OutputTransform
{
    None
    Reversible
    Irreversible
}

internal func outputFormat(planes: [..] const OutputPlane)->PixelFormat fail
{
    var wide = false
    for plane in planes
    {
        if not plane.precision or plane.precision > 16
        {
            fail UnsupportedFormatError{"JPEG 2000 needs a precision up to 16 bits"}
        }

        wide = wide or plane.precision > 8
    }

    switch planes.count
    {
    case 1: return wide ? .Gray16 : .Gray8
    case 2: return wide ? .GrayAlpha16 : .GrayAlpha8
    case 3: return wide ? .RGB16 : .RGB8
    case 4: return wide ? .RGBA16 : .RGBA8
    }

    fail UnsupportedFormatError{"JPEG 2000 needs one to four display components"}
}

internal struct OutputScale
{
    midpoint:         s64
    range, targetMax: u32
}

internal impl OutputScale
{
    #[Swag.Inline]
    mtd const packed(sample: s64)->u32
    {
        // The inverse DC shift for unsigned components and the display bias for
        // signed components both map zero to the midpoint of the output range.
        let level = cast(u32, Math.clamp(sample + .midpoint, 0_s64, cast(s64, .range)))
        return .range == .targetMax ? level : (level * .targetMax + .range / 2) / .range
    }

    #[Swag.Inline]
    mtd const roundedReal(sample: f32)->s64 fail
    {
        if not Math.isFinite(sample)
        {
            fail InvalidFormatError{"JPEG 2000 reconstructed a nonfinite sample"}
        }

        let minimum  = -cast(f32, .midpoint)
        let maximum  = cast(f32, .midpoint - 1)
        let clipped  = Math.clamp(sample, minimum, maximum)
        let lower    = Math.floor(clipped)
        var rounded  = cast(s64, lower)
        let fraction = clipped - lower
        if fraction > 0.5 or (fraction == 0.5 and rounded & 1)
        {
            rounded += 1
        }

        return rounded
    }

    #[Swag.Inline]
    mtd const packedReal(sample: f32)->u32 fail
    {
        return .packed(try .roundedReal(sample))
    }
}

// Writes one component of a row of pixels of type `T`. The bytes of `target` start at the first
// sample to write, and `stride` counts the samples between two of them.
internal func writePlaneRow!{T}(target: [..] u8, start: u64, width: u32, stride: u64, plane: *const OutputPlane, scale: OutputScale) fail
{
    if let samples = plane.samples53
    {
        let row = samples[start until start + width]
        for x in width
        {
            Slice.storeAt(target, x * stride * #sizeof(T), cast(T, scale.packed(row[x])))
        }
    }
    else
    {
        let row = (unwrap plane.samples97)[start until start + width]
        var prefix: u32
        #static if T == u8
        {
            if stride == 1 and scale.range == 255
            {
                prefix = try writePackedGray8(target, row, width)
            }
        }

        for x in prefix until width
        {
            Slice.storeAt(target, x * stride * #sizeof(T), cast(T, try scale.packedReal(row[x])))
        }
    }
}

private func writeRctRgb8(target: [..] u8, width: u32, luma, cb, cr: [..] const s32)->u32
{
    using Math.Simd

    let batchColumns = width & ~15_u32
    let limit        = splat(0x2000_0000_s32)
    let bias         = splat(128_s32)
    for block in batchColumns / 16
    {
        let x = block * 16
        var red, green, blue: [4] S32x4
        for group in 4
        {
            let at      = x + group * 4
            let y       = Slice.loadAt!{S32x4}(luma, at)
            let u       = Slice.loadAt!{S32x4}(cb, at)
            let v       = Slice.loadAt!{S32x4}(cr, at)
            let outside = (Math.max(y, Math.max(u, v)) > limit) | (Math.min(y, Math.min(u, v)) < -limit)
            if bitmask(cast #bit(U32x4, outside))
            {
                return x
            }

            let g = y - ((u + v) >> 2)
            red[group]   = g + v + bias
            green[group] = g + bias
            blue[group]  = g + u + bias
        }

        PackedPixel.storeTriplets16(target[x * 3 until x * 3 + 48],
                                    packUnsigned(packSigned(red[0], red[1]), packSigned(red[2], red[3])),
                                    packUnsigned(packSigned(green[0], green[1]), packSigned(green[2], green[3])),
                                    packUnsigned(packSigned(blue[0], blue[1]), packSigned(blue[2], blue[3])))
    }

    return batchColumns
}

private func writeRctRow!{T}(target: [..] u8, start: u64, width: u32, planes: [..] const OutputPlane, scales: [..] const OutputScale)
{
    let luma = (unwrap planes[0].samples53)[start until start + width]
    let cb   = (unwrap planes[1].samples53)[start until start + width]
    let cr   = (unwrap planes[2].samples53)[start until start + width]
    var prefix: u32
    #static if T == u8
    {
        if planes.count == 3 and
           scales[0].range == 255 and
           scales[1].range == 255 and
           scales[2].range == 255
        {
            prefix = writeRctRgb8(target, width, luma, cb, cr)
        }
    }

    var at = cast(u64, prefix) * planes.count
    for x in prefix until width
    {
        let u = cast(s64, cb[x])
        let v = cast(s64, cr[x])
        let g = cast(s64, luma[x]) - ((u + v) >> 2)
        Slice.storeAt(target, at * #sizeof(T), cast(T, scales[0].packed(g + v)))
        Slice.storeAt(target, (at + 1) * #sizeof(T), cast(T, scales[1].packed(g)))
        Slice.storeAt(target, (at + 2) * #sizeof(T), cast(T, scales[2].packed(g + u)))
        at += planes.count
    }
}

#[Swag.Inline]
internal func roundCentered8(samples: Math.Simd.F32x4)->Math.Simd.S32x4 fail
{
    using Math.Simd
    let bits     = cast #bit(U32x4, samples)
    let exponent = splat(0x7F80_0000_u32)
    if bitmask((bits & exponent) == exponent)
    {
        fail InvalidFormatError{"JPEG 2000 reconstructed a nonfinite sample"}
    }

    let clipped = Math.min(Math.max(samples, splat(-128.0_f32)), splat(127.0_f32))

    // At 1.5 × 2^23, consecutive f32 values encode integer offsets with ties to even.
    let nearest = cast #bit(S32x4, clipped + splat(12_582_912.0_f32))
    return nearest - splat(0x4B40_0000_s32 - 128)
}

private func writePackedGray8(target: [..] u8, samples: [..] const f32, width: u32)->u32 fail
{
    using Math.Simd
    let vectorColumns = width & ~15_u32
    for block in vectorColumns / 16
    {
        let x      = block * 16
        let first  = try roundCentered8(Slice.loadAt!{F32x4}(samples, x))
        let second = try roundCentered8(Slice.loadAt!{F32x4}(samples, x + 4))
        let third  = try roundCentered8(Slice.loadAt!{F32x4}(samples, x + 8))
        let fourth = try roundCentered8(Slice.loadAt!{F32x4}(samples, x + 12))
        Slice.storeAt(target, x, packUnsigned(packSigned(first, second), packSigned(third, fourth)))
    }

    return vectorColumns
}

private func writeIct8!{Channels: u32}(target: [..] u8, width: u32, luma, cb, cr: [..] const f32, fourth: maybe [..] const f32 = null)->u32 fail
{
    using Math.Simd

    let vectorColumns = width & ~15_u32
    for block in vectorColumns / 16
    {
        let x = block * 16
        var red, green, blue, last: [4] S32x4
        for group in 4
        {
            let at = x + group * 4
            let y  = Slice.loadAt!{F32x4}(luma, at)
            let u  = Slice.loadAt!{F32x4}(cb, at)
            let v  = Slice.loadAt!{F32x4}(cr, at)
            red[group]   = try roundCentered8(Math.mulAdd(v, splat(1.402_f32), y))
            green[group] = try roundCentered8(Math.mulAdd(v, splat(-0.71414_f32), Math.mulAdd(u, splat(-0.34413_f32), y)))
            blue[group]  = try roundCentered8(Math.mulAdd(u, splat(1.772_f32), y))
            #static if Channels == 4
            {
                last[group] = try roundCentered8(Slice.loadAt!{F32x4}(unwrap fourth, at))
            }
        }

        let redBytes   = packUnsigned(packSigned(red[0], red[1]), packSigned(red[2], red[3]))
        let greenBytes = packUnsigned(packSigned(green[0], green[1]), packSigned(green[2], green[3]))
        let blueBytes  = packUnsigned(packSigned(blue[0], blue[1]), packSigned(blue[2], blue[3]))
        #static if Channels == 4
        {
            let lastBytes = packUnsigned(packSigned(last[0], last[1]), packSigned(last[2], last[3]))
            PackedPixel.storeQuads16(target[x * 4 until x * 4 + 64], redBytes, greenBytes, blueBytes, lastBytes)
        }
        else
        {
            PackedPixel.storeTriplets16(target[x * 3 until x * 3 + 48], redBytes, greenBytes, blueBytes)
        }
    }

    return vectorColumns
}

private func writeIctRow!{T}(target: [..] u8, start: u64, width: u32, planes: [..] const OutputPlane, scales: [..] const OutputScale)->u32 fail
{
    let luma = (unwrap planes[0].samples97)[start until start + width]
    let cb   = (unwrap planes[1].samples97)[start until start + width]
    let cr   = (unwrap planes[2].samples97)[start until start + width]
    var vectorColumns, fourthColumns: u32
    #static if T == u8
    {
        if scales[0].range == 255 and scales[1].range == 255 and scales[2].range == 255
        {
            if planes.count == 3
            {
                vectorColumns = try writeIct8!{3}(target, width, luma, cb, cr)
            }
            else if planes.count == 4 and scales[3].range == 255 and planes[3].samples97
            {
                let last = (unwrap planes[3].samples97)[start until start + width]
                vectorColumns = try writeIct8!{4}(target, width, luma, cb, cr, last)
                fourthColumns = vectorColumns
            }
        }
    }

    var at = cast(u64, vectorColumns) * planes.count
    for x in vectorColumns until width
    {
        let y = luma[x]
        let u = cb[x]
        let v = cr[x]
        Slice.storeAt(target, at * #sizeof(T), cast(T, try scales[0].packedReal(Math.mulAdd(v, 1.402_f32, y))))
        Slice.storeAt(target, (at + 1) * #sizeof(T), cast(T, try scales[1].packedReal(Math.mulAdd(v, -0.71414_f32, Math.mulAdd(u, -0.34413_f32, y)))))
        Slice.storeAt(target, (at + 2) * #sizeof(T), cast(T, try scales[2].packedReal(Math.mulAdd(u, 1.772_f32, y))))
        at += planes.count
    }

    return fourthColumns
}

private struct TileWork
{
    #[Swag.View]
    image:     *Image
    planes:    [..] const OutputPlane
    transform: OutputTransform
    left, top, width, height: u32
}

private func writeTile!{T}(work: *TileWork, lane, lanes: u32) fail
{
    let image     = work.image
    let planes    = work.planes
    let transform = work.transform
    let left      = work.left
    let top       = work.top
    let width     = work.width
    var scales: [4] OutputScale
    const TargetMax = (1_u32 << (#sizeof(T) * 8)) - 1
    for plane, channel in planes
    {
        let midpoint = 1_s64 << (plane.precision - 1)
        scales[channel] = {midpoint, (1_u32 << plane.precision) - 1, TargetMax}
    }

    let height = cast(u64, work.height)
    for y in cast(u32, height * lane / lanes) until cast(u32, height * (lane + 1) / lanes)
    {
        try Jpg.checkDecodeCancellation()
        let bottom = cast(u64, image.height) - 1 - top - y
        let first  = bottom * cast(u64, image.rowStride) + cast(u64, left) * planes.count * #sizeof(T)
        let target = image.pixels.toSlice()[first to]
        let start  = cast(u64, y) * width
        var firstChannel: u64
        switch transform
        {
        case .None: firstChannel = 0

        case .Reversible: writeRctRow!{T}(target, start, width, planes, scales)
            firstChannel = 3

        case .Irreversible: let packedFourth = try writeIctRow!{T}(target, start, width, planes, scales)
            if planes.count == 4 and packedFourth < width
            {
                let remaining = target[(cast(u64, packedFourth) * 4 + 3) * #sizeof(T) to]
                try writePlaneRow!{T}(remaining, start + packedFourth, width - packedFourth, 4, ref planes[3], scales[3])
            }

            continue
        }

        for channel in firstChannel until planes.count
        {
            try writePlaneRow!{T}(target[channel * #sizeof(T) to], start, width, planes.count, ref planes[channel], scales[channel])
        }
    }
}

internal func writeReconstructedTile(image: *Image, planes: [..] const OutputPlane, transform: OutputTransform, left, top, width, height: u32, useWorkers = false) fail
{
    let format = try outputFormat(planes)
    if not image.isValid() or
       image.pixelFormat != format or
       not width or
       not height or
       cast(u64, left) + width > cast(u32, image.width) or
       cast(u64, top) + height > cast(u32, image.height)
    {
        fail InvalidFormatError{"JPEG 2000 tile exceeds the output image"}
    }

    if transform != .None and planes.count < 3
    {
        fail UnsupportedFormatError{"JPEG 2000 component transform needs three color planes"}
    }

    let area = cast(u64, width) * height
    for plane, channel in planes
    {
        let integer = plane.samples53
        let real    = plane.samples97
        let valid   = integer ? not real and integer.count == area : real and real.count == area
        if not valid
        {
            fail InvalidFormatError{"JPEG 2000 reconstructed plane has the wrong geometry"}
        }

        if channel < 3 and ((transform == .Reversible and not integer) or (transform == .Irreversible and not real))
        {
            fail UnsupportedFormatError{"JPEG 2000 component types disagree with the color transform"}
        }
    }

    var work  = TileWork{image, planes, transform, left, top, width, height}
    let lanes = useWorkers ? Math.min(laneCount(area), height) : 1_u32
    if format.bitsPerPixel() / planes.count == 8
    {
        try runLanes(ref work, lanes, func(input, lane, lanes) fail => try writeTile!{u8}(input, lane, lanes))
    }
    else
    {
        try runLanes(ref work, lanes, func(input, lane, lanes) fail => try writeTile!{u16}(input, lane, lanes))
    }
}
