#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

// Points that the frames of one mesh can hold, and weights that its clip can.
private const MinFramePoints = 8_000_000_u64
private func maxFramePoints()->u64 => hostLimit(MinFramePoints, 16)

private const MinFrameWeights = 4_000_000_u64
private func maxFrameWeights()->u64 => hostLimit(MinFrameWeights, 16)

// Vertices that the targets of a prim drawn with more of them than it has points can hold.
private const MinTargetVertices = 32_000_000_u64
private func maxTargetVertices()->u64 => hostLimit(MinTargetVertices, 32)

const AnimatedPointsFeature = "UsdGeomPointBased.points.timeSamples"

// Offsets of a mesh at full weight, over the points and corners it is drawn with.
struct PointTarget
{
    positions:     Array!{Vector3}     // Offset of each point, or empty.
    normalOffsets: Array!{Vector3}     // Offset of the normal of each point, or empty.
    normals:       Primvar             // Normals at full weight, when the surface turns with its points.
}

// The positions of an animated mesh, as offsets from the ones it is built with.
struct PointFrames
{
    codes:   Array!{f64}                 // Time code of each target.
    offsets: Array!{Array!{Vector3}}     // Offsets of the control points, per target.
    clip:    AnimationSampler            // Weights of the targets in time: one at its own time, zero at the others.
}

// Reads the samples of the points of the prim `prim`, built at `points`. Between two samples points
// move straight, as weights that cross do. Empty for a mesh that does not move, or that is listed
// as ignored: one whose faces change, or that has too many samples to keep.
//
// The attributes `shaping` give a frame at each of their samples too, even where the points stay.
func readFrames(builder: *SceneBuilder, prim: u32, points: [..] const Vector3, shaping: Array!{*const Property} = {})->PointFrames fail
    where ends builder.scene.ignoredExtensions
{
    var result: #returntype
    let element = ref builder.stage.prims[prim]
    var inputs: Array!{*const Property}
    if let property = element.property("points") where property.sampleCount() > 1
    {
        inputs.add(property)
    }

    // Values of the shaping attributes that change, for the mesh as built.
    let firstShaping = inputs.count
    var rest: Array!{Array!{f32}}
    for property in shaping where property.varies()
    {
        inputs.add(property)
        rest.add(property.floatsAt(builder.timeStart))
    }

    if inputs.isEmpty()
    {
        return result
    }

    let feature = firstShaping ? String.from(AnimatedPointsFeature) : Format.toString("UsdGeom%.%.timeSamples", element.typeName, inputs[0].name)
    var codes: Array!{f64}
    for input in inputs
    {
        codes.add(input.samples.times[0 until input.sampleCount()])
    }

    if inputs.count > 1
    {
        codes.sort()
    }

    var count = 0_u64
    for code, index in codes where index == 0 or code != codes[index - 1]
    {
        codes[count] = code
        count        += 1
    }

    codes.resize(count)

    for name in ["faceVertexCounts", "faceVertexIndices", "surfaceFaceVertexIndices", "tetVertexIndices", "curveVertexCounts", "uKnots", "vKnots"]
    {
        if let faces = element.property(name) where faces.sampleCount() > 1
        {
            builder.ignore(feature)
            return result
        }
    }

    if count > maxFramePoints() / points.count
    {
        builder.ignore(feature)
        return result
    }

    let path = builder.stage.pathOf(prim)
    var targets: Array!{u32}     // One more than the target of each time, zero for the mesh as built.
    for code in codes
    {
        try checkImportCancellation("USD")

        // Two time codes can fall on the same second once rounded.
        let time = builder.seconds(code)
        if not Math.isFinite(time) or (not result.clip.times.isEmpty() and time <= result.clip.times.back())
        {
            continue
        }

        var offsets = try pointsOf(element, path, code)
        if offsets.count != points.count
        {
            builder.ignore(feature)
            return {}
        }

        var isMoved: bool
        for values, index in rest
        {
            let current = inputs[firstShaping + index].floatsAt(code)
            isMoved = isMoved or not Slice.equals(current.toSlice(), values.toSlice())
        }

        for ref offset, point in offsets
        {
            deref offset = deref offset - points[point]
            isMoved      = isMoved or not offset.isZero()
        }

        result.clip.times.add(time)
        if isMoved
        {
            result.codes.add(code)
            result.offsets.add(#move offsets)
        }

        targets.add(isMoved ? cast(u32, result.codes.count) : 0)
    }

    if result.codes.count > maxFrameWeights() / Math.max(targets.count, 1_u64)
    {
        builder.ignore(feature)
        return {}
    }

    result.clip.components = cast(u32, result.codes.count)
    result.clip.values.resize(targets.count * result.codes.count)
    for target, key in targets where target != 0
    {
        result.clip.values[key * result.codes.count + target - 1] = 1
    }

    return result
}

// Reads the frames of `prim`, of which each target takes `vertexCount` vertices.
func readFramesOf(builder: *SceneBuilder, prim: u32, points: [..] const Vector3, vertexCount: u64, shaping: Array!{*const Property} = {})->PointFrames fail
    where ends builder.scene.ignoredExtensions
{
    let result = try readFrames(builder, prim, points, shaping)
    if result.codes.count > maxTargetVertices() / Math.max(vertexCount, 1_u64)
    {
        builder.ignore(AnimatedPointsFeature)
        return {}
    }

    return result
}

// Returns the target that brings a primitive from `positions` and `normals` to those of `goal`,
// which has the same vertices.
func targetTo(positions, normals, goalPositions, goalNormals: [..] const Vector3)->MorphTarget
{
    Swag.assert(goalPositions.count == positions.count and goalNormals.count == normals.count)
    var result: #returntype
    for position, vertex in positions
    {
        result.positions.add(goalPositions[vertex] - position)
        result.normals.add(goalNormals[vertex] - normals[vertex])
    }

    return result
}

// Returns the frames that the blend shapes of the gprim `prim` make over its control points at
// `points`, for one that builds its triangles anew around them: one per morph target, holding the
// offset of every point, without a clip, since the weights animate the node. Each target takes
// `vertexCount` vertices. Empty when the prim has no blend shape, or when they are too large to keep.
//
// `turnsNormals` tells that the gprim is drawn along authored normals, which the offsets of the
// normals do not reach.
func readShapeFrames(builder: *SceneBuilder, prim: u32, points: [..] const Vector3, vertexCount: u64, turnsNormals: bool = false)->PointFrames fail
    where ends builder.scene.ignoredExtensions
{
    var result: #returntype
    var shapes = try readBlendShapes(builder, prim, points.count)
    if shapes.isEmpty()
    {
        return result
    }

    let limit = builder.options.maxVertices
    let held  = morphedVertices(ref builder.scene)
    if held > limit or shapes.count > (limit - held) / Math.max(vertexCount, 1_u64)
    {
        return result
    }

    reportAnimatedPoints(builder, prim)
    for ref shape in shapes
    {
        if turnsNormals and not shape.normals.isEmpty()
        {
            builder.ignore(Format.toString("UsdSkelBlendShape.normalOffsets of UsdGeom%", builder.stage.prims[prim].typeName))
        }

        var offsets = shape.positions
        offsets.resize(points.count)
        result.offsets.add(#move offsets)
        result.codes.add(builder.timeStart)
    }

    return result
}

// Lists the animated points of a gprim that has blend shapes: its targets are those of the shapes.
func reportAnimatedPoints(builder: *SceneBuilder, prim: u32)
    where ends builder.scene.ignoredExtensions
{
    if let points = builder.stage.prims[prim].property("points") where points.varies()
    {
        builder.ignore(AnimatedPointsFeature)
    }
}

// Returns the blend shapes of the mesh `prim` over its `pointCount` control points.
func readBlendShapes(builder: *SceneBuilder, prim: u32, pointCount: u64)->Array!{MorphTarget} fail
{
    var points:  Array!{u32}
    var control: Primitive
    points.reserve(pointCount)
    for point in pointCount
    {
        points.add(cast(u32, point))
    }

    try addBlendShapes(builder, prim, ref control, points.toSlice())
    return #move control.targets
}
