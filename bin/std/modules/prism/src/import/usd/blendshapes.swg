#global namespace Usd

using Core, Core.Math

// Marks a point that a sparse blend shape does not move.
private const NoOffset = Swag.U32.Max

// Adds to `primitive` one morph target per blend shape of the mesh `prim`, in the order the mesh
// lists them. A blend shape that cannot be found leaves an empty target, so that the weights keep
// their places.
func addBlendShapes(builder: *SceneBuilder, prim: u32, primitive: *Primitive, pointOf: [..] const u32) fail
{
    let mesh   = ref builder.stage.prims[prim]
    let names  = mesh.property("skel:blendShapes")
    let shapes = mesh.property("skel:blendShapeTargets")
    if names == null or shapes == null or names.value.strings.isEmpty()
    {
        return
    }

    let count = names.value.strings.count
    let path  = builder.stage.pathOf(prim)
    let paths = authoredTargets(shapes)
    if paths.count != count
    {
        fail invalidError("USD mesh \"%\" names % blend shapes and targets %", path, count, paths.count)
    }

    // A few names can each ask for a copy of every vertex.
    let limit = builder.options.maxVertices
    let held  = morphedVertices(ref builder.scene)
    if held > limit or (pointOf.count and count > (limit - held) / pointOf.count)
    {
        fail limitError("USD mesh \"%\" exceeds the limit of % vertices with its % blend shapes", path, limit, count)
    }

    var pointCount = 0_u64
    for point in pointOf
    {
        pointCount = Math.max(pointCount, cast(u64, point) + 1)
    }

    for name in paths
    {
        try checkImportCancellation("USD")
        let shapePath = name.toString()
        let shape     = builder.findPrim(shapePath)
        if shape == NoPrim or builder.stage.prims[shape].typeName != "BlendShape"
        {
            primitive.targets.add({})
            continue
        }

        for ref property in builder.stage.prims[shape].properties where property.name.startsWith("inbetweens:")
        {
            builder.ignore("USD blend shape inbetweens")
            break
        }

        let offsetOf = try sparseOffsets(ref builder.stage.prims[shape], shapePath, pointCount)
        var target: MorphTarget
        target.positions = try spreadOffsets(ref builder.stage.prims[shape], shapePath, "offsets", offsetOf.toSlice(), pointOf)
        target.normals   = try spreadOffsets(ref builder.stage.prims[shape], shapePath, "normalOffsets", offsetOf.toSlice(), pointOf)
        primitive.targets.add(#move target)
    }
}

// Returns how many morphed vertices the meshes of `scene` hold.
private func morphedVertices(scene: *const Scene)->u64
{
    var result = 0_u64
    for ref mesh in scene.meshes
    {
        for ref primitive in mesh.primitives
        {
            result += primitive.targets.count * primitive.positions.count
        }
    }

    return result
}

// Returns the offset that moves each point of a sparse shape, or an empty array for a dense one,
// whose offsets are one per point.
private func sparseOffsets(shape: *const Prim, path: string, pointCount: u64)->Array!{u32} fail
{
    var result: #returntype
    let indices = shape.property("pointIndices")
    if indices == null or indices.value.count() == 0
    {
        return result
    }

    result.resize(pointCount)
    for ref offset in result
    {
        deref offset = NoOffset
    }

    let value = ref indices.value
    for index in value.count()
    {
        // A point past the last vertex belongs to no face of this primitive.
        let point = value.number(index)
        if point < 0
        {
            fail invalidError("USD blend shape \"%\" moves the negative point %", path, point)
        }

        if point < cast(f64, pointCount)
        {
            result[cast(u64, point)] = cast(u32, index)
        }
    }

    return result
}

// Returns the vectors of attribute `name` for every vertex, empty when the shape has none.
private func spreadOffsets(shape: *const Prim, path, name: string, offsetOf, pointOf: [..] const u32)->Array!{Vector3} fail
{
    var result: #returntype
    let property = shape.property(name)
    if property == null or property.value.count() == 0
    {
        return result
    }

    if elementLayout(property.value.type).count != 3
    {
        fail invalidError("USD blend shape \"%\" has \"%\" that are not vectors", path, name)
    }

    let numbers = property.value.floats()
    let count   = numbers.count / 3
    result.reserve(pointOf.count)
    for point in pointOf
    {
        let offset = offsetOf.count ? offsetOf[point] : point
        if offset == NoOffset
        {
            result.add({})
            continue
        }

        if offset >= count
        {
            fail invalidError("USD blend shape \"%\" has % \"%\", too few for point %", path, count, name, point)
        }

        let first = cast(u64, offset) * 3
        result.add({numbers[first], numbers[first + 1], numbers[first + 2]})
    }

    return result
}
