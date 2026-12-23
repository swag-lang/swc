#global namespace Usd

using Core, Core.Math

// Points that the frames of one mesh can hold, and weights that its clip can.
private const MaxFramePoints  = 8_000_000_u64
private const MaxFrameWeights = 4_000_000_u64

// Vertices that the targets of a prim drawn with more of them than it has points can hold.
private const MaxTargetVertices = 32_000_000_u64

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
func readFrames(builder: *SceneBuilder, prim: u32, points: [..] const Vector3)->PointFrames fail
{
    const Feature = AnimatedPointsFeature
    var result: #returntype
    let element  = ref builder.stage.prims[prim]
    let property = element.property("points")
    let count    = property == null ? 0_u64 : property.sampleCount()
    if count < 2
    {
        return result
    }

    for name in ["faceVertexCounts", "faceVertexIndices", "surfaceFaceVertexIndices", "tetVertexIndices", "curveVertexCounts", "uKnots", "vKnots"]
    {
        if let faces = element.property(name) where faces.sampleCount() > 1
        {
            builder.ignore(Feature)
            return result
        }
    }

    if count > MaxFramePoints / points.count
    {
        builder.ignore(Feature)
        return result
    }

    let path = builder.stage.pathOf(prim)
    var targets: Array!{u32}     // One more than the target of each time, zero for the mesh as built.
    for code in property!.samples.times.toSlice()[to count - 1]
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
            builder.ignore(Feature)
            return {}
        }

        var isMoved: bool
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

    if result.codes.count > MaxFrameWeights / Math.max(targets.count, 1_u64)
    {
        builder.ignore(Feature)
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
func readFramesOf(builder: *SceneBuilder, prim: u32, points: [..] const Vector3, vertexCount: u64)->PointFrames fail
{
    let result = try readFrames(builder, prim, points)
    if result.codes.count > MaxTargetVertices / Math.max(vertexCount, 1_u64)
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
