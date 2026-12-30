#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// Sets of four joints that the renderer blends.
private const MaxInfluenceSets = 4_u32

// One joint moving one point of a mesh.
struct JointInfluence
{
    point:  u32
    joint:  u32
    weight: f32
}

// The joints that move each point of a mesh, strongest first.
struct JointInfluences
{
    starts:     Array!{u32}     // Influences of point `i`: `starts[i] until starts[i + 1]`.
    influences: Array!{JointInfluence}
    sets:       u32     // Sets of four needed by the most influenced point.
}

impl JointInfluences
{
    // Sorts `influences` over `pointCount` points, and keeps the strongest of each one, scaled to add
    // up to one. Every weight is positive.
    func create(influences: *Array!{JointInfluence}, pointCount: u64)->JointInfluences
    {
        influences.sort(func(x, y: JointInfluence)->s32
        {
            if x.point != y.point
            {
                return x.point <=> y.point
            }

            return x.weight != y.weight ? y.weight <=> x.weight : x.joint <=> y.joint
        })

        var result: #returntype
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

    // Gives the vertices of `primitive` their joints. `origins` names the point of each vertex. One
    // that no joint moves follows `ownJoint`. Reports whether one does.
    mtd const apply(primitive: *Primitive, origins: [..] const u32, ownJoint: u32)->bool
        where ends primitive.influences
    {
        var result = false
        primitive.influences.resize(.sets)
        for ref set in primitive.influences
        {
            set.joints.resize(origins.count * 4)
            set.weights.resize(origins.count)
        }

        for point, vertex in origins
        {
            let start = .starts[point]
            let count = .starts[point + 1] - start
            if not count
            {
                result = true
                primitive.influences[0].joints[vertex * 4] = cast(u16, ownJoint)
                primitive.influences[0].weights[vertex]    = {1, 0, 0, 0}
                continue
            }

            for index in start until start + count where .influences[index].joint == ownJoint
            {
                result = true
            }

            for ref set, index in primitive.influences
            {
                var weights: [4] f32
                for slot in 4_u32 where index * 4 + slot < count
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
