#global namespace Fbx

using Core, Core.Math

private const MaxInfluenceSets = 4_u32     // Sets of four joints the renderer blends.
private const MaxInfluences    = 64 * 1024 * 1024_u64

// One joint moving one control point.
private struct Influence
{
    point:  u32
    joint:  u32
    weight: f32
}

// One bone of a skin.
struct Cluster
{
    bone:        u32           // Model object that moves the vertices.
    inverseBind: Matrix4x4     // From the space of the mesh model to that of the bone, for row vectors.
}

// The joints that move each control point of a geometry, strongest first.
struct PointWeights
{
    clusters:   Array!{Cluster}
    starts:     Array!{u32}     // Influences of point `i`: `starts[i] until starts[i + 1]`.
    influences: Array!{Influence}
    sets:       u32     // Sets of four needed by the most influenced point.
}

// One morph target of a geometry.
struct ShapeTarget
{
    channel: u32     // `BlendShapeChannel` object holding the weight.
    shape:   u32     // `Shape` geometry holding the offsets.
}

impl PointWeights
{
    // Reads every skin deformer of geometry `object`, which has `pointCount` control points.
    func read(graph: *const ObjectGraph, object: u32, pointCount: u64)->PointWeights fail
    {
        let document = graph.document
        var result:     #returntype
        var influences: Array!{Influence}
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

                if points.count > MaxInfluences - influences.count
                {
                    fail limitError("FBX geometry % exceeds the limit of % joint influences", graph.idOf(object), MaxInfluences)
                }

                let joint = cast(u32, result.clusters.count)
                result.clusters.add({bone, try readMatrix(graph, cluster.object)})
                for point, index in points
                {
                    if cast(u64, point) >= pointCount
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

        // Keep the strongest influences of each point, scaled to add up to one.
        influences.sort(func(x, y: Influence)->s32
        {
            if x.point != y.point
            {
                return x.point <=> y.point
            }

            return x.weight != y.weight ? y.weight <=> x.weight : x.joint <=> y.joint
        })

        result.starts.reserve(pointCount + 1)
        result.influences.reserve(influences.count)
        result.sets = 1
        var next = 0_u64
        for point in cast(u32, pointCount)
        {
            let start = cast(u32, result.influences.count)
            result.starts.add(start)
            var total: f32
            while next < influences.count and influences[next].point == point
            {
                if result.influences.count - start < MaxInfluenceSets * 4
                {
                    result.influences.add(influences[next])
                    total += influences[next].weight
                }

                next += 1
            }

            let count = cast(u32, result.influences.count) - start
            result.sets = Math.max(result.sets, (count + 3) / 4)
            for index in count
            {
                result.influences[start + index].weight /= total
            }
        }

        result.starts.add(cast(u32, result.influences.count))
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
    {
        var result = false
        part.primitive.influences.resize(.sets)
        for ref set in part.primitive.influences
        {
            set.joints.resize(part.origins.count * 4)
            set.weights.resize(part.origins.count)
        }

        for point, vertex in part.origins
        {
            let start = .starts[point]
            let count = .starts[point + 1] - start
            if not count
            {
                result = true
                part.primitive.influences[0].joints[vertex * 4] = cast(u16, .clusters.count)
                part.primitive.influences[0].weights[vertex]    = {1, 0, 0, 0}
                continue
            }

            for ref set, index in part.primitive.influences
            {
                var weights: [4] f32
                for slot in 4 where index * 4 + slot < count
                {
                    let influence = ref .influences[start + index * 4 + slot]
                    set.joints[vertex * 4 + slot] = cast(u16, influence.joint)
                    weights[slot] = influence.weight
                }

                set.weights[vertex] = {weights[0], weights[1], weights[2], weights[3]}
            }
        }

        return result
    }
}

impl ShapeTarget
{
    // Lists the blend shape channels of geometry `object`, one target each. A channel with shapes
    // in between keeps the last one, reached at full weight.
    func readAll(graph: *const ObjectGraph, object: u32)->Array!{ShapeTarget}
    {
        var result: #returntype
        for blend in graph.childrenOf(object) where graph.objects[blend.object].kind == .Deformer and graph.classOf(blend.object) == "BlendShape"
        {
            for channel in graph.childrenOf(blend.object) where graph.classOf(channel.object) == "BlendShapeChannel"
            {
                var shape = Missing
                for link in graph.childrenOf(channel.object) where graph.objects[link.object].kind == .Geometry
                {
                    shape = link.object
                }

                if shape != Missing
                {
                    result.add({channel.object, shape})
                }
            }
        }

        return result
    }

    // Returns the weight of channel object `channel` at rest, one for the full shape.
    func restWeight(graph: *const ObjectGraph, channel: u32)->f32
    {
        let stated = graph.document.real(graph.member(channel, "DeformPercent"))
        return cast(f32, graph.realProperty(channel, "DeformPercent", stated) / 100)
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
        let offsets    = try document.reals(graph.member(.shape, "Vertices"), pointCount * 3)
        let normals    = try document.reals(graph.member(.shape, "Normals"), pointCount * 3)
        if offsets.count != points.count * 3
        {
            fail invalidError("FBX shape % has % coordinates for % vertices", graph.idOf(.shape), offsets.count, points.count)
        }

        for point, index in points
        {
            if cast(u64, point) >= pointCount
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
