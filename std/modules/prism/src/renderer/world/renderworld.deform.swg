#global public

using Core, Core.Math

// Deformation of render world instances: skinning joint matrices and morph target weights.
//
// Every deformed instance owns one range of a single array of four-float elements, so that the
// deformation of a whole frame is one allocation that the renderer copies to the GPU at once and
// that the vertex shader indexes: the joints first, three elements per joint, then the morph
// weights, four per element.
//
// A joint matrix maps a vertex of the mesh, in bind space, to the space of the node that places
// the instance, for row vectors; element `c` of a joint holds column `c` of that matrix, whose
// last column is (0, 0, 0, 1). The node's own transform then applies as for any instance.
//
// The range of a joint holds either its joint matrix, given by
// [[Prism.RenderWorld.setJointMatrices]], or its pose, given by
// [[Prism.RenderWorld.setJointPoses]]: the joint's transform to the space of the node, which the
// renderer completes with the inverse bind matrix of the joint in the same layout, on the GPU
// when the device runs compute (`shaders/jointpalette.comp`), or with
// `jointMatrixColumns` otherwise.
impl RenderWorld
{
    // Number of elements used to round the primitive morph-offset storage size.
    internal const DeformationRow = 1024_u32

    // Sets the joint matrices that skin the instance `instance`, one per joint of its skin.
    //
    // `matrices` holds exactly the joint count the instance was added with; each maps bind space
    // to the space of the instance, for row vectors. Only the instance's own range is written, so
    // instances can be set from parallel jobs.
    mtd setJointMatrices(instance: InstanceHandle, matrices: [..] const Matrix4x4)
    {
        Swag.assert(.contains(instance), "the instance was removed")
        .writeJoints(instance.slot, NoSkin, matrices)
    }

    // Sets the joint poses that skin the instance `instance` with skin `skin` of the scene the
    // renderer uploaded, one per joint of that skin.
    //
    // Each pose maps the space of a joint to the space of the instance, for row vectors; the
    // renderer multiplies it by the joint's inverse bind matrix to get the joint matrix. Only the
    // instance's own range is written, so instances can be set from parallel jobs.
    mtd setJointPoses(instance: InstanceHandle, skin: u32, poses: [..] const Matrix4x4)
    {
        Swag.assert(.contains(instance), "the instance was removed")
        Swag.assert(skin != NoSkin, "joint poses need the skin of their inverse bind matrices")
        .writeJoints(instance.slot, skin, poses)
    }

    // Sets the morph target weights of the instance `instance`.
    //
    // `weights` holds at most the weight count the instance was added with; missing weights are
    // zero. Only the instance's own range is written.
    mtd setMorphWeights(instance: InstanceHandle, weights: [..] const f32)
    {
        Swag.assert(.contains(instance), "the instance was removed")
        let count = .weightCounts[instance.slot]
        Swag.assert(weights.count <= count, "at most one weight per morph target")
        if not count
        {
            return
        }

        let first   = .deformFirst[instance.slot] + .jointCounts[instance.slot] * 3
        let values  = cast([*] f32, ref .deformation[first])
        var changed = false
        for index in count
        {
            let weight = index < weights.count ? weights[index] : 0
            if values[index] != weight
            {
                values[index] = weight
                changed       = true
            }
        }

        if changed
        {
            .noteMotion(instance.slot)
            .logChange(instance.slot)
        }
    }

    // Sets the box that holds the instance `instance` in its own space, before its transform.
    //
    // A deformed mesh leaves its rest box: whoever deforms it gives the box of the deformed
    // vertices, or a larger one, so that culling never drops it while it is in view.
    mtd setLocalBounds(instance: InstanceHandle, bounds: Bounds)
    {
        Swag.assert(.contains(instance), "the instance was removed")
        let slot  = instance.slot
        let local = WorldBox.from(bounds)
        if .localBoxes[slot].center == local.center and .localBoxes[slot].extent == local.extent
        {
            return
        }

        .localBoxes[slot] = local
        .boxes[slot]      = .windBox(local, slot).transformed(.transforms[slot])
        .logChange(slot)
    }

    // Returns the number of joint matrices of the instance `instance`.
    mtd const jointCount(instance: InstanceHandle)->u32
    {
        Swag.assert(.contains(instance), "the instance was removed")
        return .jointCounts[instance.slot]
    }

    // Returns the number of morph weights of the instance `instance`.
    mtd const morphWeightCount(instance: InstanceHandle)->u32
    {
        Swag.assert(.contains(instance), "the instance was removed")
        return .weightCounts[instance.slot]
    }

    // Returns the skin whose inverse bind matrices complete the joint poses of the instance
    // `instance`, or `NoSkin` when its range holds joint matrices.
    mtd const jointSkin(instance: InstanceHandle)->u32
    {
        Swag.assert(.contains(instance), "the instance was removed")
        return .jointSkins[instance.slot]
    }
}

// Returns the first three columns of `matrix`, as the deformation array holds a joint: the last
// one is (0, 0, 0, 1).
internal func jointColumns(matrix: Matrix4x4)->[3] Vector4
{
    let m = matrix.m
    return [{m[0, 0], m[1, 0], m[2, 0], m[3, 0]}, {m[0, 1], m[1, 1], m[2, 1], m[3, 1]}, {m[0, 2], m[1, 2], m[2, 2], m[3, 2]}]
}

// Returns the joint matrix of a joint, in the three columns of the deformation array, from its
// pose and its inverse bind matrix in the same three columns: the inverse bind matrix, then the
// pose, for row vectors.
//
// This is the reference of `shaders/jointpalette.comp`, and how the renderer completes the
// poses on a device without compute.
internal func jointMatrixColumns(pose, inverseBind: [3] Vector4)->[3] Vector4
{
    // Column `c` of the product is the inverse bind matrix applied to column `c` of the pose: the
    // weighted sum of its columns, then the translation the pose's column carries.
    var result: [3] Vector4
    for column in 3
    {
        let p = pose[column]
        result[column] = inverseBind[0] * p.x + inverseBind[1] * p.y + inverseBind[2] * p.z + Vector4{0, 0, 0, p.w}
    }

    return result
}

internal impl RenderWorld
{
    // Reports whether the instance in `slot` is skinned or morphed.
    #[Swag.Inline]
    mtd const isDeformed(slot: u64)->bool => .jointCounts[slot] != 0 or .weightCounts[slot] != 0

    // Returns the element where the joint matrices of `slot` start, then the one of its weights.
    mtd const deformationOf(slot: u64)->{joints: u32, weights: u32}
    {
        let first = .deformFirst[slot]
        return {first, first + .jointCounts[slot] * 3}
    }

    // Gives `slot` a range of `jointCount` identity matrices and `weightCount` zero weights.
    //
    // A reused slot keeps its range when it is large enough; otherwise a new range is appended,
    // and the old one stays unused until the world is cleared.
    mtd reserveDeformation(slot: u32, jointCount, weightCount: u32)
        where ends .deformation
    {
        .jointCounts[slot]  = jointCount
        .jointSkins[slot]   = NoSkin
        .weightCounts[slot] = weightCount
        let needed = jointCount * 3 + (weightCount + 3) / 4
        if not needed
        {
            return
        }

        if needed > .deformCapacity[slot]
        {
            let first = .deformation.count
            .deformation.resize(first + needed)
            .deformFirst[slot]    = cast(u32, first)
            .deformCapacity[slot] = needed
        }

        var element = .deformFirst[slot]
        for jointCount
        {
            .deformation[element]     = {1, 0, 0, 0}
            .deformation[element + 1] = {0, 1, 0, 0}
            .deformation[element + 2] = {0, 0, 1, 0}
            element += 3
        }

        for index in (weightCount + 3) / 4
        {
            .deformation[element + index] = {}
        }
    }

    // Returns the deformation array through the end of its last allocated range.
    mtd const deformationData()->[..] const Vector4 => .deformation.toSlice()

    // Writes `matrices` into the joint range of `slot`, three columns each.
    mtd writeJoints(slot, skin: u32, matrices: [..] const Matrix4x4)
    {
        Swag.assert(matrices.count == .jointCounts[slot], "one matrix per joint")
        var changed = .jointSkins[slot] != skin
        .jointSkins[slot] = skin
        var element = .deformFirst[slot]
        for matrix in matrices
        {
            let columns = jointColumns(matrix)
            changed = .writeDeformation(element, columns) or changed
            element += 3
        }

        if changed
        {
            .noteMotion(slot)
            .logChange(slot)
        }
    }

    // Copies the packed joint columns when the destination differs.
    private mtd writeDeformation(first: u32, columns: [..] const Vector4)->bool
    {
        let target = ref .deformation[first]
        let bytes  = columns.count * #sizeof(Vector4)
        if Memory.compare(target, columns.buffer, bytes) == 0
        {
            return false
        }

        Memory.copy(target, columns.buffer, bytes)
        return true
    }
}

private impl RenderWorld
{
    // Records the box of the position offsets of every morph target of `mesh`.
    mtd addTargetBoxes(mesh: Mesh)
    {
        let first = .targetBoxes.count
        .targetFirst.add(cast(u32, first))
        let count = mesh.targetCount()
        if count
        {
            .targetBoxes.resize(first + count)
            mesh.addMorphTargetBounds(.targetBoxes.toSlice()[first until .targetBoxes.count])
        }
    }

    // Sets the joint matrices, the weights and the box of the deformed extracted nodes that the
    // current extraction or refresh reaches, from the node world transforms.
    mtd deformNodes(scene: *const Scene)
    {
        for node in .deformedNodes where .needsDeform(scene, node)
        {
            .deformNode(scene, node)
        }
    }

    // Reports whether the current extraction or refresh placed node `index` or a joint of its skin,
    // or whether the scene now gives the node other morph weights than its instances have.
    mtd const needsDeform(scene: *const Scene, index: u32)->bool
    {
        if .nodeRefreshes[index] == .refreshes
        {
            return true
        }

        let first = .firstLivePlacement(.instancesOf(index))
        if not first.isValid()
        {
            return false
        }

        let slot = first.slot
        if .jointCounts[slot]
        {
            for joint in scene.skins[scene.nodes[index].skin].joints
            {
                if joint < .nodeRefreshes.count and .nodeRefreshes[joint] == .refreshes
                {
                    return true
                }
            }
        }

        let count = .weightCounts[slot]
        if not count
        {
            return false
        }

        let weights = scene.morphWeights(index)
        let current = cast([*] const f32, ref .deformation[.deformationOf(slot).weights])
        for position in count
        {
            if current[position] != (position < weights.count ? weights[position] : 0)
            {
                return true
            }
        }

        return false
    }

    // Deforms the instances of node `index`, one per placement, as its scene and its joints
    // stand: every placement shares the pose of the node.
    //
    // The box is conservative without reading vertices: the rest box of the mesh, grown by the
    // weighted boxes of its target offsets, then for a skin the union of that box under every
    // joint matrix. Each skinned vertex is a weighted mean of its images under its joints, so it
    // lies within that union.
    mtd deformNode(scene: *const Scene, index: u32)
    {
        let instances = .instancesOf(index)
        let first     = .firstLivePlacement(instances)
        if not first.isValid()
        {
            return
        }

        let node        = ref scene.nodes[index]
        let mesh        = node.mesh
        let weights     = scene.morphWeights(index)
        let targetFirst = .targetFirst[mesh]
        let targetLast  = .targetFirst[mesh + 1]
        let targets     = targetFirst < targetLast ? .targetBoxes[targetFirst until targetLast] : .targetBoxes.toSlice()
        let morphed     = morphedBounds(.meshBoxes[mesh].toBounds(), targets, weights)
        let source      = first.slot
        let skinned     = .jointCounts[source] != 0
        var bounds      = morphed
        var poseChanged = false
        if skinned
        {
            // A joint matrix takes bind space to the joint's world, then back to the node's space.
            let skin    = ref scene.skins[node.skin]
            let inverse = .nodeWorlds[index].inverted()
            var element = .deformFirst[source]

            // Rigid primitives stay in mesh space, including any morph offsets.
            let firstPrimitive = .meshFirst[mesh]
            var rigid: Bounds
            for primitive, part in scene.meshes[mesh].primitives where primitive.influences.isEmpty()
            {
                rigid.add(.primitiveBoxes[firstPrimitive + part].toBounds())
            }

            bounds = morphedBounds(rigid, targets, weights)
            for joint, position in skin.joints
            {
                let jointWorld = joint < .nodeWorlds.count ? .nodeWorlds[joint] : Matrix4x4.createIdentity()
                let matrix     = skin.inverseBindMatrices[position].multiplied(jointWorld).multiplied(inverse)
                let columns    = jointColumns(matrix)
                poseChanged = .writeDeformation(element, columns) or poseChanged
                element     += 3
                bounds.add(morphed.transformed(matrix))
            }
        }

        for instance in instances where .contains(instance)
        {
            .setMorphWeights(instance, weights)
            if skinned
            {
                let slot    = instance.slot
                var changed = .jointSkins[slot] != NoSkin
                .jointSkins[slot] = NoSkin
                if slot == source
                {
                    changed = poseChanged or changed
                }
                else
                {
                    let first   = .deformFirst[source]
                    let count   = .jointCounts[source] * 3
                    let columns = .deformation.toSlice()[first until first + count]
                    changed = .writeDeformation(.deformFirst[slot], columns) or changed
                }

                if changed
                {
                    .noteMotion(slot)
                    .logChange(slot)
                }
            }

            .setLocalBounds(instance, bounds)
        }
    }
}

// Returns `base` grown by the offsets of morph targets whose position offsets fit in
// `targets`, weighted by `weights`; a missing weight is zero.
//
// Each axis adds, per target, the smallest and largest weighted offset, so the result holds
// every morphed vertex whatever the sign and size of the weights.
internal func morphedBounds(base: Bounds, targets: [..] const Bounds, weights: [..] const f32)->Bounds
{
    if base.isEmpty() or targets.count == 0 or weights.count == 0
    {
        return base
    }

    var result = base
    let count  = Math.min(targets.count, weights.count)
    for index in count
    {
        let target = targets[index]
        let weight = weights[index]
        if weight != 0 and not target.isEmpty()
        {
            let low  = target.min * weight
            let high = target.max * weight
            result.min += {Math.min(low.x, high.x), Math.min(low.y, high.y), Math.min(low.z, high.z)}
            result.max += {Math.max(low.x, high.x), Math.max(low.y, high.y), Math.max(low.z, high.z)}
        }
    }

    return result
}
