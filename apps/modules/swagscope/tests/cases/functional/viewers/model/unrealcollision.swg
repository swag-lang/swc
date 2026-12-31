#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Core.Errors, Viewers.Model.Unreal

func writeCollisionProperty(output: *Array!{u8}, name, kind, valueType: u32, data: [..] const u8)
{
    for word in [name, 0, kind, 0, cast(u32, data.count), 0]
    {
        output.addLittleEndian(word)
    }

    if kind == 3 or kind == 4     // Struct or array.
    {
        output.addLittleEndian(valueType)
        output.addLittleEndian(0_u32)
    }

    if kind == 3
    {
        output.resize(output.count + 16)     // Struct GUID.
    }

    output.add(0)     // Property GUID flag.
    output.add(data)
}

func convexCollisionPackage(version: u32, badIndex = false)->Package
{
    var package = Package{version: version}
    for name in ["None", "BodySetup", "AggGeom", "StructProperty", "ArrayProperty",
                 "ConvexElems", "VertexData", "IndexData", "Transform", "Translation",
                 "Vector", "IntProperty", "StaticMesh", "AggregateGeom", "ConvexElem"]
    {
        package.names.add(String.from(name))
    }

    var points: Array!{u8}
    for number in [0_f64, 0, 0, 100, 0, 0, 0, 200, 0, 0, 0, 300]
    {
        if version == 1003
        {
            points.addLittleEndian(cast(f32, number))
        }
        else
        {
            points.addLittleEndian(number)
        }
    }

    var vertices: Array!{u8}
    vertices.addLittleEndian(4_u32)
    writeCollisionProperty(ref vertices, 6, 3, 10, points.toSlice())
    var indices: Array!{u8}
    for number in [12_u32, badIndex ? 4 : 0, 1, 2, 0, 3, 1, 0, 2, 3, 3, 1, 2]
    {
        indices.addLittleEndian(number)
    }

    var translation: Array!{u8}
    if version == 1003
    {
        for value in [100_f32, 0, 50]
        {
            translation.addLittleEndian(value)
        }
    }
    else
    {
        for value in [100_f64, 0, 50]
        {
            translation.addLittleEndian(value)
        }
    }

    var placement: Array!{u8}
    writeCollisionProperty(ref placement, 9, 3, 10, translation.toSlice())
    placement.addLittleEndian(0_u64)

    var shape: Array!{u8}
    writeCollisionProperty(ref shape, 6, 4, 3, vertices.toSlice())
    writeCollisionProperty(ref shape, 7, 4, 11, indices.toSlice())
    writeCollisionProperty(ref shape, 8, 3, 8, placement.toSlice())
    shape.addLittleEndian(0_u64)

    var hulls: Array!{u8}
    hulls.addLittleEndian(1_u32)
    writeCollisionProperty(ref hulls, 5, 3, 14, shape.toSlice())
    var aggregate: Array!{u8}
    writeCollisionProperty(ref aggregate, 5, 4, 3, hulls.toSlice())
    aggregate.addLittleEndian(0_u64)
    writeCollisionProperty(ref package.data, 2, 3, 13, aggregate.toSlice())
    package.data.addLittleEndian(0_u64)

    package.imports.add({outer: 0, nameIndex: 1})
    package.exports.add({nameIndex: 12})
    package.exports.add({classIndex: -1, outer: 1, nameIndex: 1, size: package.data.count})
    return #move package
}

#test
{
    var package = Package{version: 1004}
    for name in ["None", "BodySetup", "AggGeom", "StructProperty", "ArrayProperty",
                 "BoxElems", "Center", "Rotation", "X", "Y", "Z", "Vector", "Rotator",
                 "FloatProperty", "BoxElem", "AggregateGeom", "Block"]
    {
        package.names.add(String.from(name))
    }

    var box:   Array!{u8}
    var field: Array!{u8}
    for value in [125_f64, 250, 375]
    {
        field.addLittleEndian(value)
    }

    writeCollisionProperty(ref box, 6, 3, 11, field.toSlice())
    field.clear()
    for value in [0_f64, 90, 0]
    {
        field.addLittleEndian(value)
    }

    writeCollisionProperty(ref box, 7, 3, 12, field.toSlice())
    for value, axis in [100_f32, 200, 300]
    {
        field.clear()
        field.addLittleEndian(value)
        writeCollisionProperty(ref box, cast(u32, 8 + axis), 13, 0, field.toSlice())
    }

    box.addLittleEndian(0_u64)
    var bodies: Array!{u8}
    bodies.addLittleEndian(1_u32)
    writeCollisionProperty(ref bodies, 5, 3, 14, box.toSlice())
    var aggregate: Array!{u8}
    writeCollisionProperty(ref aggregate, 5, 4, 3, bodies.toSlice())
    aggregate.addLittleEndian(0_u64)
    writeCollisionProperty(ref package.data, 2, 3, 15, aggregate.toSlice())
    package.data.addLittleEndian(0_u64)
    package.imports.add({outer: 0, nameIndex: 1})
    package.exports.add({nameIndex: 16})
    package.exports.add({classIndex: -1, outer: 1, nameIndex: 1, size: package.data.count})

    let imported  = expect readMesh(ref package, 0)
    let primitive = ref imported.mesh.primitives[0]
    let bounds    = primitive.bounds()
    Swag.require(imported.geometry == .Collision and primitive.triangleCount() == 12)
    Swag.require(bounds.min.distanceTo({0.25, 2.25, 2}) < 1e-5)
    Swag.require(bounds.max.distanceTo({2.25, 5.25, 3}) < 1e-5)
}

#test
{
    for version in [1003_u32, 1004]
    {
        let package   = convexCollisionPackage(version)
        let imported  = expect readMesh(ref package, 0)
        let primitive = ref imported.mesh.primitives[0]
        let bounds    = primitive.bounds()
        Swag.require(imported.geometry == .Collision and primitive.triangleCount() == 4)
        Swag.require(bounds.min.distanceTo({1, 0.5, 0}) < 1e-5)
        Swag.require(bounds.max.distanceTo({2, 3.5, 2}) < 1e-5)
        let center = Vector3{1.25, 1.25, 0.5}
        for triangle in primitive.triangleCount()
        {
            let vertex = primitive.indices[triangle * 3]
            Swag.require(primitive.normals[vertex].dot(primitive.positions[vertex] - center) > 0)
        }
    }

    let malformed = convexCollisionPackage(1003, badIndex: true)
    discard catch readMeshCollision(ref malformed, 0) as error
    {
        Swag.require(error is InvalidFormatError)
        return
    }

    Swag.require(false)
}

#test
{
    var package = Package{version: 1013, fortniteRelease: 12}
    for name in ["None", "LandscapeHeightfieldCollisionComponent", "CollisionSizeQuads", "IntProperty"]
    {
        package.names.add(String.from(name))
    }

    package.data.add(0)     // Object property flags.
    for word in [2_u32, 0, 3, 0, 0, 4]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add(0)     // Property flags.
    package.data.addLittleEndian(1_u32)
    package.data.addLittleEndian(0_u64)     // End of properties.
    for word in [0_u32, 0, 0, 1, 4, 8]     // GUID, cooked flags, bulk flags, elements, disk bytes.
    {
        package.data.addLittleEndian(word)
    }

    package.data.addLittleEndian(0_u64)     // Bulk offset relative to the package's bulk data.
    package.bulkStart = package.data.count
    for height in [32768_u16, 32896, 33024, 33152]
    {
        package.data.addLittleEndian(height)
    }

    package.imports.add({outer: 0, nameIndex: 1})
    package.exports.add({classIndex: -1, nameIndex: 1, outer: 1, size: package.bulkStart})
    let tile      = LandscapeTile{quads: 2, collision: 1}
    let collision = expect readLandscapeCollision(ref package, {outer: 1}, ref tile)
    let primitive = expect landscapeCollisionGrid(ref collision, ref tile)
    Swag.require(primitive.triangleCount() == 2 and primitive.positions.count == 4)
    Swag.require(primitive.positions[3].distanceTo({0.02, 0.03, 0.02}) < 1e-5)
    let expectedNormal = Vector3{-0.5, 1, -1}.normalized()
    Swag.require(primitive.normals[0].distanceTo(expectedNormal) < 1e-5)
}

#test
{
    var package = Package{version: 1004}
    for name in ["None", "BodySetup", "AggGeom", "StructProperty", "ArrayProperty",
                 "SphereElems", "Center", "Radius", "Vector", "FloatProperty", "SphereElem",
                 "AggregateGeom", "ProbeMesh"]
    {
        package.names.add(String.from(name))
    }

    var field: Array!{u8}
    for value in [125_f64, 250, 375]
    {
        field.addLittleEndian(value)
    }

    var sphere: Array!{u8}
    writeCollisionProperty(ref sphere, 6, 3, 8, field.toSlice())
    field.clear()
    field.addLittleEndian(50_f32)
    writeCollisionProperty(ref sphere, 7, 9, 0, field.toSlice())
    sphere.addLittleEndian(0_u64)

    var bodies: Array!{u8}
    bodies.addLittleEndian(1_u32)
    writeCollisionProperty(ref bodies, 5, 3, 10, sphere.toSlice())
    var aggregate: Array!{u8}
    writeCollisionProperty(ref aggregate, 5, 4, 3, bodies.toSlice())
    aggregate.addLittleEndian(0_u64)
    writeCollisionProperty(ref package.data, 2, 3, 11, aggregate.toSlice())
    package.data.addLittleEndian(0_u64)
    package.imports.add({outer: 0, nameIndex: 1})
    package.exports.add({nameIndex: 12})
    package.exports.add({classIndex: -1, outer: 1, nameIndex: 1, size: package.data.count})

    let imported  = expect readMeshCollision(ref package, 0)
    let primitive = ref imported.mesh.primitives[0]
    let bounds    = primitive.bounds()
    Swag.require(primitive.triangleCount() == 960 and primitive.texCoordSets.isEmpty())
    Swag.require(bounds.min.distanceTo({0.75, 3.25, 2}) < 1e-5)
    Swag.require(bounds.max.distanceTo({1.75, 4.25, 3}) < 1e-5)
}

#test
{
    // These are saved collision layer IDs. The last ID is a sentinel, never a palette index.
    var collision = LandscapeCollision{quads: 1}
    collision.layers.add([-11_s32, -12, -13])
    collision.dominant.add([0_u8, 2, 255, 2])
    let paint = expect landscapeDominantPaint(ref collision, 2)
    Swag.require(paint.layers == [-11_s32, -13, 0, 0])
    Swag.require(paint.colors.count == 9)
    Swag.require(paint.colors[0] == Vector4.UnitX)
    Swag.require(paint.colors[1] == Vector4{0.5, 0.5, 0, 0})
    Swag.require(paint.colors[6] == Vector4.Zero)
    Swag.require(paint.colors[8] == Vector4.UnitY)
}

#test
{
    // UE duplicates the shared edge when it packs two subsections into each axis.
    let tile = LandscapeTile{quads: 2, subsectionQuads: 1, subsections: 2,
                             weightScale: {0.25, 0.25}, weightBias: {0.125, 0.125}, weightOffset: 0.5}
    var image = Pixel.Image.create(4, 4, .RGBA8)
    image.pixels[((4 - 1 - 2) * 4 + 2) * 4 + 3] = 128
    image.pixels[2 * 4 + 3] = 255
    let seam = expect landscapeWeightTexel(ref tile, ref image, 1, 1, 3)
    let edge = expect landscapeWeightTexel(ref tile, ref image, 1, 2, 3)
    Swag.require(Math.abs(seam - 128_f32 / 255) < 1e-6 and edge == 1)
    requireError(try landscapeWeightTexel(ref tile, ref image, 8, 8, 3), InvalidFormatError)
}
