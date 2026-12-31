#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Viewers.Model.Unreal

// Returns a square texture of raw BGRA samples stored at `offset` of one file.
func rawTexture(size: u32, offset: u64)->StoredTexture
{
    let bytes = cast(u64, size) * size * 4
    return {source: {width: size, height: size, format: String.from("TSF_BGRA8")},
            payload: {path: String.from("Landscape.uasset"), offset: offset, size: bytes, rawSize: bytes}}
}

// A landscape component left in its package becomes, when Prism decodes it, the grid and the
// paint that reading its textures at once builds.
#test
{
    const Size  = 4_u32
    const Bytes = 64_u64
    var stored: [Bytes * 2] u8
    for ref value, index in stored
    {
        deref value = cast(u8, (index * 37 + 11) % 256)
    }

    var tile = LandscapeTile{quads: 2, subsectionQuads: 1, subsections: 2, sectionX: 6, sectionY: 4,
                             weightScale: {0.25, 0.25}, weightBias: {0.125, 0.125}, weightOffset: 0.5}
    tile.weightLayers.add({layer: -1, texture: 0, channel: 2})
    tile.weightLayers.add({layer: -2, texture: 0, channel: 0})
    tile.box.add({0, -3, 0})
    tile.box.add({0.02, 3, 0.02})

    let height = rawTexture(Size, 0)
    let weight = rawTexture(Size, Bytes)
    let heights = expect landscapeImage(expect decodeTextureSource(ref height.source, stored[until Bytes]))
    let weights = expect landscapeImage(expect decodeTextureSource(ref weight.source, stored[Bytes to]))
    var expected = expect landscapeTextureGrid(ref tile, ref heights)
    for painted in [false, true]
    {
        var stream = LandscapeStream{height: height, painted: painted, colors: painted}
        stream.maps.add(weight)
        if painted
        {
            tile.placePaint(ref expected)
            expected.colors.resize(9)
            expect addLandscapeWeights(ref tile, ref weights, 2, 2, 0, ref expected.colors)
            expect addLandscapeWeights(ref tile, ref weights, 2, 0, 1, ref expected.colors)
        }

        let file = expect stream.describe(ref tile)
        Swag.require(file.ranges.count == (painted ? 2 : 1) and file.vertexCount == 9 and file.indexCount == 24)
        Swag.require(file.bounds.min == tile.box.min and file.bounds.max == tile.box.max and file.hasTexCoords(0))

        let decoded = expect file.decode(painted ? [stored[until Bytes], stored[Bytes to]] : [stored[until Bytes]])
        Swag.require(decoded.positions.toSlice() == expected.positions.toSlice())
        Swag.require(decoded.normals.toSlice() == expected.normals.toSlice())
        Swag.require(decoded.texCoords() == expected.texCoords())
        Swag.require(decoded.colors.toSlice() == expected.colors.toSlice())
        Swag.require(decoded.indices.toSlice() == expected.indices.toSlice())
    }
}
