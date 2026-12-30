#global namespace Usd

using Core, Core.Math

// Joints one vertex can lean on, and values per point its attributes can hold: more than any
// asset uses, so that one constant attribute cannot multiply the vertices without bound.
private const MaxInfluences  = 64_u64
private const MaxElementSize = 4096_u64

// Joints that a point added by subdivision, or a sample of curves or patches, keeps of those of the
// points it mixes.
private const MaxMixedInfluences = 8_u64

private const CancellationPoint = 65536_u64

// One joint that moves a vertex.
private struct Influence
{
    joint:  u32
    weight: f32
}

// The joints that move each point of a gprim. One without a skeleton has no point.
struct PointInfluences
{
    private starts:     Array!{u64}     // First influence of each point, then the number of influences.
    private influences: Array!{Influence}
    private jointCount: u64
    isRigid: bool     // Whether one element holds for the whole gprim, which needs no points.
}

// Returns property `name` of the nearest prim of `ancestors` that has it, as skinning properties
// are inherited.
func inheritedProperty(stage: *const Layer, ancestors: [..] const u32, name: string)->maybe *const Property
    where result from stage
{
    for ancestor in ancestors
    {
        if let property = stage.prims[ancestor].property(name)
        {
            return property
        }
    }

    return null
}

// Returns the prim that the inherited relationship `name` targets, when its type is `typeName`,
// else `NoPrim`.
func inheritedTarget(builder: *const SceneBuilder, ancestors: [..] const u32, name, typeName: string)->u32
{
    let property = inheritedProperty(builder.stage, ancestors, name)
    if property == null
    {
        return NoPrim
    }

    let prim = builder.findPrim(targetAt(property, 0))
    return prim != NoPrim and builder.stage.prims[prim].typeName == typeName ? prim : NoPrim
}

// Returns the names of the joints that the influences of a mesh index: its own list, else the
// one of its skeleton.
func boundJoints(stage: *const Layer, ancestors: [..] const u32, skeleton: u32)->[..] const String
    where result from stage
{
    if let own = inheritedProperty(stage, ancestors, "skel:joints") where own.value.count() > 0
    {
        return own.value.strings.toSlice()
    }

    let joints = stage.prims[skeleton].property("joints")
    return joints == null ? [] : joints.value.strings.toSlice()
}

// Returns the joints that move the `pointCount` points of the gprim `prim`. The points past the ones
// the file gives joints to have none.
func readInfluences(builder: *SceneBuilder, prim: u32, pointCount: u64)->PointInfluences fail
{
    var result: #returntype
    let stage     = builder.stage
    let ancestors = ancestorsOf(builder, prim)
    let around    = ancestors.toSlice()
    let skeleton  = inheritedTarget(builder, around, "skel:skeleton", "Skeleton")
    let joints    = inheritedProperty(stage, around, "primvars:skel:jointIndices")
    let weights   = inheritedProperty(stage, around, "primvars:skel:jointWeights")
    if skeleton == NoPrim or joints == null or weights == null or pointCount == 0
    {
        return result
    }

    let path         = stage.pathOf(prim)
    let jointValues  = constantValue(joints)
    let weightValues = constantValue(weights)
    if jointValues == null or weightValues == null or jointValues.count() == 0
    {
        return result
    }

    let count = jointValues.count()
    if weightValues.count() != count
    {
        fail invalidError("USD prim \"%\" has % joint indices and % joint weights", path, count, weightValues.count())
    }

    // Without an interpolation, one element for the whole mesh is told by its count.
    let size       = elementSizeOf(joints)
    let mode       = findField(joints.metadata.toSlice(), "interpolation")
    let isConstant = mode == null ? count == size : mode.text() == "constant"
    if size == 0 or count % size != 0 or (isConstant and count != size)
    {
        fail invalidError("USD prim \"%\" has % joint indices for elements of %", path, count, size)
    }

    if size > MaxElementSize
    {
        fail limitError("USD prim \"%\" has % joint indices per point, more than %", path, size, MaxElementSize)
    }

    if let method = inheritedProperty(stage, around, "primvars:skel:skinningMethod") where method.value.text() == "dualQuaternion"
    {
        builder.ignore("USD dual quaternion skinning")
    }

    result.jointCount = boundJoints(stage, around, skeleton).count
    result.isRigid    = isConstant
    result.starts.reserve(pointCount + 1)
    for point in pointCount
    {
        if point % CancellationPoint == 0
        {
            try checkImportCancellation("USD")
        }

        let start = result.influences.count
        let first = isConstant ? 0_u64 : point * size
        result.starts.add(start)
        if first + size > count
        {
            continue
        }

        try gatherInfluences(jointValues, weightValues, first, size, result.jointCount, path, ref result.influences)
        if result.influences.count - start > MaxInfluences or result.influences.count > 4 * builder.options.maxVertices
        {
            fail limitError("USD prim \"%\" leans on too many joints at point %", path, point)
        }
    }

    result.starts.add(result.influences.count)
    return result
}

impl PointInfluences
{
    mtd const isPresent()->bool => not .starts.isEmpty()

    // Returns the influences of the rows of `stencils`, which mix those of these points. A row keeps
    // its heaviest joints only.
    mtd const mixed(stencils: *const Stencils)->PointInfluences
    {
        var result:  #returntype
        var sums:    Array!{f32}     // Weight of each joint in the row.
        var touched: Array!{u32}     // Joints with one.
        result.jointCount = .jointCount
        result.isRigid    = .isRigid
        sums.resize(.jointCount)
        result.starts.reserve(stencils.rowCount() + 1)
        for row in stencils.rowCount()
        {
            touched.clear()
            for term in stencils.starts[row] until stencils.starts[row + 1]
            {
                let source = cast(u64, stencils.sources[term])
                let isRow  = source >= stencils.inputCount
                let owner  = isRow ? ref result : me
                let index  = isRow ? source - stencils.inputCount : source
                for at in owner.starts[index] until owner.starts[index + 1]
                {
                    let influence = owner.influences[at]
                    let weight    = influence.weight * stencils.weights[term]
                    // The weights of a Catmull-Rom curve go both ways, and add up per joint.
                    if weight != 0
                    {
                        if sums[influence.joint] == 0
                        {
                            touched.add(influence.joint)
                        }

                        sums[influence.joint] += weight
                    }
                }
            }

            result.addRow(ref sums, touched.toSlice())
        }

        result.starts.add(result.influences.count)
        return result
    }

    // Adds a point leaning on the joints `touched` by their `sums`, which are cleared.
    private mtd addRow(sums: *Array!{f32}, touched: [..] const u32)
    {
        let start = .influences.count
        .starts.add(start)
        for joint in touched
        {
            let weight = sums[joint]
            sums[joint] = 0

            // A joint listed twice, after its terms canceled, is added once.
            if weight <= 0
            {
                continue
            }

            insertInfluence(ref .influences, start, {joint, weight})
            if .influences.count - start > MaxMixedInfluences
            {
                .influences.removeBack()
            }
        }

        var total = 0_f32
        for index in start until .influences.count
        {
            total += .influences[index].weight
        }

        for index in start until .influences.count
        {
            .influences[index].weight /= total
        }
    }

    // Gives `primitive`, a part of the gprim `prim`, the joints of its vertices, four by four. Its
    // vertex `v` is at the point `pointOf[v]`.
    mtd const deal(builder: *const SceneBuilder, prim: u32, primitive: *Primitive, pointOf: [..] const u32) fail
        where ends primitive.influences
    {
        var most = 1_u64
        for point in pointOf
        {
            let count = .starts[point + 1] - .starts[point]
            if count == 0
            {
                fail invalidError("USD prim \"%\" has no joint indices for point %", builder.stage.pathOf(prim), point)
            }

            most = Math.max(most, count)
        }

        let sets = (most + 3) / 4
        if pointOf.count and sets > builder.options.maxVertices / pointOf.count
        {
            fail limitError("USD prim \"%\" exceeds the limit of % vertices with % influences each",
                            builder.stage.pathOf(prim),
                            builder.options.maxVertices,
                            most)
        }

        for set in sets
        {
            var result: SkinInfluences
            result.joints.reserve(pointOf.count * 4)
            result.weights.reserve(pointOf.count)
            for point in pointOf
            {
                var weight: [4] f32
                for slot in 4_u32
                {
                    let index = .starts[point] + set * 4 + slot
                    let isSet = index < .starts[point + 1]
                    weight[slot] = isSet ? .influences[index].weight : 0
                    result.joints.add(isSet ? cast(u16, .influences[index].joint) : 0)
                }

                result.weights.add({weight[0], weight[1], weight[2], weight[3]})
            }

            primitive.influences.add(#move result)
        }
    }
}

// Adds `influence` to the end of `influences`, sorted by weight from `start`: a handful of joints.
private func insertInfluence(influences: *Array!{Influence}, start: u64, influence: Influence)
{
    influences.add(influence)
    var place = influences.count - 1
    while place > start and influences[place - 1].weight < influence.weight
    {
        influences[place] = influences[place - 1]
        place -= 1
    }

    influences[place] = influence
}

// Appends the joints with a weight among the `size` values from `first`, the heaviest first,
// with weights that add up to one.
private func gatherInfluences(joints, weights: *const Value, first, size, jointCount: u64, path: string, influences: *Array!{Influence}) fail
{
    let start = influences.count
    var total = 0_f32
    for index in first until first + size
    {
        let weight = cast(f32, weights.number(index))
        if not (weight > 0) or not Math.isFinite(weight)
        {
            continue
        }

        let joint = joints.number(index)
        if joint < 0 or joint >= cast(f64, jointCount) or joint > Swag.U16.Max
        {
            fail invalidError("USD prim \"%\" leans on joint %, beyond the % joints it is bound to", path, joint, jointCount)
        }

        if influences.count - start > MaxInfluences
        {
            fail limitError("USD prim \"%\" leans on more than % joints at one point", path, MaxInfluences)
        }

        insertInfluence(influences, start, {cast(u32, joint), weight})
        total += weight
    }

    // A vertex without weights follows the first joint rather than collapse to the origin.
    if influences.count == start
    {
        influences.add({0, 1})
        return
    }

    for index in start until influences.count
    {
        influences[index].weight /= total
    }
}

// Returns the number of values each element of a primvar takes.
private func elementSizeOf(property: *const Property)->u64
{
    let field = findField(property.metadata.toSlice(), "elementSize")
    if field == null
    {
        return 1
    }

    let size = field.number(0)
    return size >= 1 and size <= cast(f64, Swag.U32.Max) ? cast(u64, size) : 0
}
