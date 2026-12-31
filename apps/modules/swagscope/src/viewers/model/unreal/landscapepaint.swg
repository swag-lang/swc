#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

struct LandscapeWeightmap
{
    layer:   s32
    texture: u32
    channel: u32
}

struct LandscapePaint
{
    layers: [4] s32
    colors: Array!{Vector4}
}

func readLandscapeReferences(reader: *Archive)->Array!{s32} fail
{
    let count = try reader.count(256)
    var result: Array!{s32}
    for _ in count
    {
        result.add(try reader.number!{s32}())
    }

    return #move result
}

func readLandscapeWeightmaps(package: *const Package, reader: *Archive)->Array!{LandscapeWeightmap} fail
{
    let count = try package.beginStructArray(reader)
    var result: Array!{LandscapeWeightmap}
    for _ in count
    {
        var entry: LandscapeWeightmap
        var property: Property
        while try package.readProperty(reader, ref property)
        {
            var field = Archive{bytes: property.data}
            switch package.name(property.nameIndex)
            {
            case "LayerInfo":               entry.layer   = try field.number!{s32}()
            case "WeightmapTextureIndex":   entry.texture = try field.number!{u8}()
            case "WeightmapTextureChannel": entry.channel = try field.number!{u8}()
            default: break
            }
        }

        if entry.layer != 0
        {
            result.add(entry)
        }
    }

    return #move result
}

func landscapeDominantPaint(collision: *const LandscapeCollision, quads: u32)->LandscapePaint fail
{
    var result: LandscapePaint
    if collision.dominant.isEmpty()
    {
        return #move result
    }

    let side = cast(u64, collision.quads + 1)
    let samples = collision.dominant.toSlice()[until side * side]
    var used: [256] bool
    for id in samples where id < collision.layers.count and collision.layers[id] != 0
    {
        used[id] = true
    }

    let basis = [Vector4.UnitX, Vector4.UnitY, Vector4.UnitZ, Vector4.UnitW]
    var channels: [256] Vector4
    var count = 0_u32
    for present, id in used where present
    {
        if count == result.layers.count
        {
            fail UnsupportedFormatError{"The Unreal landscape collision tile uses more than four paint layers."}
        }

        result.layers[count] = collision.layers[id]
        channels[id] = basis[count]
        count += 1
    }

    if not count
    {
        return #move result
    }

    let scale = cast(f32, collision.quads) / quads
    for y in cast(u64, quads) + 1
    {
        try checkCancellation()
        let sy = cast(f32, y) * scale
        let y0 = Math.min(cast(u64, sy), side - 1)
        let y1 = Math.min(y0 + 1, side - 1)
        for x in cast(u64, quads) + 1
        {
            let sx = cast(f32, x) * scale
            let x0 = Math.min(cast(u64, sx), side - 1)
            let x1 = Math.min(x0 + 1, side - 1)
            let top = Vector4.lerp(channels[samples[y0 * side + x0]], channels[samples[y0 * side + x1]], sx - cast(f32, x0))
            let bottom = Vector4.lerp(channels[samples[y1 * side + x0]], channels[samples[y1 * side + x1]], sx - cast(f32, x0))
            result.colors.add(Vector4.lerp(top, bottom, sy - cast(f32, y0)))
        }
    }

    return #move result
}

// Adds to `colors` the weights that `channel` of `image` gives to layer `index`.
func addLandscapeWeights(tile: *const LandscapeTile, image: *const Pixel.Image, quads, channel: u32, index: u64, colors: *Array!{Vector4}) fail
{
    let basis = [Vector4.UnitX, Vector4.UnitY, Vector4.UnitZ, Vector4.UnitW]
    let side  = cast(u64, quads) + 1

    // Weightmaps keep duplicated vertices at subsection boundaries, unlike geometry.
    for y in side
    {
        try checkCancellation()
        let sy = (y * tile.quads + quads / 2) / quads
        for x in side
        {
            let sx     = (x * tile.quads + quads / 2) / quads
            let weight = try landscapeWeightTexel(tile, image, sx, sy, channel)
            colors[y * side + x] += basis[index] * weight
        }
    }
}

func landscapeWeightTexel(tile: *const LandscapeTile, image: *const Pixel.Image, x, y: u64, channel: u32)->f32 fail
{
    let count = cast(u64, tile.subsectionQuads)
    let subX  = Math.min(x / count, tile.subsections - 1)
    let subY  = Math.min(y / count, tile.subsections - 1)
    let width  = cast(u64, image.width)
    let height = cast(u64, image.height)
    let u = (cast(f32, x - subX * count) * tile.weightScale.x + cast(f32, subX) * tile.weightOffset + tile.weightBias.x) * cast(f32, width)
    let v = (cast(f32, y - subY * count) * tile.weightScale.y + cast(f32, subY) * tile.weightOffset + tile.weightBias.y) * cast(f32, height)
    if not Math.isFinite(u) or not Math.isFinite(v) or u < 0 or v < 0 or u >= cast(f32, width) or v >= cast(f32, height)
    {
        fail InvalidFormatError{"Unreal landscape weight coordinates extend beyond the texture."}
    }

    let pixel = ((height - 1 - cast(u64, v)) * width + cast(u64, u)) * 4
    return cast(f32, image.pixels[pixel + channel]) / 255
}
