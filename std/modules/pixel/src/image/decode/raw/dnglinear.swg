//! Format: Three-plane, companded LinearRaw DNG with a local gain profile.
//! Role: Develops a half-size sRGB preview directly from independent lossless JPEG tiles.

#global namespace Raw
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

private struct DngProfileGainTable
{
    rows, columns, entries:         u32
    stepY, stepX, originY, originX: f32
    weights:                        [5] f32
    values:                         Array!{f32}
}

private struct DngLinearAxisSample
{
    pixel, first, next: u32
    fraction: f32
}

// What the tasks that decode the tiles share.
private struct DngLinearAxes
{
    #[Swag.View]
    bytes: [..] const u8

    #[Swag.View]
    x, y: [..] const DngLinearAxisSample
}

private struct DngLinearTransform
{
    red, green, blue: Math.Simd.F32x4
}

private func prepareLinearTransform(matrix: *const Math.Matrix3x3)->DngLinearTransform
{
    using Math.Simd

    // Repeat the red lane so each horizontal extrema operation sees exactly RGB.
    return {cast(F32x4, [matrix.m[0, 0], matrix.m[0, 1], matrix.m[0, 2], matrix.m[0, 0]]),
            cast(F32x4, [matrix.m[1, 0], matrix.m[1, 1], matrix.m[1, 2], matrix.m[1, 0]]),
            cast(F32x4, [matrix.m[2, 0], matrix.m[2, 1], matrix.m[2, 2], matrix.m[2, 0]])}
}

private impl DngLinearTransform
{
    #[Swag.Inline]
    mtd const apply(red, green, blue: f32)->Math.Simd.F32x4
    {
        using Math.Simd

        return .red * splat(red) + .green * splat(green) + .blue * splat(blue)
    }
}

private func prepareLinearAxis(extent, outputCount, step, gridCount, tableStride: u32, gridStep, gridOrigin: f32)->Array!{DngLinearAxisSample}
{
    var result: #returntype
    result.resize(outputCount)
    let inverse = 1.0 / cast(f32, extent)
    let half    = extent / 2
    for index in outputCount
    {
        let start    = index * step
        let pixel    = 2 * (start + Math.min(step, half - start) / 2) + 1
        let location = (cast(f32, pixel) + 0.5) * inverse
        let grid     = Math.clamp(location * gridStep - gridOrigin, 0, cast(f32, gridCount - 1))
        let first    = cast(u32, grid)
        let next     = Math.min(first + 1, gridCount - 1)
        result[index] = {pixel, first * tableStride, next * tableStride, grid - cast(f32, first)}
    }

    return #move result
}

private func firstLinearAxisSample(axis: [..] const DngLinearAxisSample, pixel: u32)->u32
{
    var first: u32
    var last = cast(u32, axis.count)
    while first < last
    {
        let middle = first + (last - first) / 2
        if axis[middle].pixel < pixel
        {
            first = middle + 1
        }
        else
        {
            last = middle
        }
    }

    return first
}

private func readProfileGainDouble(field: DngSensorField, offset: u64)->f64
{
    let first  = cast(u64, field.reader.read32(field.data + offset))
    let second = cast(u64, field.reader.read32(field.data + offset + 4))
    return cast #bit (f64, field.reader.littleEndian ? (second << 32 | first) : (first << 32 | second))
}

private func readDngProfileGainTable(field: DngSensorField)->DngProfileGainTable fail
{
    if field.kind != 7 or field.count < 64
    {
        fail UnsupportedFormatError{"DNG LinearRaw preview needs a profile gain table"}
    }

    let reader = field.reader
    let at     = field.data
    var result: #returntype
    result.rows    = reader.read32(at)
    result.columns = reader.read32(at + 4)
    result.entries = reader.read32(at + 40)
    if not result.rows or
       not result.columns or
       result.entries < 2 or
       result.rows > 256 or
       result.columns > 256 or
       result.entries > 4096
    {
        fail UnsupportedFormatError{"DNG profile gain table dimensions are outside the preview range"}
    }

    let count = cast(u64, result.rows) * result.columns * result.entries
    if count > 65_536 or field.count != 64 + count * 4
    {
        fail InvalidFormatError{"DNG profile gain table size does not match its dimensions"}
    }

    let spacingY = readProfileGainDouble(field, 8)
    let spacingX = readProfileGainDouble(field, 16)
    let originY  = readProfileGainDouble(field, 24)
    let originX  = readProfileGainDouble(field, 32)
    if not Math.isFinite(spacingY) or
       not Math.isFinite(spacingX) or
       not Math.isFinite(originY) or
       not Math.isFinite(originX) or
       Math.min(spacingY, spacingX) < 0.000000001 or
       Math.max(spacingY, spacingX) > 1024 or
       Math.max(Math.abs(originY), Math.abs(originX)) > 1024
    {
        fail UnsupportedFormatError{"DNG profile gain table coordinates are outside the preview range"}
    }

    result.stepY   = cast(f32, 1.0 / spacingY)
    result.stepX   = cast(f32, 1.0 / spacingX)
    result.originY = cast(f32, originY / spacingY)
    result.originX = cast(f32, originX / spacingX)
    for index in 5_u32
    {
        let weight = cast #bit (f32, reader.read32(at + 44 + 4 * index))
        if not Math.isFinite(weight) or Math.abs(weight) > 64
        {
            fail UnsupportedFormatError{"DNG profile gain table weight is outside the preview range"}
        }

        result.weights[index] = weight
    }

    result.values.resize(count)
    for index in count
    {
        let value = cast #bit (f32, reader.read32(at + 64 + 4 * index))
        if not Math.isFinite(value) or value < 0 or value > 1024
        {
            fail UnsupportedFormatError{"DNG profile gain table value is outside the preview range"}
        }

        result.values[index] = value
    }

    return #move result
}

private impl DngProfileGainTable
{
    #[Swag.Inline]
    mtd const sample(base, first, next: u32, fraction: f32)->f32
    {
        return Math.lerp(.values[base + first], .values[base + next], fraction)
    }

    #[Swag.Inline]
    mtd const gain(color: Math.Simd.F32x4, x, y: *const DngLinearAxisSample, exposure: f32)->f32
    {
        let low        = Math.Simd.minimum(color)
        let high       = Math.Simd.maximum(color)
        let luma       = color[0] * .weights[0] + color[1] * .weights[1] + color[2] * .weights[2] + low * .weights[3] + high * .weights[4]
        let level      = Math.min(Math.saturate(luma * exposure) * cast(f32, .entries), cast(f32, .entries - 1))
        let first      = cast(u32, level)
        let next       = Math.min(first + 1, .entries - 1)
        let zf         = level - cast(f32, first)
        let topLeft    = .sample(y.first + x.first, first, next, zf)
        let topRight   = .sample(y.first + x.next, first, next, zf)
        let lowerLeft  = .sample(y.next + x.first, first, next, zf)
        let lowerRight = .sample(y.next + x.next, first, next, zf)
        return Math.lerp(Math.lerp(topLeft, topRight, x.fraction), Math.lerp(lowerLeft, lowerRight, x.fraction), y.fraction)
    }
}

internal struct DngLinearPreview
{
    width, height:     u32
    blocks:            DngSensorBlocks
    color:             DngColorProfile
    toWorking, toSrgb: DngLinearTransform
    gain:              DngProfileGainTable
    linearization:     Array!{f32}
    exposureSlope, exposureShoulder: f32
}

private func checkLinearDngLevels(field: DngSensorField, expected: f32) fail
{
    if field.count != 3
    {
        fail UnsupportedFormatError{"DNG LinearRaw preview needs an explicit level for each plane"}
    }

    for index in 3_u32
    {
        if try field.readNumber(index) != expected
        {
            fail UnsupportedFormatError{"DNG LinearRaw levels are outside the companded preview range"}
        }
    }
}

internal func inspectDngLinearPreview(reader: *const Reader, profileDirectory, sensorDirectory: u32)->DngLinearPreview fail
{
    let profile = try DngSensorIfd.open(reader, profileDirectory)
    let sensor  = try DngSensorIfd.open(reader, sensorDirectory)
    if try sensor.integer(254) or
       try sensor.integer(262) != 34892 or
       try sensor.integer(259) != 7 or
       try sensor.integer(277) != 3 or
       try sensor.integer(284, 1) != 1 or
       try sensor.integer(266, 1) != 1 or
       try sensor.integer(339, 1) != 1
    {
        fail UnsupportedFormatError{"DNG LinearRaw preview needs tiled chunky unsigned RGB lossless JPEG"}
    }

    const Excluded = [273_u32, 279, 50713, 50715, 50716, 50718, 50719, 50720, 50829, 50974, 50975, 51008, 51009, 51022, 52547]
    for tag in Excluded
    {
        if (try sensor.field(tag)).kind
        {
            fail UnsupportedFormatError{"DNG LinearRaw layout or processing is outside the preview reader"}
        }
    }

    const ExcludedProfile = [52539_u32, 52543, 52544, 52549, 52551]
    for tag in ExcludedProfile
    {
        if (try sensor.field(tag)).kind or (try profile.field(tag)).kind
        {
            fail UnsupportedFormatError{"DNG LinearRaw profile is outside the preview reader"}
        }
    }

    let bits = try sensor.field(258)
    if bits.kind != 3 or
       bits.count != 3 or
       try bits.readInteger(0) != 12 or
       try bits.readInteger(1) != 12 or
       try bits.readInteger(2) != 12
    {
        fail UnsupportedFormatError{"DNG LinearRaw preview needs three 12-bit sample planes"}
    }

    try checkLinearDngLevels(try sensor.field(50714), 0)
    try checkLinearDngLevels(try sensor.field(50717), 65535)
    let blackRender  = try sensor.integer(51110)
    let profileBlack = try profile.integer(51110)
    if blackRender > 1 or profileBlack > 1 or not (blackRender or profileBlack)
    {
        fail UnsupportedFormatError{"DNG LinearRaw preview needs a profile with no default black adjustment"}
    }

    var result: #returntype
    result.width  = try sensor.integer(256)
    result.height = try sensor.integer(257)
    if not result.width or
       not result.height or
       result.width & 1 or
       result.height & 1 or
       result.width > Swag.S32.Max or
       result.height > Swag.S32.Max
    {
        fail UnsupportedFormatError{"DNG LinearRaw preview needs even image dimensions"}
    }

    let offsets = try sensor.field(324)
    let lengths = try sensor.field(325)
    result.blocks = try readDngSensorTiles(reader, ref sensor, offsets, lengths, result.width, result.height, 7, 12)
    if result.blocks.tileWidth & 1 or result.blocks.rows & 1 or result.blocks.tileWidth > 65_535
    {
        fail UnsupportedFormatError{"DNG LinearRaw preview needs even lossless JPEG tile dimensions"}
    }

    let linearization = try sensor.field(50712)
    if linearization.kind != 3 or linearization.count != 4096
    {
        fail UnsupportedFormatError{"DNG LinearRaw preview needs a 12-bit linearization table"}
    }

    result.linearization.resize(linearization.count)
    for index in linearization.count
    {
        result.linearization[index] = cast(f32, try linearization.readInteger(index)) * (1.0 / 65535.0)
    }

    discard try dngCameraToSrgb(ref profile, ref result.color)
    if not result.color.toneRamp.count or result.color.hueSatMap.count
    {
        fail UnsupportedFormatError{"DNG LinearRaw preview needs a tone curve and no hue and saturation map"}
    }

    result.gain             = try readDngProfileGainTable(try sensor.field(52525))
    result.toWorking        = prepareLinearTransform(ref result.color.toWorking)
    result.toSrgb           = prepareLinearTransform(ref result.color.toSrgb)
    result.exposureSlope    = Math.min(result.color.gain, 1)
    result.exposureShoulder = (1 - result.exposureSlope) / (0.75 * 0.75)
    return #move result
}

private impl DngLinearPreview
{
    #[Swag.Inline]
    mtd const tone(value: f32)->f32
    {
        let shoulder = Math.max(value - 0.25, 0)
        return .color.tone(value * .exposureSlope + shoulder * shoulder * .exposureShoulder)
    }

    #[Swag.Inline]
    mtd const display(red, green, blue: f32, x, y: *const DngLinearAxisSample)->Math.Simd.F32x4
    {
        using Math.Simd

        var rgb = Math.saturate(.toWorking.apply(Math.min(red, .color.cameraWhite.x),
                                                 Math.min(green, .color.cameraWhite.y),
                                                 Math.min(blue, .color.cameraWhite.z)))
        rgb = Math.saturate(rgb * splat(.gain.gain(rgb, x, y, .color.gain) * Math.max(.color.gain, 1)))

        // The middle channel keeps its position between the two tone-mapped extrema.
        let high = maximum(rgb)
        let low  = minimum(rgb)
        let dark = .tone(low)
        if high > low
        {
            rgb = (rgb - splat(low)) * splat((.tone(high) - dark) / (high - low)) + splat(dark)
        }
        else
        {
            rgb = splat(dark)
        }

        return .toSrgb.apply(rgb[0], rgb[1], rgb[2])
    }

    // Returns the bytes of the image that each tile fills. The picture is stored from the bottom, and a reduced one can skip a tile.
    mtd const tilePlaces(axes: *const DngLinearAxes)->Array!{Swag.Rect2}
    {
        let tileWidth  = .blocks.tileWidth
        let tileHeight = .blocks.rows
        let height     = cast(u32, axes.y.count)
        var result: #returntype
        result.reserve(.blocks.ranges.count)
        for index in cast(u32, .blocks.ranges.count)
        {
            let left        = index % .blocks.tilesAcross * tileWidth
            let top         = index / .blocks.tilesAcross * tileHeight
            let firstColumn = firstLinearAxisSample(axes.x, left)
            let endColumn   = firstLinearAxisSample(axes.x, left + tileWidth)
            let firstRow    = firstLinearAxisSample(axes.y, top)
            let endRow      = firstLinearAxisSample(axes.y, top + tileHeight)
            result.add({firstColumn * 3, height - endRow, (endColumn - firstColumn) * 3, endRow - firstRow})
        }

        return #move result
    }

    mtd const renderTiles(run: Swag.RectRun!{u8}, axes: *const DngLinearAxes) fail
    {
        let bytes       = axes.bytes
        let xAxis       = axes.x
        let yAxis       = axes.y
        let tileWidth   = .blocks.tileWidth
        let tileHeight  = .blocks.rows
        let tileSamples = cast(u64, tileWidth) * tileHeight * 3
        var tile: Array!{u16}
        tile.resize(tileSamples)
        let samples = tile.toSlice()
        for turn in run.count()
        {
            let output = run[turn]
            if not output.count()
            {
                continue
            }

            let index       = cast(u32, run.first() + turn)
            let left        = index % .blocks.tilesAcross * tileWidth
            let top         = index / .blocks.tilesAcross * tileHeight
            let firstColumn = firstLinearAxisSample(xAxis, left)
            let endColumn   = firstColumn + cast(u32, output.width() / 3)
            let firstRow    = firstLinearAxisSample(yAxis, top)
            let endRow      = firstRow + cast(u32, output.count())
            let range       = .blocks.ranges[index]
            try decodeDngLosslessJpegRgbInto(samples, bytes[range.offset until range.offset + range.length], 12, tileWidth, tileHeight)
            for row in firstRow until endRow
            {
                try Jpg.checkDecodeCancellation()
                let y      = ref yAxis[row]
                let target = output[endRow - 1 - row]
                let source = samples[cast(u64, y.pixel - top) * tileWidth * 3 until cast(u64, y.pixel - top + 1) * tileWidth * 3]
                for column in firstColumn until endColumn
                {
                    let x       = ref xAxis[column]
                    let place   = cast(u64, column - firstColumn) * 3
                    let first   = cast(u64, x.pixel - left) * 3
                    let sample  = source[first until first + 3]
                    let color   = .display(.linearization[sample[0]], .linearization[sample[1]], .linearization[sample[2]], x, y)
                    let indices = dngDisplayIndices(color)
                    writeDngDisplayPixel(target[place until place + 3], indices[0], indices[1], indices[2])
                }
            }
        }
    }

    // Renders each tile to its rectangle of `pixels`, with one task for each lane.
    mtd const renderRaster(pixels: [..] u8, rowStride: u64, axes: *const DngLinearAxes, lanes: u32) fail
        where lends pixels
        where lends axes
        where lends me
    {
        let places = .tilePlaces(axes)
        let rects  = try placeRects(pixels, rowStride, places.toSlice(), "DNG LinearRaw tiles exceed the image or meet")

        if not rects.count()
        {
            return
        }

        var runs   = rects.runs(lanes)
        let own    = runs.take()
        let source = me
        var group: Swag.TaskGroup
        for _ in 1 until runs.count()
        {
            let run = runs.take()
            group.spawn(func|source, run, axes|() fail
            {
                try source.renderTiles(run, axes)
            })
        }

        var renderError: Swag.Error
        catch { try .renderTiles(own, axes) } into renderError
        {
            group.cancel()
            try renderError.raise()
        }

        try group.join()
    }
}

internal func decodeDngLinearPreview(bytes: [..] const u8, candidate: *const DngLinearPreview, options: DecodeOptions, rasterSide: u32 = 0)->Image fail
    where lends bytes
    where lends candidate
{
    let fullWidth  = candidate.width / 2
    let fullHeight = candidate.height / 2
    let step       = rasterSide ? Math.max(Math.max(fullWidth, fullHeight) / rasterSide, 1_u32) : 1_u32
    let width      = cast(s32, (fullWidth + step - 1) / step)
    let height     = cast(s32, (fullHeight + step - 1) / step)
    try options.checkImage(width, height, .RGB8)
    var result: #returntype
    result.init(width, height, .RGB8)
    if not options.decodePixels
    {
        return result
    }

    let tileBytes = cast(u64, candidate.blocks.tileWidth) * candidate.blocks.rows * 6
    var scratch   = Hardware.freeMemoryShare(16 * 1024 * 1024, 32)
    if options.maxDecodedBytes
    {
        let reserved = result.byteCount + (cast(u64, width) + cast(u64, height)) * #sizeof(DngLinearAxisSample)
        if reserved > options.maxDecodedBytes or tileBytes > options.maxDecodedBytes - reserved
        {
            fail UnsupportedFormatError{"DNG LinearRaw tiles exceed the decoded byte limit"}
        }

        scratch = Math.min(scratch, options.maxDecodedBytes - reserved)
    }

    result.allocPixels()
    let gain    = ref candidate.gain
    let columns = prepareLinearAxis(candidate.width, cast(u32, width), step, gain.columns, gain.entries, gain.stepX, gain.originX)
    let rows    = prepareLinearAxis(candidate.height, cast(u32, height), step, gain.rows, gain.entries * gain.columns, gain.stepY, gain.originY)
    var axes    = DngLinearAxes{bytes, columns.toSlice(), rows.toSlice()}
    let count   = cast(u32, candidate.blocks.ranges.count)
    var lanes   = 1_u32
    if count > 1 and candidate.width * cast(u64, candidate.height) >= 1_000_000
    {
        lanes = Math.max(1_u32, Math.min(count, Swag.workerCount(), cast(u32, Math.min(scratch / tileBytes, Swag.U32.Max))))
    }

    try candidate.renderRaster(result.pixels.toSlice(), cast(u64, result.rowStride), ref axes, lanes)
    return result
}
