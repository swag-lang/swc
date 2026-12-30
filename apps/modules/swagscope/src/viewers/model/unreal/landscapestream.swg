#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

/*
Leaves a landscape component in its package. The component states its box, so the import reads
neither its heights nor its paint: Prism decodes both when it cooks the component.
*/
struct LandscapeStream
{
    height:  StoredTexture
    maps:    Array!{StoredTexture}     // One per weightmap texture of the tile, empty when unpainted.
    painted: bool                      // Whether the texture coordinates follow the paint layers.
    colors:  bool                      // Whether the vertices carry the weights of several layers.
}

impl LandscapeStream
{
    // Change it with the geometry a decode builds.
    const Version = 1_u64

    // Describes the grid of `tile`, whose box and textures are known.
    mtd const describe(tile: *const LandscapeTile)->Prism.PrimitiveFile fail
    {
        var parameters: Array!{u8}
        for value in [tile.quads, tile.subsectionQuads, tile.subsections, cast #bit(u32, tile.sectionX), cast #bit(u32, tile.sectionY)]
        {
            parameters.addLittleEndian(value)
        }

        for value in [tile.bias.x, tile.bias.y, tile.weightScale.x, tile.weightScale.y, tile.weightBias.x, tile.weightBias.y, tile.weightOffset]
        {
            parameters.addLittleEndian(cast #bit(u32, value))
        }

        parameters.addLittleEndian(cast(u32, .painted))
        parameters.addLittleEndian(cast(u32, .colors ? tile.weightLayers.count : 0))
        if .colors
        {
            for entry in tile.weightLayers
            {
                parameters.addLittleEndian(entry.texture)
                parameters.addLittleEndian(entry.channel)
            }
        }

        var ranges: Array!{Prism.GeometryRange}
        var working: u64
        addTexture(ref .height, ref parameters, ref ranges, ref working)
        if .colors
        {
            for ref map in .maps
            {
                addTexture(map, ref parameters, ref ranges, ref working)
            }
        }

        let side = cast(u64, tile.quads) + 1
        return try Prism.PrimitiveFile.external(
            Prism.PrimitiveDecoder.create!{LandscapeDecoder}(Version, parameters.toSlice(), working),
            #move ranges, {texCoordSets: 1, hasNormals: true, hasColors: .colors},
            tile.box, side * side, cast(u64, tile.quads) * tile.quads * 6)
    }

    // Returns whether the bytes of `texture` can be read later as four 8-bit channels.
    func accepts(texture: *const StoredTexture)->bool
    {
        if texture.payload.path.isEmpty() or not texture.payload.size
        {
            return false
        }

        switch texture.source.format.toString()
        {
        case "", "TSF_Invalid", "TSF_BGRA8", "TSF_RGBA8": return true
        default: return false
        }
    }

    private func addTexture(texture: *const StoredTexture, parameters: *Array!{u8}, ranges: *Array!{Prism.GeometryRange}, working: *u64)
    {
        let format = texture.source.format.toString()
        parameters.addLittleEndian(texture.source.width)
        parameters.addLittleEndian(texture.source.height)
        parameters.addLittleEndian(cast(u32, texture.payload.storage))
        parameters.addLittleEndian(texture.payload.rawSize)
        parameters.addLittleEndian(cast(u32, format.count))
        parameters.add(cast([..] const u8, format))
        ranges.add({path: texture.payload.path, offset: texture.payload.offset, size: texture.payload.size})

        // The payload, then the image decoded from it and its conversion.
        deref working += texture.payload.rawSize + cast(u64, texture.source.width) * texture.source.height * 8
    }
}

// Builds a landscape component when Prism reads its textures.
private struct LandscapeDecoder {}

impl Prism.IPrimitiveDecoder for LandscapeDecoder
{
    mtd impl decodePrimitive(ranges: [..] const ([..] const u8), parameters: [..] const u8)->Prism.Primitive fail
    {
        var reader = Archive{bytes: parameters}
        var tile: LandscapeTile
        tile.quads           = try reader.number!{u32}()
        tile.subsectionQuads = try reader.number!{u32}()
        tile.subsections     = try reader.number!{u32}()
        tile.sectionX        = try reader.number!{s32}()
        tile.sectionY        = try reader.number!{s32}()
        tile.bias.x          = try reader.float32()
        tile.bias.y          = try reader.float32()
        tile.weightScale.x   = try reader.float32()
        tile.weightScale.y   = try reader.float32()
        tile.weightBias.x    = try reader.float32()
        tile.weightBias.y    = try reader.float32()
        tile.weightOffset    = try reader.float32()
        let painted = (try reader.number!{u32}()) != 0
        let layers  = try reader.count(4)
        for _ in layers
        {
            let texture = try reader.number!{u32}()
            tile.weightLayers.add({texture: texture, channel: try reader.number!{u32}()})
        }

        if not ranges.count
        {
            fail InvalidFormatError{"An Unreal landscape has no heightmap range."}
        }

        let height = try readImage(ref reader, ranges[0])
        var part = try landscapeTextureGrid(ref tile, ref height)
        if painted
        {
            tile.placePaint(ref part)
        }

        if layers
        {
            let side = cast(u64, tile.quads) + 1
            part.colors.resize(side * side)
            for range, texture in ranges[1 to]
            {
                let image = try readImage(ref reader, range)
                for entry, index in tile.weightLayers where entry.texture == texture
                {
                    try addLandscapeWeights(ref tile, ref image, tile.quads, entry.channel, index, ref part.colors)
                }
            }
        }

        return #move part
    }

    private func readImage(reader: *Archive, stored: [..] const u8)->Pixel.Image fail
    {
        var source: TextureSource
        source.width  = try reader.number!{u32}()
        source.height = try reader.number!{u32}()
        let storage = try reader.count(cast(u32, PayloadStorage.ZLib))
        let rawSize = try reader.number!{u64}()
        source.format = String.from(cast(string, try reader.read(try reader.number!{u32}())))
        let bytes = try decodePayload(stored, cast #bit(PayloadStorage, cast(u8, storage)), rawSize)
        return try landscapeImage(try decodeTextureSource(ref source, bytes.toSlice()))
    }
}
