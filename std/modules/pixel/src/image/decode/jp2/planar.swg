#global #[Swag.StrictSafety]
//! Format: raw high-throughput JPEG 2000 codestreams that hold rasters of any count and depth.
//! Role: Restores the samples of such rasters for containers that store them, as OpenEXR does.
//

#global namespace Jp2

using Core, Core.Errors

// Where the little-endian samples of one component go.
internal struct PlaneTarget
{
    output:        [..] u8 // Holds every row that the other fields describe.
    stride:        u64     // Bytes between rows.
    sampleBytes:   u64     // Two or four.
    width, height: u64
}

// Converts a lossy sample of the given size to the bits that the container stores.
internal alias LossyConversion = func(s32, u64)->u32

private struct PlanarRaster
{
    width:  u64     // The codestream can be wider than the target.
    narrow: Array!{s32}
    wide:   Array!{s64}     // Used instead of `narrow` for samples above 16 bits.
    lossy:  Array!{f32}     // Used by the irreversible wavelet for any depth.
}

// Lossy coding repeats the last column and row until every wavelet level has an odd size.
private func paddedLength(length, levels: u32)->u64
{
    const MaxPaddedLevels = 5_u32
    if levels > MaxPaddedLevels
    {
        return 0
    }

    let period = 1_u64 << levels
    return cast(u64, length) + (period + 1 - length % period) % period
}

private func checkPlanes(stream: *const Stream, width, height: u32, targets: [..] const PlaneTarget, lossy: bool) fail
{
    let geometry = ref stream.geometry
    let coding   = ref stream.coding
    let canvas   = geometry.canvas
    if geometry.count != targets.count
    {
        fail InvalidFormatError{"JPEG 2000 component count does not match its container"}
    }

    if geometry.tilesX != 1 or geometry.tilesY != 1 or canvas.x0 or canvas.y0
    {
        fail UnsupportedFormatError{"JPEG 2000 rasters need one tile at the origin"}
    }

    let padded = canvas.width() != width or canvas.height() != height
    if padded and
       (coding.reversible or
        canvas.width() != paddedLength(width, coding.levels) or
        canvas.height() != paddedLength(height, coding.levels))
    {
        fail InvalidFormatError{"JPEG 2000 canvas does not match its container"}
    }

    for c in geometry.count
    {
        let target = ref targets[c]
        let bounds = geometry.componentBounds(canvas, c)
        if geometry.precisions[c] != target.sampleBytes * 8 or
           (padded ? (geometry.samplingX[c] != 1 or
                      geometry.samplingY[c] != 1 or
                      target.width != width or
                      target.height != height) :
            (bounds.width() != target.width or bounds.height() != target.height))
        {
            fail InvalidFormatError{"JPEG 2000 component does not match its container"}
        }

        let transform = stream.transformOf[c]
        if stream.codings[c].reversible ? transform != NoTransform and stream.transforms[transform].points.count : not lossy
        {
            fail UnsupportedFormatError{"JPEG 2000 component needs another wavelet"}
        }
    }

    if not coding.multipleComponent
    {
        return
    }

    for c in 1_u32 to 2
    {
        if targets[0].width != targets[c].width or
           targets[0].height != targets[c].height or
           targets[0].sampleBytes != targets[c].sampleBytes or
           stream.codings[0].reversible != stream.codings[c].reversible
        {
            fail InvalidFormatError{"JPEG 2000 color transform needs three matching components"}
        }
    }
}

// Inverts the reversible color transform of the first three components.
internal func restoreColors!{T}(luma, blueDifference, redDifference: [..] T)
{
    for index in luma.count
    {
        let cb    = blueDifference[index]
        let cr    = redDifference[index]
        let green = luma[index] - #wrap ((cb + #wrap cr) >> 2)
        luma[index] = cr + #wrap green
        blueDifference[index] = green
        redDifference[index]  = cb + #wrap green
    }
}

// Inverts the irreversible color transform of the first three components.
internal func restoreLossyColors(luma, blueDifference, redDifference: [..] f32)
{
    for index in luma.count
    {
        let y  = luma[index]
        let cb = blueDifference[index]
        let cr = redDifference[index]
        luma[index] = y + 1.402 * cr
        blueDifference[index] = y - 0.344136286 * cb - 0.714136286 * cr
        redDifference[index]  = y + 1.772 * cb
    }
}

#[Swag.Inline]
private func storeSample!{Stored}(output: [..] u8, at: u64, value: s64, complement: bool)
{
    const Magnitude = cast(Stored, (1_u64 << (#sizeof(Stored) * 8 - 1)) - 1)
    let sample = cast #wrap(Stored, value)
    let stored = Math.nativeToLittleEndian(complement and value < 0 ? sample ^ Magnitude : sample)
    Slice.storeAt(output, at, stored)
}

private func writeRaster!{T, Stored}(samples: [..] const T, rowSamples: u64, target: *const PlaneTarget, offset: s64, complement: bool)
{
    for y in target.height
    {
        let input  = samples[y * rowSamples until y * rowSamples + target.width]
        let output = target.output[y * target.stride to]
        for x in target.width
        {
            storeSample!{Stored}(output, x * #sizeof(Stored), input[x] + #wrap offset, complement)
        }
    }
}

// Interpolates between the two points around a normalized sample.
#[Swag.Inline]
private func lookUp(transform: *const PointTransform, sample: f32)->f32
{
    let points   = transform.points.toSlice()
    let last     = points.count - 1
    let clamped  = Math.clamp(sample, transform.minimum, transform.maximum)
    let position = (clamped - transform.minimum) / (transform.maximum - transform.minimum) * cast(f32, last)
    let index    = Math.min(cast(u64, position), last - 1)
    return points[index] + (position - cast(f32, index)) * (points[index + 1] - points[index])
}

private func writeLossyRaster!{Stored}(raster: *const PlanarRaster, target: *const PlaneTarget, signed: bool, transform: maybe *const PointTransform, convert: maybe LossyConversion)
{
    const Bits = #sizeof(Stored) * 8
    let full       = cast(f64, 1_u64 << Bits)
    let half       = cast(f64, 1_u64 << (Bits - 1))
    let lowest     = signed ? -half : 0.0
    let highest    = (signed ? half : full) - 1
    let normalize  = cast(f32, 1.0 / full)
    let complement = transform and transform.complement and signed
    let samples    = raster.lossy.toSlice()
    for y in target.height
    {
        let input  = samples[y * raster.width until y * raster.width + target.width]
        let output = target.output[y * target.stride to]
        for x in target.width
        {
            // Samples span one unit around zero until here, and start from zero in the lookup.
            var value = input[x] * normalize + 0.5
            if not Math.isFinite(value)
            {
                value = 0.5
            }

            if transform and transform.points.count
            {
                value = lookUp(transform, value)
            }

            let integer = cast(f64, value) * full - (signed ? half : 0.0)
            let rounded = cast(s64, Math.clamp(Math.round(integer), lowest, highest))
            let place   = x * #sizeof(Stored)
            if not convert
            {
                storeSample!{Stored}(output, place, rounded, complement)
                continue
            }

            // An early file has no lookup, but the format does not exclude a complement.
            let ordered = complement and rounded < 0 ? rounded ^ cast(s64, half - 1) : rounded
            storeSample!{Stored}(output, place, convert(cast #wrap(s32, ordered), target.sampleBytes), false)
        }
    }
}

// Decodes every component of a raw codestream into the target with the same index.
//
// The codestream must describe the rasters that the container announces, over a reference grid of
// `width` by `height`: any count and sampling, 16 or 32 bits per sample, one tile and
// high-throughput blocks. Reversible components are exact. Irreversible ones need `lossy`, can be
// padded to the right and below, and go through `convertLossy` when it is not null.
internal func decodePlanes(bytes: [..] const u8, width, height: u32, targets: [..] const PlaneTarget, lossy = false, convertLossy: maybe LossyConversion = null) fail
{
    let stream = try readPlanarStream(bytes)
    try checkPlanes(ref stream, width, height, targets, lossy)
    let parts = try readTileParts(ref stream)
    if parts[0].hasParameters
    {
        fail UnsupportedFormatError{"JPEG 2000 rasters need every coding parameter in the main header"}
    }

    let coding   = ref stream.coding
    let geometry = ref stream.geometry
    let tile     = try readTilePackets(ref stream, 0, ref parts[0], 0)
    var rasters: Array!{PlanarRaster}
    rasters.resize(targets.count)
    for ref raster, index in rasters
    {
        let c         = cast(u32, index)
        let component = ref tile.components[c]
        let bounds    = geometry.componentBounds(geometry.canvas, c)
        let samples   = cast(u64, bounds.width()) * bounds.height()
        raster.width = bounds.width()
        if not stream.codings[c].reversible
        {
            raster.lossy.resize(samples)
            try reconstructComponent!{f32}(raster.lossy.toSlice(), component, bounds, ref stream.codings[c], stream.codings[c].levels)
        }
        else if targets[c].sampleBytes == 2
        {
            raster.narrow.resize(samples)
            try reconstructComponent!{s32}(raster.narrow.toSlice(), component, bounds, ref stream.codings[c], stream.codings[c].levels)
        }
        else
        {
            raster.wide.resize(samples)
            try reconstructComponent!{s64}(raster.wide.toSlice(), component, bounds, ref stream.codings[c], stream.codings[c].levels)
        }
    }

    if coding.multipleComponent
    {
        // Matching components use the same buffer, and the others are empty.
        restoreColors!{s32}(rasters[0].narrow.toSlice(), rasters[1].narrow.toSlice(), rasters[2].narrow.toSlice())
        restoreColors!{s64}(rasters[0].wide.toSlice(), rasters[1].wide.toSlice(), rasters[2].wide.toSlice())
        restoreLossyColors(rasters[0].lossy.toSlice(), rasters[1].lossy.toSlice(), rasters[2].lossy.toSlice())
    }

    for ref raster, index in rasters
    {
        let target = ref targets[index]
        let signed = geometry.signedSamples[index]
        let which  = stream.transformOf[index]
        let transform: maybe *const PointTransform = which == NoTransform ? null : ref stream.transforms[which]
        if not stream.codings[index].reversible
        {
            if target.sampleBytes == 2
            {
                writeLossyRaster!{u16}(raster, target, signed, transform, convertLossy)
            }
            else
            {
                writeLossyRaster!{u32}(raster, target, signed, transform, convertLossy)
            }

            continue
        }

        let complement = transform and transform.complement and signed
        let offset     = signed ? 0_s64 : 1_s64 << (geometry.precisions[index] - 1)
        if target.sampleBytes == 2
        {
            writeRaster!{s32, u16}(raster.narrow.toSlice(), raster.width, target, offset, complement)
        }
        else
        {
            writeRaster!{s64, u32}(raster.wide.toSlice(), raster.width, target, offset, complement)
        }
    }
}
