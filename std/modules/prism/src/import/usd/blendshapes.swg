#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

// Marks a point that a sparse blend shape does not move.
private const NoOffset = Swag.U32.Max

// Closeness to zero or one that makes the weight of an inbetween invalid, as in OpenUSD.
private const WeightTolerance = 1e-6

// A shape that a blend shape goes through on its way to the full one.
struct Inbetween
{
    name:   string     // Attribute of its offsets, in the prim of the blend shape.
    weight: f32        // Weight of the blend shape that shows it alone.
}

// How the weight of one blend shape spreads over its morph targets: the full shape, then its
// inbetweens by weight.
//
// The shape follows straight lines through the rest pose at zero, each inbetween at its weight and
// the full shape at one. The first and the last line go on beyond their ends.
struct ShapeWeights
{
    // One point of the path: a weight, and the morph target that is alone there.
    struct Knot
    {
        weight: f32
        target: u32 = Swag.U32.Max     // `Swag.U32.Max` for the rest pose.
    }

    knots: Array!{Knot}     // By increasing weight, at least two.
}

impl ShapeWeights
{
    func create(inbetweens: [..] const Inbetween)->ShapeWeights
    {
        var result: #returntype
        result.knots.add({0, Swag.U32.Max})
        result.knots.add({1, 0})
        for inbetween, index in inbetweens
        {
            var place = result.knots.count
            while place > 0 and result.knots[place - 1].weight > inbetween.weight
            {
                place -= 1
            }

            result.knots.insertAt(place, Knot{inbetween.weight, cast(u32, index + 1)})
        }

        return result
    }

    mtd const targetCount()->u64 => .knots.count - 1

    // Writes in `result` the weight of each target when the one of the blend shape is `weight`.
    mtd const spread(weight: f32, result: [..] f32)
    {
        for ref value in result
        {
            deref value = 0
        }

        var first = 0_u64
        while first + 2 < .knots.count and .knots[first + 1].weight <= weight
        {
            first += 1
        }

        let from  = .knots[first]
        let other = .knots[first + 1]
        let span  = other.weight - from.weight
        let t     = span > 0 ? (weight - from.weight) / span : 1_f32
        if from.target != Swag.U32.Max
        {
            result[from.target] = 1 - t
        }

        if other.target != Swag.U32.Max
        {
            result[other.target] = t
        }
    }

    // Adds to `times` those between `start` and `end` where the path turns, while the weight goes
    // from `from` to `goal`.
    mtd const addTurns(start, end, from, goal: f32, times: *Array!{f32})
        where ends times
    {
        for index in 1 until .knots.count - 1
        {
            let turn = .knots[index].weight
            if (turn - from) * (turn - goal) < 0
            {
                times.add(start + (end - start) * ((turn - from) / (goal - from)))
            }
        }
    }
}

// Returns the inbetweens of the blend shape `shape` by increasing weight. OpenUSD ignores the ones
// at zero and one, and so the ones without a weight.
func inbetweensOf(shape: *const Prim)->Array!{Inbetween}
{
    const Namespace = "inbetweens:"
    var result: #returntype
    for ref property in shape.properties where property.name.startsWith(Namespace)
    {
        let name   = property.name.toString()
        let field  = findField(property.metadata.toSlice(), "weight")
        let weight = field == null ? 0_f64 : field.number(0)
        if Utf8.contains(name[Namespace.count to], ":") or
           not Math.isFinite(weight) or
           Math.abs(weight) < WeightTolerance or
           Math.abs(weight - 1) < WeightTolerance
        {
            continue
        }

        var place = result.count
        while place > 0 and result[place - 1].weight > weight
        {
            place -= 1
        }

        result.insertAt(place, Inbetween{name, cast(f32, weight)})
    }

    return result
}

// Returns how the weight of each blend shape of the mesh `prim` spreads over the morph targets
// that [[addBlendShapes]] makes.
func shapeWeightsOf(builder: *const SceneBuilder, prim: u32)->Array!{ShapeWeights}
{
    var result: #returntype
    if let shapes = builder.stage.prims[prim].property("skel:blendShapeTargets")
    {
        for path in authoredTargets(shapes)
        {
            let shape = blendShapeAt(builder, deref path)
            result.add(ShapeWeights.create(shape == NoPrim ? [] : inbetweensOf(ref builder.stage.prims[shape]).toSlice()))
        }
    }

    return result
}

private func blendShapeAt(builder: *const SceneBuilder, path: string)->u32
{
    let result = builder.findPrim(path)
    return result != NoPrim and builder.stage.prims[result].typeName == "BlendShape" ? result : NoPrim
}

// Adds to `primitive` the morph targets of the blend shapes of the mesh `prim`, in the order the
// mesh lists them: the full shape, then its inbetweens by weight. A blend shape that cannot be
// found leaves an empty target, so that the weights keep their places.
func addBlendShapes(builder: *SceneBuilder, prim: u32, primitive: *Primitive, pointOf: [..] const u32) fail
    where ends primitive.targets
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
    var targetCount: u64
    for shape in shapeWeightsOf(builder, prim)
    {
        targetCount += shape.targetCount()
    }

    if held > limit or (pointOf.count and targetCount > (limit - held) / pointOf.count)
    {
        fail limitError("USD mesh \"%\" exceeds the limit of % vertices with its % blend shapes", path, limit, targetCount)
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
        let index     = blendShapeAt(builder, shapePath)
        if index == NoPrim
        {
            primitive.targets.add({})
            continue
        }

        let shape    = ref builder.stage.prims[index]
        let offsetOf = try sparseOffsets(shape, shapePath, pointCount)
        var target: MorphTarget
        target.positions = try spreadOffsets(shape, shapePath, "offsets", offsetOf.toSlice(), pointOf)
        target.normals   = try spreadOffsets(shape, shapePath, "normalOffsets", offsetOf.toSlice(), pointOf)
        primitive.targets.add(#move target)
        for inbetween in inbetweensOf(shape)
        {
            let normals = Format.toString("%:normalOffsets", inbetween.name)
            var between: MorphTarget
            between.positions = try spreadOffsets(shape, shapePath, inbetween.name, offsetOf.toSlice(), pointOf)
            between.normals   = try spreadOffsets(shape, shapePath, normals, offsetOf.toSlice(), pointOf)
            primitive.targets.add(#move between)
        }
    }
}

// Returns how many morphed vertices the meshes of `scene` hold.
func morphedVertices(scene: *const Scene)->u64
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
