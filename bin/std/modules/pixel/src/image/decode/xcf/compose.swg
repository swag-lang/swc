//! Composition of visible, clipped XCF raster layers.
#global namespace Xcf

using Swag, Core, Core.Errors

private struct Canvas
{
    pixels:        Array!{[4] f32}
    packed:        [*] u8
    width, height: u64
    linear:        bool
}

private struct Paint
{
    blend:        u32
    clipBackdrop: bool
    opacity:      f32
}

private func toLinear(value: f32)->f32
{
    return value <= 0.04045 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4)
}

private func toEncoded(value: f32)->f32
{
    return value <= 0.0031308 ? value * 12.92 : Math.pow(value, 1.0 / 2.4) * 1.055 - 0.055
}

private func makeProfile(linear: bool)->[256] f32
{
    var result: #returntype
    for value in 256
    {
        let normalized = cast(f32, value) / 255.0
        result[value] = linear ? toLinear(normalized) : toEncoded(normalized)
    }

    return result
}

private const SrgbToLinear = #run makeProfile(true)
private const LinearToSrgb = #run makeProfile(false)

#[Swag.Inline]
private func normalize(value: u8)->f32 => cast(f32, value) / 255.0

#[Swag.Inline]
private func sampleColor(value: u8, sourceLinear, targetLinear: bool)->f32
{
    if sourceLinear == targetLinear
    {
        return normalize(value)
    }

    return targetLinear ? SrgbToLinear[value] : LinearToSrgb[value]
}

#[Swag.Inline]
private func toByte(value: f32)->u8 => cast(u8, Math.round(Math.saturate(value) * 255.0))

// These are the boundaries at which a linear value rounds to the next sRGB byte.
private func makeSrgbThresholds()->[255] f32
{
    var result: #returntype
    for value in result.count
    {
        result[value] = toLinear((cast(f32, value) + 0.5) / 255.0)
    }

    return result
}

private const SrgbThresholds = #run makeSrgbThresholds()
private const SrgbBuckets    = 4096

private func makeSrgbBuckets()->[SrgbBuckets + 1] u8
{
    var result:  #returntype
    var current: u8
    for bucket in result.count
    {
        let value = cast(f32, bucket) / SrgbBuckets
        while current < 255 and value >= SrgbThresholds[current]
        {
            current += 1
        }

        result[bucket] = current
    }

    return result
}

private const SrgbBytes = #run makeSrgbBuckets()

#[Swag.Inline]
private func linearByte(value: f32)->u8
{
    let normalized = Math.saturate(value)
    let candidate  = SrgbBytes[cast(u32, normalized * SrgbBuckets)]

    // Even at black, a bucket contains at most one sRGB quantization boundary.
    return candidate < 255 and normalized >= SrgbThresholds[candidate] ? candidate + 1 : candidate
}

private impl Canvas
{
    mtd setSpace(linear: bool)
    {
        if .linear == linear
        {
            return
        }

        for &pixel in .pixels
        {
            for channel in 3
            {
                pixel[][channel] = linear ? toLinear(pixel[][channel]) : toEncoded(pixel[][channel])
            }
        }

        .linear = linear
    }
}

#[Swag.Inline]
private func readTileByte(tile: const *Tile, pixel, component: u64)->u8
{
    return tile.data[pixel * tile.pixelStride + component * tile.planeStride]
}

#[Swag.Inline]
private func readColor(tile: const *Tile, pixel: u64, kind: u32, layout: const *Layout)->[4] u8 fail
{
    let first = readTileByte(tile, pixel, 0)
    switch kind
    {
    case 0, 1:
        return [first, readTileByte(tile, pixel, 1), readTileByte(tile, pixel, 2), kind == 1 ? readTileByte(tile, pixel, 3) : 255]

    case 2, 3:
        return [first, first, first, kind == 3 ? readTileByte(tile, pixel, 1) : 255]

    default:
        if first >= layout.colors
        {
            fail InvalidFormatError{"XCF tile uses an absent colormap entry"}
        }

        let rgb = layout.palette[first]
        return [rgb[0], rgb[1], rgb[2], kind == 5 ? readTileByte(tile, pixel, 1) : 255]
    }
}

private func blendPixel(target: *[4] f32, values: [4] u8, mask: f32, paint: const *Paint, sourceLinear, targetLinear: bool)
{
    let coverage = normalize(values[3])
    let backdrop = target[][3]
    var weight, combined: f32
    if paint.blend
    {
        let overlap = Math.min(coverage, backdrop) * paint.opacity * mask
        if not overlap
        {
            return
        }

        weight   = overlap / (backdrop + (1 - backdrop) * overlap)
        combined = backdrop
    }
    else
    {
        let alpha = coverage * paint.opacity * mask
        if not alpha
        {
            return
        }

        combined = paint.clipBackdrop ? backdrop : alpha + backdrop - alpha * backdrop
        if not combined
        {
            return
        }

        weight = paint.clipBackdrop ? alpha : alpha / combined
    }

    if weight == 1 and not paint.blend
    {
        for channel in 3
        {
            target[][channel] = sampleColor(values[channel], sourceLinear, targetLinear)
        }

        target[][3] = combined
        return
    }

    let previous = 1 - weight
    for channel in 3
    {
        let source = sampleColor(values[channel], sourceLinear, targetLinear)
        let below  = target[][channel]
        var result = source
        switch paint.blend
        {
        case 3: result = source * below
        case 7: result = Math.saturate(below + source)
        case 8: result = Math.saturate(below - source)
        }

        target[][channel] = result * weight + below * previous
    }

    target[][3] = combined
}

// A sole unmasked layer at unit opacity can be reoriented and interleaved directly.
private func(HAS_ALPHA: bool) writePlanarRow(tile: const *Tile, pixel, width: u64, output: [*] u8)
{
    using Math.Simd
    let red   = tile.data.buffer + pixel
    let green = red + tile.planeStride
    let blue  = green + tile.planeStride
    let alpha = blue + tile.planeStride
    let zero  = splat(0_u8)
    var x: u64
    while width - x >= 16
    {
        let values = HAS_ALPHA ? load(alpha + x) : splat(255_u8)
        let absent = values == zero
        let r      = select(absent, zero, load(red + x))
        let g      = select(absent, zero, load(green + x))
        let b      = select(absent, zero, load(blue + x))
        PackedPixel.storeQuads16(output + x * 4, r, g, b, values)
        x += 16
    }

    for i in x until width
    {
        let coverage = HAS_ALPHA ? alpha[i] : 255_u8
        if coverage
        {
            let dest = output + i * 4
            dest[0] = red[i]
            dest[1] = green[i]
            dest[2] = blue[i]
            dest[3] = coverage
        }
    }
}

private func normalizeBytes()->[256] f32
{
    var result: #returntype
    for i in result.count
    {
        result[i] = cast(f32, i) / 255.0
    }

    return result
}

private const ByteSamples = #run normalizeBytes()

private func(HAS_ALPHA: bool) writeNormalPlanarFloatRow(tile: const *Tile, pixel, width: u64, output: [*] [4] f32, first, linear: bool)
{
    let red     = tile.data.buffer + pixel
    let green   = red + tile.planeStride
    let blue    = green + tile.planeStride
    let alpha   = blue + tile.planeStride
    let samples = linear ? SrgbToLinear.buffer : ByteSamples.buffer
    for x in width
    {
        let coverage = HAS_ALPHA ? alpha[x] : 255_u8
        if not coverage
        {
            continue
        }

        let r = samples[red[x]]
        let g = samples[green[x]]
        let b = samples[blue[x]]
        let a = ByteSamples[coverage]
        if first or coverage == 255 or not output[x][3]
        {
            output[x] = [r, g, b, a]
        }
        else
        {
            let below     = output[x][3]
            let combined  = a + below - a * below
            let weight    = a / combined
            let remaining = 1 - weight
            output[x][0] = r * weight + output[x][0] * remaining
            output[x][1] = g * weight + output[x][1] * remaining
            output[x][2] = b * weight + output[x][2] * remaining
            output[x][3] = combined
        }
    }
}

private func(SINGLE: bool) paintLayer(bytes: const [..] u8, layout: const *Layout, layer: const *Layer, canvas: *Canvas, first: bool, options: DecodeOptions, zlib: *Compress.ZLib?) fail
{
    const Channels: [6] u64 = [3, 4, 1, 2, 1, 2]
    if layer.kind >= Channels.count
    {
        fail UnsupportedFormatError{"unsupported XCF layer color model"}
    }

    if layer.mode != 0 and layer.mode != 28 and layer.mode != 3 and layer.mode != 7 and layer.mode != 8
    {
        fail UnsupportedFormatError{"unsupported XCF layer blend mode"}
    }

    try options.checkImage(layer.width, layer.height, .RGBA8)
    if layer.showMask and layer.mask
    {
        fail UnsupportedFormatError{"XCF mask display mode is unsupported"}
    }

    let space       = layer.compSpace
    let compositing = layer.compMode
    if space < -2 or space > 2 or compositing < -2 or compositing > 2
    {
        fail UnsupportedFormatError{"unsupported XCF layer compositing space or mode"}
    }

    let linear = layer.mode == 28 and (space != -2 and space != 2)
    #static if not SINGLE
    {
        if first
        {
            canvas.linear = linear
        }
        else
        {
            canvas.setSpace(linear)
        }
    }

    let count   = Channels[layer.kind]
    let level   = try TileLevel.read(bytes, layer.hierarchy, layout.offsetBytes, layer.width, layer.height, count)
    let hasMask = layer.mask and layer.applyMask
    var maskLevel: TileLevel
    if hasMask
    {
        let hierarchy = try maskHierarchy(bytes, layer.mask, layout.offsetBytes, layer.width, layer.height)
        maskLevel = try TileLevel.read(bytes, hierarchy, layout.offsetBytes, layer.width, layer.height, 1)
    }

    let blend        = first or layer.mode == 28 ? 0_u32 : layer.mode
    let paint: Paint = {blend: blend, clipBackdrop: not first and (compositing == 2 or compositing == -2), opacity: layer.opacity}
    var tile, maskTile: Tile
    for tileY in level.rows
    {
        let tileTop    = cast(s64, layer.y) + cast(s64, tileY * TileSide)
        let tileHeight = Math.min(TileSide, cast(u64, layer.height) - tileY * TileSide)
        let minY       = Math.max(tileTop, 0)
        let maxY       = Math.min(tileTop + cast(s64, tileHeight), cast(s64, canvas.height))
        if minY >= maxY
        {
            continue
        }

        for tileX in level.columns
        {
            let tileLeft  = cast(s64, layer.x) + cast(s64, tileX * TileSide)
            let tileWidth = Math.min(TileSide, cast(u64, layer.width) - tileX * TileSide)
            let minX      = Math.max(tileLeft, 0)
            let maxX      = Math.min(tileLeft + cast(s64, tileWidth), cast(s64, canvas.width))
            if minX >= maxX
            {
                continue
            }

            let index       = tileY * level.columns + tileX
            let countPixels = tileWidth * tileHeight
            try tile.load(bytes, &level, index, countPixels, count, layout, zlib)
            if hasMask
            {
                try maskTile.load(bytes, &maskLevel, index, countPixels, 1, layout, zlib)
            }

            for y in minY until maxY
            {
                let dest   = (canvas.height - 1 - cast(u64, y)) * canvas.width + cast(u64, minX)
                let source = cast(u64, y - tileTop) * tileWidth
                #static if SINGLE
                {
                    let output = canvas.packed + dest * 4
                    if layer.kind <= 1 and
                       not layout.linearSamples and
                       not hasMask and
                       layer.opacity == 1 and
                       layout.compression == .Rle
                    {
                        let sample = source + cast(u64, minX - tileLeft)
                        let width  = cast(u64, maxX - minX)
                        if layer.kind == 1
                        {
                            writePlanarRow!{true}(&tile, sample, width, output)
                        }
                        else
                        {
                            writePlanarRow!{false}(&tile, sample, width, output)
                        }

                        continue
                    }

                    for x in minX until maxX
                    {
                        let sample = source + cast(u64, x - tileLeft)
                        let values = try readColor(&tile, sample, layer.kind, layout)
                        let mask   = hasMask ? normalize(maskTile.data[sample]) : 1.0
                        let alpha  = toByte(normalize(values[3]) * paint.opacity * mask)
                        if alpha
                        {
                            let pixel = output + (x - minX) * 4
                            for channel in 3
                            {
                                pixel[channel] = layout.linearSamples ? toByte(LinearToSrgb[values[channel]]) : values[channel]
                            }

                            pixel[3] = alpha
                        }
                    }
                }
                else
                {
                    let output = canvas.pixels.storage() + dest
                    if layer.kind <= 1 and
                       not layout.linearSamples and
                       not hasMask and
                       layer.opacity == 1 and
                       layout.compression == .Rle and
                       not paint.blend and
                       not paint.clipBackdrop
                    {
                        let sample = source + cast(u64, minX - tileLeft)
                        let width  = cast(u64, maxX - minX)
                        if layer.kind == 1
                        {
                            writeNormalPlanarFloatRow!{true}(&tile, sample, width, output, first, canvas.linear)
                        }
                        else
                        {
                            writeNormalPlanarFloatRow!{false}(&tile, sample, width, output, first, canvas.linear)
                        }

                        continue
                    }

                    for x in minX until maxX
                    {
                        let sample = source + cast(u64, x - tileLeft)
                        if layer.kind == 1 and not readTileByte(&tile, sample, 3)
                        {
                            continue
                        }

                        let values = try readColor(&tile, sample, layer.kind, layout)
                        let mask   = hasMask ? normalize(maskTile.data[sample]) : 1.0
                        blendPixel(&output[x - minX], values, mask, &paint, layout.linearSamples, canvas.linear)
                    }
                }
            }
        }
    }
}

internal func render(bytes: const [..] u8, layout: const *Layout, layers: const [..] Layer, options: DecodeOptions)->Image fail
{
    var result = Image.create(layout.width, layout.height, .RGBA8)
    var canvas:       Canvas = {packed: result.pixels.storage(), width: cast(u64, layout.width), height: cast(u64, layout.height)}
    var visibleCount: u32
    var selected:     u64
    for layer, index in layers
    {
        if layer.visible and layer.opacity
        {
            visibleCount += 1
            selected     = index
        }
    }

    var zlib: *Compress.ZLib?
    if layout.compression == .Zlib and visibleCount
    {
        zlib = Memory.new!{Compress.ZLib}()
    }

    defer Memory.delete(zlib)
    if visibleCount <= 1
    {
        Memory.clear(canvas.packed, result.byteCount)
        if visibleCount
        {
            try paintLayer!{true}(bytes, layout, &layers[selected], &canvas, true, options, zlib)
        }

        return #move result
    }

    let pixelCount = canvas.width * canvas.height
    canvas.pixels.grow(pixelCount)
    canvas.pixels.count = pixelCount
    Memory.clear(canvas.pixels.storage(), pixelCount * #sizeof([4] f32))
    var first = true
    for index in layers.count
    {
        let layer = &layers[layers.count - 1 - index]
        if not layer.visible or not layer.opacity
        {
            continue
        }

        try paintLayer!{false}(bytes, layout, layer, &canvas, first, options, zlib)
        first = false
    }

    let target = canvas.packed
    for &pixel, index in canvas.pixels
    {
        let ptr = target + index * 4
        for component in 3
        {
            ptr[component] = canvas.linear ? linearByte(pixel[][component]) : toByte(pixel[][component])
        }

        ptr[3] = toByte(pixel[][3])
    }

    return #move result
}
