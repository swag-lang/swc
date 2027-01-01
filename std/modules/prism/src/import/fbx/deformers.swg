#global namespace Fbx

using Core, Core.Math

private const MinInfluences = 64 * 1024 * 1024_u64
private func maxInfluences()->u64 => hostLimit(MinInfluences, 16)

private const MinFullWeights = 16 * 1024 * 1024_u64
private func maxFullWeights()->u64 => hostLimit(MinFullWeights, 8)

// One bone of a skin.
struct Cluster
{
    bone:        u32           // Model object that moves the vertices.
    inverseBind: Matrix4x4     // From the space of the mesh model to that of the bone, for row vectors.
}

// The joints that move each control point of a geometry, strongest first.
struct PointWeights
{
    clusters: Array!{Cluster}
    points:   JointInfluences
}

// One morph target of a geometry. A channel with shapes in between gives one target per shape: its
// percentage blends the two shapes around it, or continues the last blend beyond them.
struct ShapeTarget
{
    channel:  u32      // `BlendShapeChannel` object holding the percentage.
    shape:    u32      // `Shape` geometry holding the offsets.
    full:     f64      // Percentage at which the shape shows alone.
    lower:    f64      // Where the neighbor below shows alone, or `full` without one.
    upper:    f64      // Where the neighbor above shows alone, or `full` without one.
    start:    f64      // The shape shows only above this percentage,
    stop:     f64      // and below this one.
    isScaled: bool     // Whether the channel scales the offset of each vertex, as Blender writes it.
}

impl PointWeights
{
    // Reads every skin deformer of geometry `object`, which has `pointCount` control points.
    func read(graph: *const ObjectGraph, object: u32, pointCount: u64)->PointWeights fail
    {
        let document = graph.document
        var result:     #returntype
        var influences: Array!{JointInfluence}
        for skin in graph.childrenOf(object) where graph.objects[skin.object].kind == .Deformer and graph.classOf(skin.object) == "Skin"
        {
            for cluster in graph.childrenOf(skin.object) where graph.classOf(cluster.object) == "Cluster"
            {
                // A cluster of a bone the file leaves out, or without vertices, moves nothing.
                let bone   = graph.childOf(cluster.object, .Model)
                let points = try document.integers(graph.member(cluster.object, "Indexes"), pointCount)
                if bone == Missing or points.isEmpty()
                {
                    continue
                }

                let weights = try document.reals(graph.member(cluster.object, "Weights"), pointCount)
                if weights.count != points.count
                {
                    fail invalidError("FBX cluster % has % weights for % vertices", graph.idOf(cluster.object), weights.count, points.count)
                }

                if result.clusters.count >= Swag.U16.Max
                {
                    fail limitError("FBX geometry % exceeds the limit of % joints", graph.idOf(object), Swag.U16.Max)
                }

                if points.count > maxInfluences() - influences.count
                {
                    fail limitError("FBX geometry % exceeds the limit of % joint influences", graph.idOf(object), maxInfluences())
                }

                let joint = cast(u32, result.clusters.count)
                result.clusters.add({bone, try readMatrix(graph, cluster.object)})
                for point, index in points
                {
                    if cast #bit (u64, point) >= pointCount
                    {
                        fail invalidError("FBX cluster % refers to vertex % of %", graph.idOf(cluster.object), point, pointCount)
                    }

                    let weight = cast(f32, weights[index])
                    if weight > 0 and Math.isFinite(weight)
                    {
                        influences.add({cast(u32, point), joint, weight})
                    }
                }
            }
        }

        if result.clusters.isEmpty()
        {
            return result
        }

        result.points = JointInfluences.create(ref influences, pointCount)
        return result
    }

    // Reads the matrix that takes the mesh to the space of the bone when they were bound.
    private func readMatrix(graph: *const ObjectGraph, cluster: u32)->Matrix4x4 fail
    {
        let values = try graph.document.reals(graph.member(cluster, "Transform"), 16)
        if values.count != 16
        {
            fail invalidError("FBX cluster % has no bind matrix", graph.idOf(cluster))
        }

        // Column-major for column vectors, read in order into rows: the same transform for row vectors.
        var result: #returntype
        for value, index in values
        {
            result.m[index / 4, index % 4] = cast(f32, value)
            if not Math.isFinite(result.m[index / 4, index % 4])
            {
                fail invalidError("FBX cluster % has a bind matrix that is not finite", graph.idOf(cluster))
            }
        }

        return result
    }
}

impl PointWeights
{
    // Gives the vertices of `part` their joints. A vertex no bone moves follows the joint after the
    // clusters, which stands for the model placing the mesh. Reports whether one does.
    mtd const apply(part: *MeshPart)->bool
        where ends part.primitive.influences
            => .points.apply(ref part.primitive, part.origins.toSlice(), cast(u32, .clusters.count))
}

impl ShapeTarget
{
    // Lists the shapes of every blend shape channel of geometry `object`.
    func readAll(graph: *const ObjectGraph, object: u32)->Array!{ShapeTarget} fail
    {
        var result: #returntype
        for blend in graph.childrenOf(object) where graph.objects[blend.object].kind == .Deformer and graph.classOf(blend.object) == "BlendShape"
        {
            for channel in graph.childrenOf(blend.object) where graph.classOf(channel.object) == "BlendShapeChannel"
            {
                try readChannel(graph, channel.object, ref result)
            }
        }

        return result
    }

    // Adds the shapes of `channel` to `result`, by increasing percentage.
    private func readChannel(graph: *const ObjectGraph, channel: u32, result: *Array!{ShapeTarget}) fail
    {
        let stated = try graph.document.reals(graph.member(channel, "FullWeights"), maxFullWeights())
        var shapes: Array!{ShapeTarget}
        for link in graph.childrenOf(channel) where graph.objects[link.object].kind == .Geometry
        {
            shapes.add({channel: channel, shape: link.object, full: 100})
        }

        // Blender keeps no shape in between and writes one number per vertex instead.
        for ref shape, index in shapes
        {
            if stated.count == shapes.count and stated[index] != 0
            {
                shape.full = stated[index]
            }

            shape.isScaled = shapes.count == 1 and stated.count > 1
        }

        // The mesh without any shape stands at zero, among them.
        shapes.add({channel: channel, shape: Missing})
        shapes.sort(func(x, y: ShapeTarget)->s32 => x.full != y.full ? x.full <=> y.full : x.shape <=> y.shape)

        // Of shapes that share a percentage, the last one of the file shows.
        var count = 0_u64
        for shape, index in shapes
        {
            if index and shape.full == shapes[count - 1].full
            {
                count -= 1
            }

            shapes[count] = shape
            count         += 1
        }

        shapes.resize(count)
        for ref shape, index in shapes where shape.shape != Missing
        {
            shape.lower = index ? shapes[index - 1].full : shape.full
            shape.upper = index + 1 < count ? shapes[index + 1].full : shape.full
            shape.start = index > 1 ? shape.lower : Swag.F64.NegInf
            shape.stop  = index + 2 < count ? shape.upper : Swag.F64.Inf
            result.add(shape)
        }
    }

    // Returns the percentage of channel object `channel` at rest.
    func restPercent(graph: *const ObjectGraph, channel: u32)->f64
    {
        let source = graph.objects[channel].percent
        if source != Missing
        {
            return graph.document.real(source, graph.document.propertyValue())
        }

        let stated = graph.document.real(graph.member(channel, "DeformPercent"))
        return graph.realProperty(channel, "DeformPercent", stated)
    }

    // Returns the weight of this target when its channel stands at `percent`.
    mtd const weightAt(percent: f64)->f32
    {
        if percent <= .start or percent >= .stop
        {
            return 0
        }

        let isFalling = .upper > .full and (percent >= .full or .lower == .full)
        return cast(f32, isFalling ? (.upper - percent) / (.upper - .full) : (percent - .lower) / (.full - .lower))
    }
}

impl ShapeTarget
{
    // Adds this target to every part of a mesh. `slots` maps a control point to its offset, plus
    // one, and is left cleared.
    mtd const apply(graph: *const ObjectGraph, parts: [..] MeshPart, slots: [..] u32, budget: *MeshBudget) fail
    {
        let document   = graph.document
        let pointCount = slots.count
        let points     = try document.integers(graph.member(.shape, "Indexes"), pointCount)
        var offsets    = try document.reals(graph.member(.shape, "Vertices"), pointCount * 3)
        var normals    = try document.reals(graph.member(.shape, "Normals"), pointCount * 3)
        if offsets.count != points.count * 3
        {
            fail invalidError("FBX shape % has % coordinates for % vertices", graph.idOf(.shape), offsets.count, points.count)
        }

        if .isScaled
        {
            // One percentage per offset, in the order of the shape.
            let scales = try document.reals(graph.member(.channel, "FullWeights"), maxFullWeights())
            for ref offset, index in offsets where index / 3 < scales.count
            {
                deref offset *= scales[index / 3] / 100
            }

            for ref normal, index in normals where index / 3 < scales.count
            {
                deref normal *= scales[index / 3] / 100
            }
        }

        for point, index in points
        {
            if cast #bit (u64, point) >= pointCount
            {
                fail invalidError("FBX shape % refers to vertex % of %", graph.idOf(.shape), point, pointCount)
            }

            slots[cast(u64, point)] = cast(u32, index) + 1
        }

        func offsetAt(values: *const Array!{f64}, slot: u32)->Vector3
        {
            if not slot or cast(u64, slot) * 3 > values.count
            {
                return {}
            }

            let first  = cast(u64, slot - 1) * 3
            let result = Vector3{cast(f32, values[first]), cast(f32, values[first + 1]), cast(f32, values[first + 2])}
            return result.isFinite() ? result : {}
        }

        for ref part in parts
        {
            let count = part.origins.count
            if count > budget.offsets
            {
                fail limitError("FBX scene exceeds the limit on morph target offsets")
            }

            budget.offsets -= count
            var target: MorphTarget
            target.positions.reserve(count)
            for point in part.origins
            {
                target.positions.add(offsetAt(ref offsets, slots[point]))
            }

            if not normals.isEmpty() and not part.primitive.normals.isEmpty()
            {
                target.normals.reserve(count)
                for point in part.origins
                {
                    target.normals.add(offsetAt(ref normals, slots[point]))
                }
            }

            part.primitive.targets.add(#move target)
        }

        for point in points
        {
            slots[cast(u64, point)] = 0
        }
    }
}
