#global #[Swag.StrictSafety]
//! Format: JPEG 2000 enumerated sYCC color space.
//! Role: Expands chroma on the reference grid and packs RGB or RGBA pixels.

#global namespace Jp2

using Core, Core.Errors

internal struct SyccPlane
{
    plane: OutputPlane
    x0, y0, width, height, dx, dy: u32
}

private func checkSyccPlane(plane: *const SyccPlane, imageX0, imageY0, width, height: u32) fail
{
    let x0 = (cast(u64, imageX0) + plane.dx - 1) / plane.dx
    let y0 = (cast(u64, imageY0) + plane.dy - 1) / plane.dy
    let x1 = (cast(u64, imageX0) + width + plane.dx - 1) / plane.dx
    let y1 = (cast(u64, imageY0) + height + plane.dy - 1) / plane.dy
    if plane.x0 != x0 or plane.y0 != y0 or plane.width != x1 - x0 or plane.height != y1 - y0
    {
        fail InvalidFormatError{"JPEG 2000 sYCC plane does not match the reference grid"}
    }

    let area = cast(u64, plane.width) * plane.height
    let ints = plane.plane.samples53
    let real = plane.plane.samples97
    let good = ints ? (not real and ints.count == area) : (real ? real.count == area : not area)
    if not good
    {
        fail InvalidFormatError{"JPEG 2000 sYCC plane has the wrong sample count"}
    }
}

#[Swag.Inline]
private func syccSample(plane: *const OutputPlane, at: u64, scale: OutputScale)->s32 fail
{
    if let ints = plane.samples53
    {
        let bias = cast(s32, scale.midpoint)
        return Math.clamp(ints[at], -bias, bias - 1)
    }

    return cast(s32, try scale.roundedReal((unwrap plane.samples97)[at]))
}

#[Swag.Inline]
private func syccOffsets(cb, cr: s32)->[3] s32
{
    // IEC 61966-2-1 sYCC uses full-range Y and centered color differences.
    // Integer division keeps exact truncation for sums on a code-value boundary.
    return [1402 * cr / 1000, -(344 * cb + 714 * cr) / 1000, 1772 * cb / 1000]
}

#[Swag.Inline]
private func storeSyccColor!{T}(target: [..] u8, at: u64, intensity: s32, offsets: [3] s32, scale: OutputScale)
{
    Slice.storeAt(target, at * #sizeof(T), cast(T, scale.packed(intensity + offsets[0])))
    Slice.storeAt(target, (at + 1) * #sizeof(T), cast(T, scale.packed(intensity + offsets[1])))
    Slice.storeAt(target, (at + 2) * #sizeof(T), cast(T, scale.packed(intensity + offsets[2])))
}

#[Swag.Inline]
private func syccRgb8Samples!{Sample}(source: [..] const Sample, at: u64)->Math.Simd.S32x4 fail
{
    using Math.Simd
    #static if Sample == s32
    {
        return Math.clamp(Slice.loadAt!{S32x4}(source, at), splat(-128_s32), splat(127_s32))
    }
    else
    {
        return (try roundCentered8(Slice.loadAt!{F32x4}(source, at))) - splat(128_s32)
    }
}

#[Swag.Inline]
private func syccFloat8(samples: Math.Simd.S32x4)->Math.Simd.F32x4
{
    using Math.Simd

    // At 1.5 × 2^23, consecutive f32 bit patterns represent consecutive integers.
    return cast #bit(F32x4, samples + splat(0x4B40_0000_s32)) - splat(12_582_912.0_f32)
}

#[Swag.Inline]
private func syccChromaOffsets8(cb, cr: Math.Simd.S32x4)->[3] Math.Simd.S32x4
{
    using Math.Simd
    let uf   = syccFloat8(cb)
    let vf   = syccFloat8(cr)
    let term = uf * splat(0.344_f32) + vf * splat(0.714_f32)

    // The exact green term changes in steps of 1/500. This bias exceeds the
    // f32 error of the 8-bit expression and leaves every other truncation intact.
    let bias = Math.copysign(splat(1.0_f32 / 16_384.0_f32), term)
    return [truncateToS32(vf * splat(1.402_f32)),
            -truncateToS32(term + bias),
            truncateToS32(uf * splat(1.772_f32))]
}

private func writeSyccRow8!{Sample, ChromaShift: u32}(target: [..] u8, width: u32, luma, cb, cr: [..] const Sample, alpha: maybe [..] const Sample)->u32 fail
{
    using Math.Simd

    const First = cast(U32x4, [0_u32, 0, 1, 1])
    const Last  = cast(U32x4, [2_u32, 2, 3, 3])
    let columns = width & ~15_u32
    for block in columns / 16
    {
        let x = block * 16
        var red, green, blue: [4] S32x4
        #static if ChromaShift == 0
        {
            for group in 4
            {
                let at      = x + group * 4
                let y       = try syccRgb8Samples(luma, at) + splat(128_s32)
                let offsets = syccChromaOffsets8(try syccRgb8Samples(cb, at), try syccRgb8Samples(cr, at))
                red[group]   = y + offsets[0]
                green[group] = y + offsets[1]
                blue[group]  = y + offsets[2]
            }
        }
        else
        {
            for group in 2
            {
                let at      = x / 2 + group * 4
                let offsets = syccChromaOffsets8(try syccRgb8Samples(cb, at), try syccRgb8Samples(cr, at))
                let first   = try syccRgb8Samples(luma, at * 2) + splat(128_s32)
                let last    = try syccRgb8Samples(luma, at * 2 + 4) + splat(128_s32)
                let index   = group * 2
                red[index]       = first + permute(offsets[0], First)
                red[index + 1]   = last + permute(offsets[0], Last)
                green[index]     = first + permute(offsets[1], First)
                green[index + 1] = last + permute(offsets[1], Last)
                blue[index]      = first + permute(offsets[2], First)
                blue[index + 1]  = last + permute(offsets[2], Last)
            }
        }

        let redBytes   = packUnsigned(packSigned(red[0], red[1]), packSigned(red[2], red[3]))
        let greenBytes = packUnsigned(packSigned(green[0], green[1]), packSigned(green[2], green[3]))
        let blueBytes  = packUnsigned(packSigned(blue[0], blue[1]), packSigned(blue[2], blue[3]))
        if let alphaSamples = alpha
        {
            let a0         = try syccRgb8Samples(alphaSamples, x) + splat(128_s32)
            let a1         = try syccRgb8Samples(alphaSamples, x + 4) + splat(128_s32)
            let a2         = try syccRgb8Samples(alphaSamples, x + 8) + splat(128_s32)
            let a3         = try syccRgb8Samples(alphaSamples, x + 12) + splat(128_s32)
            let alphaBytes = packUnsigned(packSigned(a0, a1), packSigned(a2, a3))
            PackedPixel.storeQuads16(target[x * 4 until x * 4 + 64], redBytes, greenBytes, blueBytes, alphaBytes)
        }
        else
        {
            PackedPixel.storeTriplets16(target[x * 3 until x * 3 + 48], redBytes, greenBytes, blueBytes)
        }
    }

    return columns
}

#[Swag.Inline]
private func writeSyccRow8Prefix!{Sample}(target: [..] u8, width, dx: u32, luma, cb, cr: [..] const Sample, alpha: maybe [..] const Sample)->u32 fail
{
    if dx == 1
    {
        return try writeSyccRow8!{Sample, 0}(target, width, luma, cb, cr, alpha)
    }

    return try writeSyccRow8!{Sample, 1}(target, width, luma, cb, cr, alpha)
}

private func writeSyccRows!{T}(image: *Image, planes: [..] const SyccPlane, imageX0, imageY0: u32) fail
{
    const TargetMax = (1_u32 << (#sizeof(T) * 8)) - 1
    let width  = cast(u32, image.width)
    let height = cast(u32, image.height)
    let luma   = ref planes[0].plane
    let cb     = ref planes[1]
    let cr     = ref planes[2].plane
    let scale  = OutputScale{1_s64 << (luma.precision - 1), (1_u32 << luma.precision) - 1, TargetMax}
    let dx     = cb.dx
    let dy     = cb.dy
    let padX   = imageX0 % dx
    let padY   = imageY0 % dy

    // No chroma sample covers the leading edge before the first reference-grid point.
    // Use sample value zero there, then extend each transmitted point to its following pixels.
    let zero    = -cast(s32, scale.midpoint)
    let missing = syccOffsets(zero, zero)
    var alphaScale: OutputScale
    var alpha53:    maybe [..] const s32
    var alpha97:    maybe [..] const f32
    if planes.count == 4
    {
        let alpha = ref planes[3].plane
        alphaScale = {1_s64 << (alpha.precision - 1), (1_u32 << alpha.precision) - 1, TargetMax}
        #static if T == u8
        {
            if alpha.precision == 8
            {
                if let integers = alpha.samples53
                {
                    alpha53 = integers
                }
                else
                {
                    alpha97 = unwrap alpha.samples97
                }
            }
        }
    }

    let stride = planes.count
    for y in height
    {
        try Jpg.checkDecodeCancellation()
        let target   = image.pixels.toSlice()[cast(u64, height - 1 - y) * cast(u64, image.rowStride) to]
        let rowStart = cast(u64, y) * width
        var at:      u64
        let lead     = y < padY ? width : padX
        for x in lead
        {
            let intensity = try syccSample(luma, rowStart + x, scale)
            storeSyccColor!{T}(target, at, intensity, missing, scale)
            at += stride
        }

        var alphaStart: u32
        if lead < width
        {
            let chromaStart = cast(u64, (y - padY) / dy) * cb.width
            var prefix: u32
            #static if T == u8
            {
                if scale.range == 255
                {
                    if (stride == 3 or alpha53) and
                       luma.samples53 and
                       cb.plane.samples53 and
                       cr.samples53
                    {
                        let ySamples = (unwrap luma.samples53)[rowStart + lead to]
                        let uSamples = (unwrap cb.plane.samples53)[chromaStart to]
                        let vSamples = (unwrap cr.samples53)[chromaStart to]
                        var aSamples: maybe [..] const s32
                        if let samples = alpha53
                        {
                            aSamples = samples[rowStart + lead to]
                        }

                        prefix = try writeSyccRow8Prefix(target[at * #sizeof(T) to], width - lead, dx, ySamples, uSamples, vSamples, aSamples)
                    }
                    else if (stride == 3 or alpha97) and
                            luma.samples97 and
                            cb.plane.samples97 and
                            cr.samples97
                    {
                        let ySamples = (unwrap luma.samples97)[rowStart + lead to]
                        let uSamples = (unwrap cb.plane.samples97)[chromaStart to]
                        let vSamples = (unwrap cr.samples97)[chromaStart to]
                        var aSamples: maybe [..] const f32
                        if let samples = alpha97
                        {
                            aSamples = samples[rowStart + lead to]
                        }

                        prefix = try writeSyccRow8Prefix(target[at * #sizeof(T) to], width - lead, dx, ySamples, uSamples, vSamples, aSamples)
                    }

                    at += cast(u64, prefix) * stride
                    if stride == 4 and prefix
                    {
                        try writePlaneRow!{T}(target[3 * #sizeof(T) to], rowStart, lead, stride, ref planes[3].plane, alphaScale)
                        alphaStart = lead + prefix
                    }
                }
            }

            var x = lead + prefix
            for c in prefix / dx until cb.width
            {
                let u       = try syccSample(ref cb.plane, chromaStart + c, scale)
                let v       = try syccSample(cr, chromaStart + c, scale)
                let offsets = syccOffsets(u, v)
                let end     = Math.min(x + dx, width)
                while x < end
                {
                    let intensity = try syccSample(luma, rowStart + x, scale)
                    storeSyccColor!{T}(target, at, intensity, offsets, scale)
                    at += stride
                    x  += 1
                }
            }
        }

        if stride == 4 and alphaStart < width
        {
            try writePlaneRow!{T}(target[(cast(u64, alphaStart) * stride + 3) * #sizeof(T) to], rowStart + alphaStart,
                                  width - alphaStart, stride, ref planes[3].plane, alphaScale)
        }
    }
}

// T.800 I.5.3.3 maps each unsigned channel independently to the sYCC range.
// A chroma code of 128 is neutral on that range, regardless of component precision.
private func mixedSyccOffsets(cb, cr: f64)->[3] f64
{
    const Neutral   = 128.0_f64 / 255.0_f64
    const ToRed     = 1.402_f64
    const ToBlue    = 1.772_f64
    const CbToGreen = 0.114_f64 * ToBlue / 0.587_f64
    const CrToGreen = 0.299_f64 * ToRed / 0.587_f64
    let u = cb - Neutral
    let v = cr - Neutral
    return [ToRed * v, -CbToGreen * u - CrToGreen * v, ToBlue * u]
}

private func writeMixedSyccRows!{T}(image: *Image, planes: [..] const SyccPlane, imageX0, imageY0: u32) fail
{
    const TargetMax = (1_u32 << (#sizeof(T) * 8)) - 1
    let width  = cast(u32, image.width)
    let height = cast(u32, image.height)
    let cb     = ref planes[1]
    let dx     = cb.dx
    let dy     = cb.dy
    let padX   = imageX0 % dx
    let padY   = imageY0 % dy
    let stride = planes.count
    var scales:  [4] OutputScale
    var inverse: [3] f64
    for ref plane, c in planes
    {
        let precision = plane.plane.precision
        scales[c] = {1_s64 << (precision - 1), (1_u32 << precision) - 1, TargetMax}
        if c < 3
        {
            inverse[c] = 1.0 / cast(f64, scales[c].range)
        }
    }

    let missing = mixedSyccOffsets(0, 0)
    for y in height
    {
        try Jpg.checkDecodeCancellation()
        let target = image.pixels.toSlice()[cast(u64, height - 1 - y) * cast(u64, image.rowStride) to]
        let row    = cast(u64, y) * width
        let chroma = y >= padY ? cast(u64, (y - padY) / dy) * cb.width : 0_u64
        let pad    = y >= padY ? padX : width
        var at:    u64
        var color  = missing
        for x in width
        {
            if x >= pad and not ((x - pad) & (dx - 1))
            {
                let c = chroma + (x - pad) / dx
                let u = (try syccSample(ref cb.plane, c, scales[1])) + scales[1].midpoint
                let v = (try syccSample(ref planes[2].plane, c, scales[2])) + scales[2].midpoint
                color = mixedSyccOffsets(cast(f64, u) * inverse[1], cast(f64, v) * inverse[2])
            }

            let level = (try syccSample(ref planes[0].plane, row + x, scales[0])) + scales[0].midpoint
            let luma  = cast(f64, level) * inverse[0]
            for c in 3_u32
            {
                let normalized = Math.clamp(luma + color[c], 0.0_f64, 1.0_f64)
                Slice.storeAt(target, (at + c) * #sizeof(T), cast(T, Math.floor(normalized * cast(f64, TargetMax) + 0.5)))
            }

            at += stride
        }

        if stride == 4
        {
            try writePlaneRow!{T}(target[3 * #sizeof(T) to], row, width, stride, ref planes[3].plane, scales[3])
        }
    }
}

// The caller orders the components Y, Cb, Cr and, if present, full-resolution alpha.
// Output plane geometry is in component units, while image origin is on the reference grid.
internal func writeSyccImage(image: *Image, planes: [..] const SyccPlane, imageX0, imageY0: u32) fail
{
    if planes.count < 3 or planes.count > 4
    {
        fail UnsupportedFormatError{"JPEG 2000 sYCC requires three color planes and optional alpha"}
    }

    let cb = ref planes[1]
    let cr = ref planes[2]
    if (cb.dx != 1 and cb.dx != 2) or
       (cb.dy != 1 and cb.dy != 2) or
       (cb.dx == 1 and cb.dy != 1) or
       cb.dx != cr.dx or
       cb.dy != cr.dy
    {
        fail UnsupportedFormatError{"JPEG 2000 sYCC supports 4:4:4, 4:2:2 and 4:2:0 sampling"}
    }

    var formats: [4] OutputPlane
    for ref plane, channel in planes
    {
        formats[channel].precision = plane.plane.precision
        if (channel == 0 or channel == 3) and (plane.dx != 1 or plane.dy != 1)
        {
            fail UnsupportedFormatError{"JPEG 2000 sYCC needs full-resolution luma and alpha"}
        }
    }

    let format = try outputFormat(formats[until planes.count])
    if not image.isValid() or image.pixelFormat != format
    {
        fail InvalidFormatError{"JPEG 2000 sYCC output has invalid pixel storage"}
    }

    for ref plane in planes
    {
        try checkSyccPlane(plane, imageX0, imageY0, cast(u32, image.width), cast(u32, image.height))
    }

    let mixed = cb.plane.precision != planes[0].plane.precision or cr.plane.precision != planes[0].plane.precision
    let wide  = format.bitsPerPixel() / planes.count > 8
    if mixed
    {
        if wide
        {
            try writeMixedSyccRows!{u16}(image, planes, imageX0, imageY0)
        }
        else
        {
            try writeMixedSyccRows!{u8}(image, planes, imageX0, imageY0)
        }
    }
    else if wide
    {
        try writeSyccRows!{u16}(image, planes, imageX0, imageY0)
    }
    else
    {
        try writeSyccRows!{u8}(image, planes, imageX0, imageY0)
    }
}
