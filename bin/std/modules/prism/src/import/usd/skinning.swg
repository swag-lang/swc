#global namespace Usd

using Core, Core.Math

// Joints one vertex can lean on, and values per point its attributes can hold: more than any
// asset uses, so that one constant attribute cannot multiply the vertices without bound.
private const MaxInfluences  = 64_u64
private const MaxElementSize = 4096_u64

// One joint that moves a vertex.
private struct Influence
{
    joint:  u32
    weight: f32
}

// Adds to `primitive`, just built from the mesh `prim`, its joint influences and its morph
// targets. Vertex `v` of the primitive is point `pointOf[v]` of the mesh.
func skinPrimitive(builder: *SceneBuilder, prim: u32, primitive: *Primitive, pointOf: [..] const u32) fail
{
    let ancestors = ancestorsOf(builder, prim)
    try addInfluences(builder, prim, ancestors.toSlice(), primitive, pointOf)
    try addBlendShapes(builder, prim, primitive, pointOf)
}

// Returns property `name` of the nearest prim of `ancestors` that has it, as skinning properties
// are inherited.
func inheritedProperty(stage: *const Layer, ancestors: [..] const u32, name: string)->maybe *const Property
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
{
    if let own = inheritedProperty(stage, ancestors, "skel:joints") where own.value.count() > 0
    {
        return own.value.strings.toSlice()
    }

    let joints = stage.prims[skeleton].property("joints")
    return joints == null ? [] : joints.value.strings.toSlice()
}

private func addInfluences(builder: *SceneBuilder, prim: u32, ancestors: [..] const u32, primitive: *Primitive, pointOf: [..] const u32) fail
{
    let stage    = builder.stage
    let skeleton = inheritedTarget(builder, ancestors, "skel:skeleton", "Skeleton")
    let joints   = inheritedProperty(stage, ancestors, "primvars:skel:jointIndices")
    let weights  = inheritedProperty(stage, ancestors, "primvars:skel:jointWeights")
    if skeleton == NoPrim or joints == null or weights == null or pointOf.count == 0
    {
        return
    }

    let path         = stage.pathOf(prim)
    let jointValues  = constantValue(joints)
    let weightValues = constantValue(weights)
    if jointValues == null or weightValues == null or jointValues.count() == 0
    {
        return
    }

    let count = jointValues.count()
    if weightValues.count() != count
    {
        fail invalidError("USD mesh \"%\" has % joint indices and % joint weights", path, count, weightValues.count())
    }

    // Without an interpolation, one element for the whole mesh is told by its count.
    let size       = elementSizeOf(joints)
    let mode       = findField(joints.metadata.toSlice(), "interpolation")
    let isConstant = mode == null ? count == size : mode.text() == "constant"
    if size == 0 or count % size != 0 or (isConstant and count != size)
    {
        fail invalidError("USD mesh \"%\" has % joint indices for elements of %", path, count, size)
    }

    if size > MaxElementSize
    {
        fail limitError("USD mesh \"%\" has % joint indices per point, more than %", path, size, MaxElementSize)
    }

    if let method = inheritedProperty(stage, ancestors, "primvars:skel:skinningMethod") where method.value.text() == "dualQuaternion"
    {
        builder.ignore("USD dual quaternion skinning")
    }

    // Gather the influences of every vertex, then deal them four by four.
    let jointCount = boundJoints(stage, ancestors, skeleton).count
    var starts:     Array!{u64}
    var influences: Array!{Influence}
    var most       = 1_u64
    starts.reserve(pointOf.count + 1)
    for point, vertex in pointOf
    {
        if vertex % 65536 == 0
        {
            try checkImportCancellation("USD")
        }

        let start = influences.count
        let first = isConstant ? 0_u64 : cast(u64, point) * size
        starts.add(start)
        if first + size > count
        {
            fail invalidError("USD mesh \"%\" has no joint indices for point %", path, point)
        }

        try gatherInfluences(jointValues, weightValues, first, size, jointCount, path, ref influences)
        most = Math.max(most, influences.count - start)
        if most > MaxInfluences or influences.count > 4 * builder.options.maxVertices
        {
            fail limitError("USD mesh \"%\" leans on too many joints at point %", path, point)
        }
    }

    starts.add(influences.count)
    let sets = (most + 3) / 4
    if sets > builder.options.maxVertices / pointOf.count
    {
        fail limitError("USD mesh \"%\" exceeds the limit of % vertices with % influences each", path, builder.options.maxVertices, most)
    }

    for set in sets
    {
        var result: SkinInfluences
        result.joints.reserve(pointOf.count * 4)
        result.weights.reserve(pointOf.count)
        for vertex in pointOf.count
        {
            var weight: [4] f32
            for slot in 4
            {
                let index = starts[vertex] + set * 4 + slot
                let isSet = index < starts[vertex + 1]
                weight[slot] = isSet ? influences[index].weight : 0
                result.joints.add(isSet ? cast(u16, influences[index].joint) : 0)
            }

            result.weights.add({weight[0], weight[1], weight[2], weight[3]})
        }

        primitive.influences.add(#move result)
    }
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
            fail invalidError("USD mesh \"%\" leans on joint %, beyond the % joints it is bound to", path, joint, jointCount)
        }

        if influences.count - start > MaxInfluences
        {
            fail limitError("USD mesh \"%\" leans on more than % joints at one point", path, MaxInfluences)
        }

        // Keep the list sorted while it grows; it holds a handful of joints.
        influences.add({cast(u32, joint), weight})
        total += weight
        var place = influences.count - 1
        while place > start and influences[place - 1].weight < weight
        {
            influences[place] = influences[place - 1]
            place -= 1
        }

        influences[place] = {cast(u32, joint), weight}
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
