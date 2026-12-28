#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

struct LandscapeCollision
{
    quads:    u32
    heights:  Array!{u8}
    dominant: Array!{u8}
    layers:   Array!{s32}
}

func readLandscapeCollision(package: *const Package, object: ObjectExport, tile: *const LandscapeTile)->LandscapeCollision fail
{
    if tile.collision <= 0 or cast(u64, tile.collision) > package.exports.count or package.version < 1013
    {
        fail UnsupportedFormatError{"The Unreal landscape has no supported local collision height data."}
    }

    let collision = package.exports[cast(u64, tile.collision - 1)]
    if collision.outer != object.outer or package.className(collision) != "LandscapeHeightfieldCollisionComponent"
    {
        fail UnsupportedFormatError{"The Unreal landscape collision reference is outside this heightfield."}
    }

    var reader = try package.objectData(collision)
    try package.beginObjectProperties(ref reader)
    var result:     LandscapeCollision
    var property:   Property
    var quads       = 0_u32
    var simpleQuads = 0_u32
    var savesBounds = false
    while try package.readProperty(ref reader, ref property)
    {
        var field = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "CollisionSizeQuads":        quads       = try field.count(tile.quads)
        case "SimpleCollisionSizeQuads":  simpleQuads = try field.count(tile.quads)
        case "bComputeBoundsOnceForGame": savesBounds = property.truth
        case "ComponentLayerInfos":
            // Optional paint data must not prevent recovery of a valid heightfield.
            result.layers = catch readLandscapeReferences(ref field) orelse Array!{s32}{}
        default: break
        }
    }

    if not quads or simpleQuads > quads
    {
        fail UnsupportedFormatError{"Unsupported Unreal landscape collision dimensions."}
    }

    try package.readSceneComponentHeader(ref reader, savesBounds)
    if try reader.number!{u32}()
    {
        fail UnsupportedFormatError{"Cooked Unreal landscape collision data is unsupported."}
    }

    let side = cast(u64, quads + 1)
    let simpleSide = cast(u64, simpleQuads ? simpleQuads + 1 : 0)
    let sampleCount = side * side + simpleSide * simpleSide
    let bytes = try readLegacyPayload(package, ref reader, sampleCount * 2, elementSize: 2)
    if bytes.count != sampleCount * 2
    {
        fail InvalidFormatError{"Unreal landscape collision data does not match its saved dimensions."}
    }

    result.quads   = quads
    result.heights = #move bytes
    if result.layers.count
    {
        let dominant = catch readLegacyPayload(package, ref reader, sampleCount) orelse Array!{u8}{}
        if dominant.count == sampleCount
        {
            result.dominant = #move dominant
        }
    }

    return #move result
}

// The render component still supplies placement and extent for editor collision heights.
func landscapeCollisionGrid(collision: *const LandscapeCollision, tile: *const LandscapeTile)->Prism.Primitive fail
{
    let quads = collision.quads
    let side  = cast(u64, quads + 1)
    let bytes = collision.heights.toSlice()
    var primitive: Prism.Primitive
    primitive.texCoordSets.resize(1)
    let spacing = cast(f32, tile.quads) * 0.01 / quads
    for y in side
    {
        try checkCancellation()
        for x in side
        {
            let height = readCollisionHeight(bytes, side, x, y)
            let left   = Math.max(x, 1) - 1
            let right  = Math.min(x + 1, side - 1)
            let top    = Math.max(y, 1) - 1
            let bottom = Math.min(y + 1, side - 1)
            let dx = readCollisionHeight(bytes, side, right, y) - readCollisionHeight(bytes, side, left, y)
            let dz = readCollisionHeight(bytes, side, x, bottom) - readCollisionHeight(bytes, side, x, top)
            let normal = Vector3{-dx / cast(f32, right - left), spacing, -dz / cast(f32, bottom - top)}
            primitive.positions.add({cast(f32, x) * spacing, height, cast(f32, y) * spacing})
            primitive.normals.add(normal.normalized())
            primitive.texCoordSets[0].add({cast(f32, x) / quads, 1 - cast(f32, y) / quads})
        }
    }

    try primitive.appendTerrainGridIndices(quads)
    return #move primitive
}

private func readCollisionHeight(bytes: [..] const u8, side, x, y: u64)->f32
{
    let value = Math.readLittleEndian!{u16}(bytes, (y * side + x) * 2)
    return (cast(f32, value) - 32768) / 12800
}
