//! Format: JPEG 2000 components with their own sampling or wavelet.
//! Role: Assembles the components of every tile and extends their samples to the pixels they cover.
//

#global #[Swag.StrictSafety]
#global namespace Jp2

using Core, Core.Errors

private struct ComponentPlane
{
    bounds:  Rect
    samples: Array!{s32}     // Centered at zero, as the tiles are.
}

private func storeTile!{Sample}(plane: *ComponentPlane, bounds: Rect, source: [..] const Sample, precision: u32) fail
{
    let width = cast(u64, bounds.width())
    let scale = OutputScale{midpoint: 1_s64 << (precision - 1)}
    for y in cast(u64, bounds.height())
    {
        let row    = source[y * width until y * width + width]
        let first  = cast(u64, bounds.y0 - plane.bounds.y0 + y) * plane.bounds.width() + (bounds.x0 - plane.bounds.x0)
        let target = plane.samples.toSlice()[first until first + width]
        for x in width
        {
            #static if Sample == s32
            {
                target[x] = row[x]
            }
            else
            {
                target[x] = cast(s32, try scale.roundedReal(row[x]))
            }
        }
    }
}

private func reconstructSampledTile(planes: [..] ComponentPlane, stream: *const Stream, index: u32, part: *const TileData, reduction: u32) fail
{
    let geometry   = ref stream.geometry
    let parameters = part.parametersOf(stream)
    let tile       = try readTilePackets(stream, index, part, reduction)
    var bounds:   [4] Rect
    var integers: [4] Array!{s32}
    var reals:    [4] Array!{f32}
    for c in geometry.count
    {
        bounds[c] = resolutionBounds(geometry.componentBounds(tile.bounds, c), reduction)
        let area      = cast(u64, bounds[c].width()) * bounds[c].height()
        let coding    = ref parameters.codings[c]
        let component = ref tile.components[c]
        let levels    = coding.levels - reduction
        if not area
        {
            continue
        }

        if coding.reversible
        {
            integers[c].resize(area)
            try reconstructComponent!{s32}(integers[c].toSlice(), component, bounds[c], coding, levels, true)
        }
        else
        {
            reals[c].resize(area)
            try reconstructComponent!{f32}(reals[c].toSlice(), component, bounds[c], coding, levels, true)
        }
    }

    if parameters.coding.multipleComponent
    {
        // The three components share their sampling and wavelet, and one group is empty.
        restoreColors!{s32}(integers[0].toSlice(), integers[1].toSlice(), integers[2].toSlice())
        restoreLossyColors(reals[0].toSlice(), reals[1].toSlice(), reals[2].toSlice())
    }

    for c in geometry.count
    {
        if parameters.codings[c].reversible
        {
            try storeTile!{s32}(ref planes[c], bounds[c], integers[c].toSlice(), geometry.precisions[c])
        }
        else
        {
            try storeTile!{f32}(ref planes[c], bounds[c], reals[c].toSlice(), geometry.precisions[c])
        }
    }
}

// Repeats the samples of a component over the pixels of the image.
private func extendPlane(plane: *const ComponentPlane, image: Rect, dx, dy: u32)->Array!{s32}
{
    let bounds = plane.bounds
    let width  = cast(u64, image.width())
    var result: #returntype
    result.resize(width * image.height())
    if not bounds.width() or not bounds.height()
    {
        return result
    }

    let samples = plane.samples.toSlice()
    for y in image.height()
    {
        // The first pixels can precede the first sample, which then covers them.
        let sourceY = Math.clamp((image.y0 + y) / dy, bounds.y0, bounds.y1 - 1) - bounds.y0
        let row     = samples[cast(u64, sourceY) * bounds.width() to]
        let target  = result.toSlice()[cast(u64, y) * width until cast(u64, y) * width + width]
        for x in width
        {
            target[x] = row[Math.clamp((image.x0 + cast(u32, x)) / dx, bounds.x0, bounds.x1 - 1) - bounds.x0]
        }
    }

    return result
}

// Decodes an image whose components differ in sampling, or whose color conversion needs them to
// share one wavelet when they do not.
internal func reconstructSampled(image: *Image, stream: *const Stream, parts: [..] const TileData, reduction: u32) fail
{
    let geometry = ref stream.geometry
    var planes: [4] ComponentPlane
    for c in geometry.count
    {
        let bounds = resolutionBounds(geometry.componentBounds(geometry.canvas, c), reduction)
        planes[c].bounds = bounds
        planes[c].samples.resize(cast(u64, bounds.width()) * bounds.height())
    }

    for ref part, index in parts
    {
        try reconstructSampledTile(planes[until geometry.count], stream, cast(u32, index), part, reduction)
    }

    let canvas = resolutionBounds(geometry.imageBounds(), reduction)
    let direct = stream.sycc and hasSyccSampling(stream)
    var extended:   [4] Array!{s32}
    var outputs:    [4] OutputPlane
    var syccPlanes: [4] SyccPlane

    // Every array is made before a view of one is taken: an assignment ends what the array had.
    for channel in stream.channelCount
    {
        let c  = stream.channels[channel]
        let dx = geometry.samplingX[c] / geometry.stepX
        let dy = geometry.samplingY[c] / geometry.stepY
        if not direct and (dx != 1 or dy != 1)
        {
            extended[channel] = extendPlane(ref planes[c], canvas, dx, dy)
        }
    }

    for channel in stream.channelCount
    {
        let c     = stream.channels[channel]
        let dx    = geometry.samplingX[c] / geometry.stepX
        let dy    = geometry.samplingY[c] / geometry.stepY
        let plane = ref planes[c]
        outputs[channel].precision = geometry.precisions[c]
        if direct or (dx == 1 and dy == 1)
        {
            let bounds = plane.bounds
            outputs[channel].samples53 = plane.samples.toSlice()
            syccPlanes[channel]        = {outputs[channel], bounds.x0, bounds.y0, bounds.width(), bounds.height(), dx, dy}
        }
        else
        {
            outputs[channel].samples53 = extended[channel].toSlice()
            syccPlanes[channel]        = {outputs[channel], canvas.x0, canvas.y0, canvas.width(), canvas.height(), 1, 1}
        }
    }

    let count = stream.channelCount
    if stream.sycc
    {
        try writeSyccImage(image, syccPlanes[until count], canvas.x0, canvas.y0)
    }
    else if stream.palette.entries
    {
        try writeMappedTile(image, outputs[until count], stream, 0, 0, canvas.width(), canvas.height())
    }
    else
    {
        try writeReconstructedTile(image, outputs[until count], .None, 0, 0, canvas.width(), canvas.height(), true)
    }
}
