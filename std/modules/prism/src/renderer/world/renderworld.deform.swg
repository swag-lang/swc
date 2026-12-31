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
// when the device runs compute (`shaders/jointpalette.swg`), or with
// the same function otherwise.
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
            .logChange(instance.slot, deformed: true)
        }
    }

    // Sets the box that holds the instance `instance` in its own space, before its transform.
    //
    // A deformed mesh leaves its rest box: whoever deforms it gives the box of the deformed
    // vertices, or a larger one, so that culling never drops it while it is in view.
    //
    // Instances added with joints or morph weights can be set from parallel jobs. Any other
    // instance needs exclusive access to the world.
    mtd setLocalBounds(instance: InstanceHandle, bounds: Bounds)
    {
        Swag.assert(.contains(instance), "the instance was removed")
        let slot  = instance.slot
        let local = WorldBox.from(bounds)
        if .localBox(slot) == local
        {
            return
        }

        if let own = .ownBoxes.tryFind(slot)
        {
            own.value = local
        }
        else
        {
            .ownBoxes[slot] = local
        }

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

internal impl RenderWorld
{
    // Reports whether the instance in `slot` is skinned or morphed.
    #[Swag.Inline]
    mtd const isDeformed(slot: u64)->bool => .jointCounts[slot] != 0 or .weightCounts[slot] != 0

    // Returns the box that holds the instance in `slot` in its own space, without the wind: the
    // box of its mesh unless it has its own, and an empty one for a free slot.
    #[Swag.Inline]
    mtd const localBox(slot: u64)->WorldBox
    {
        if not .ownBoxes.isEmpty()
        {
            if let own = .ownBoxes.tryFind(cast(u32, slot))
            {
                return own.value
            }
        }

        let mesh = .meshes[slot]
        return mesh == NoMesh ? WorldBox{{}, {-1, -1, -1}} : .meshBoxes[mesh]
    }

    // Returns the element where the joint matrices of `slot` start, then the one of its weights.
    mtd const deformationOf(slot: u64)->struct {joints: u32, weights: u32}
    {
        let first = .deformFirst[slot]
        return {first, first + .jointCounts[slot] * 3}
    }

    // Gives `slot` a range of `jointCount` identity matrices and `weightCount` zero weights.
    //
    // A reused slot keeps its range when it fits. A displaced range can serve another slot
    // that needs its exact size.
    mtd reserveDeformation(slot: u32, jointCount, weightCount: u32)
        where ends .deformation
        where ends .deformationSerials
        where ends .ownBoxes
        where ends .spareDeformation
    {
        .jointCounts[slot]  = jointCount
        .jointSkins[slot]   = NoSkin
        .weightCounts[slot] = weightCount
        let needed = jointCount * 3 + (weightCount + 3) / 4
        if not needed
        {
            return
        }

        // The parallel writers of a pose only replace the values of these entries.
        .deformationSerials[slot] = 0
        .ownBoxes[slot]           = .meshBoxes[.meshes[slot]]
        let previous = .deformCapacity[slot]
        if needed > previous
        {
            if previous
            {
                .spareDeformation.findOrAdd(previous).value.add(.deformFirst[slot])
            }

            var first: u32
            if let spare = .spareDeformation.tryFind(needed) where not spare.value.isEmpty()
            {
                first = spare.value.popBack()
            }
            else
            {
                let end = .deformation.count
                first = cast(u32, end)
                .deformation.resize(end + needed)
            }

            .deformFirst[slot]    = first
            .deformCapacity[slot] = needed
        }

        var element = .deformFirst[slot]
        for _ in jointCount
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
            .logChange(slot, deformed: true)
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

internal struct DeformSkinGroup
{
    first, end: u32
    queuedAt:   u64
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

    // A joint names a single node or a group of nodes that all read the same skin.
    mtd indexDeformations(scene: *const Scene)
    {
        if .deformedNodes.isEmpty()
        {
            return
        }

        var skinUses, skinned: Array!{u32}
        skinUses.resize(scene.skins.count)
        for node in .deformedNodes
        {
            .deformQueuedAt[node] = 0
            let mesh = scene.nodes[node].mesh
            if .targetFirst[mesh] != .targetFirst[mesh + 1]
            {
                .morphedNodes.add(node)
            }

            if deformationJoints(scene, node).count
            {
                skinUses[scene.nodes[node].skin] += 1
                skinned.add(node)
            }
        }
        if skinned.isEmpty()
        {
            return
        }

        let nodes = scene.nodes.count
        var total = 0_u32
        for ref uses in skinUses
        {
            let count = deref uses
            deref uses = 0
            // Direct node indices and shared groups occupy disjoint ranges.
            let group = nodes + .deformSkinGroups.count
            if count > 1 and group <= Swag.U32.Max
            {
                deref uses = cast(u32, group)
                .deformSkinGroups.add({first: total, end: total})
                total += count
            }
        }
        .deformSkinNodes.resize(total)

        .deformJointStarts.resize(nodes + 1)
        for node in skinned
        {
            let skin = scene.nodes[node].skin
            let group = skinUses[skin]
            if group
            {
                let shared = ref .deformSkinGroups[group - nodes]
                .deformSkinNodes[shared.end] = node
                shared.end += 1
                if shared.end - shared.first != 1
                {
                    continue
                }
            }

            for joint in scene.skins[skin].joints where joint < nodes
            {
                .deformJointStarts[joint + 1] += 1
            }
        }

        for index in 1 until .deformJointStarts.count
        {
            .deformJointStarts[index] += .deformJointStarts[index - 1]
        }

        .deformJointUsers.resize(.deformJointStarts[nodes])
        var next = .deformJointStarts
        for node in skinned
        {
            let skin = scene.nodes[node].skin
            let group = skinUses[skin]
            if group and .deformSkinNodes[.deformSkinGroups[group - nodes].first] != node
            {
                continue
            }

            let user = group ? group : node
            for joint in scene.skins[skin].joints where joint < nodes
            {
                .deformJointUsers[next[joint]] = user
                next[joint] += 1
            }
        }
    }

    mtd queueDeformation(node: u32)
    {
        if let queued = .deformQueuedAt.tryFind(node) where queued.value != .refreshes
        {
            queued.value = .refreshes
            .deformQueue.add(node)
        }
    }

    // Updates each affected rig once, after all node transforms are ready. When most joint
    // dependencies changed, the scan can stop at the first changed joint of each rig.
    mtd deformRefreshed(scene: *const Scene, morphNodes: [..] const u32, scanMorphs: bool)
    {
        defer
        {
            .deformJoints.clear()
            .deformQueue.clear()
        }

        var edges = 0_u64
        for joint in .deformJoints
        {
            edges += .deformJointStarts[joint + 1] - .deformJointStarts[joint]
        }

        if not scanMorphs
        {
            .queueChangedMorphs(scene, morphNodes)
        }

        if .deformQueue.count == .deformedNodes.count
        {
            for node in .deformQueue
            {
                .deformNode(scene, node)
            }
        }
        else if edges > .deformJointUsers.count / 2
        {
            for node in .deformedNodes where .needsDeform(scene, node, scanMorphs)
            {
                .deformNode(scene, node)
            }
        }
        else
        {
            let nodes = .nodeWorlds.count
            let shared = not .deformSkinGroups.isEmpty()
            for joint in .deformJoints
            {
                let first = .deformJointStarts[joint]
                let last  = .deformJointStarts[joint + 1]
                let users = .deformJointUsers[first until last]
                if not shared
                {
                    for node in users
                    {
                        .queueDeformation(node)
                    }
                    continue
                }

                for index in users
                {
                    if index < nodes
                    {
                        .queueDeformation(index)
                        continue
                    }

                    let group = ref .deformSkinGroups[index - nodes]
                    if group.queuedAt == .refreshes
                    {
                        continue
                    }

                    group.queuedAt = .refreshes
                    for node in .deformSkinNodes[group.first until group.end]
                    {
                        .queueDeformation(node)
                    }
                }
            }

            if scanMorphs
            {
                .queueChangedMorphs(scene, .morphedNodes.toSlice())
            }

            for node in .deformQueue
            {
                .deformNode(scene, node)
            }
        }
    }

    mtd queueChangedMorphs(scene: *const Scene, nodes: [..] const u32)
    {
        for node in nodes
        {
            if let queued = .deformQueuedAt.tryFind(node) where queued.value != .refreshes
            {
                let first = .firstLivePlacement(.instancesOf(node))
                if first.isValid() and .morphWeightsChanged(scene, node, first.slot)
                {
                    queued.value = .refreshes
                    .deformQueue.add(node)
                }
            }
        }
    }

    // Reports whether the current extraction or refresh placed node `index` or a joint of its skin,
    // whether it was queued explicitly, or whether the weight scan detects another pose.
    mtd const needsDeform(scene: *const Scene, index: u32, scanMorphs: bool)->bool
    {
        if .nodeRefreshes[index] == .refreshes or (not scanMorphs and .deformQueuedAt[index] == .refreshes)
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

        return scanMorphs and .morphWeightsChanged(scene, index, slot)
    }

    mtd const morphWeightsChanged(scene: *const Scene, index, slot: u32)->bool
    {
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
                    .logChange(slot, deformed: true)
                }
            }

            .setLocalBounds(instance, bounds)
        }
    }
}

// Returns the joints a deformed node reads. A rigid mesh can carry only morph targets.
private func deformationJoints(scene: *const Scene, index: u32)->[..] const u32
    where result from scene
{
    let node = ref scene.nodes[index]
    if node.skin >= scene.skins.count or not scene.meshes[node.mesh].isSkinned()
    {
        return []
    }

    return scene.skins[node.skin].joints.toSlice()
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
