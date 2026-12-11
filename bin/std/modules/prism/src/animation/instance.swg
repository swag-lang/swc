#global public

using Core, Core.Math

// One animated copy of an [[Prism.AnimationRig]]: its players, its pose, and the render world
// instances it moves.
//
// [[Prism.AnimationInstance.create]] allocates every buffer the instance needs, so that posing it
// allocates nothing. [[Prism.AnimationInstance.evaluate]] samples the players, blends them over
// the rest pose, computes the world transform of every node from `root`, then writes the mesh
// transforms, joint matrices, morph weights and culling boxes into the render world instances
// that [[Prism.AnimationInstance.attach]] added or [[Prism.AnimationInstance.bind]] found.
// [[Prism.Animator]] evaluates many instances in parallel.
//
// Players blend by weight: each property takes the weighted mean of the players that animate
// it, completed by the rest pose when their weights add up to less than one. Rotations are
// averaged on the same hemisphere and normalized.
#[Swag.NoCopy]
struct AnimationInstance
{
    public
    {
        players: Array!{AnimationPlayer}      // Clips blended into the pose.
        root:    Matrix4x4                    // Placement of the scene roots in the world, for row vectors; the identity after `create`.
    }

    rig:          maybe *const AnimationRig     // Set by `create`.
    translations: Array!{Vector3}       // Pose: local translation of each node.
    rotations:    Array!{Quaternion}    // Pose: local rotation of each node.
    scales:       Array!{Vector3}       // Pose: local scale of each node.
    weights:      Array!{f32}           // Pose: morph weights of every mesh node.
    coverage:     Array!{Vector4}       // Weight of the players that set translation, rotation, scale and morph weights of each node.
    worlds:       Array!{Matrix4x4}     // World transform of each node.
    palette:      Array!{Matrix4x4}     // Joint matrices of the skin being written.
    samples:      Array!{f32}           // Morph weights of one sample.
    handles:      Array!{InstanceHandle}    // Render world instance of each placement of a mesh node of the rig.
}

impl AnimationInstance
{
    // Creates an instance of `rig` in its rest pose, with no player. The rig must outlive it.
    func create(rig: *const AnimationRig)->AnimationInstance
    {
        var result = AnimationInstance{rig: rig}
        result.root.setIdentity()
        let nodeCount = rig.parents.count
        result.translations.resize(nodeCount)
        result.rotations.resize(nodeCount)
        result.scales.resize(nodeCount)
        result.coverage.resize(nodeCount)
        result.worlds.resize(nodeCount)
        result.weights.resize(rig.restWeights.count)
        result.samples.resize(rig.restWeights.count)
        result.palette.resize(rig.maxJoints)
        result.handles.resize(rig.meshes.count)
        result.players.reserve(2)
        result.pose()
        return result
    }

    // Adds one render world instance per placement of each mesh node of the rig to `world`,
    // placed by the current pose. `world` must draw the scene the rig was built from.
    mtd attach(world: *RenderWorld)
    {
        let rig = unwrap .rig
        for mesh, index in rig.meshes
        {
            let jointCount = mesh.skin != NoSkin ? cast(u32, rig.skins[mesh.skin].joints.count) : 0
            .handles[index] = world.addDeformed(mesh.mesh, mesh.transform.multiplied(.worlds[mesh.node]), jointCount, mesh.weightCount)
        }

        .write(world)
    }

    // Takes over the instances that [[Prism.RenderWorld.extract]] made for the rig's scene in
    // `world`, instead of adding new ones.
    mtd bind(world: *RenderWorld)
    {
        for mesh, index in (unwrap .rig).meshes
        {
            let instances = world.instancesOf(mesh.node)
            .handles[index] = mesh.placement < instances.count ? instances[mesh.placement] : InstanceHandle{}
        }
    }

    // Removes the instances [[Prism.AnimationInstance.attach]] added to `world`.
    mtd detach(world: *RenderWorld)
    {
        for ref handle in .handles
        {
            if world.contains(deref handle)
            {
                world.remove(deref handle)
            }

            deref handle = {}
        }
    }

    // Poses the instance from its players and writes the result into `world`.
    mtd evaluate(world: *RenderWorld)
    {
        if not .rig
        {
            return
        }

        .pose()
        .write(world)
    }

    // Returns the rig the instance poses.
    mtd const animationRig()->*const AnimationRig => unwrap .rig

    // Returns the world transform of node `node` in the current pose.
    mtd const nodeWorld(node: u32)->Matrix4x4 => .worlds[node]

    // Returns the local translation, rotation and scale of node `node` in the current pose.
    mtd const nodePose(node: u32)->Transform3 => {.translations[node], .rotations[node], .scales[node]}

    // Returns the morph weights of the mesh of node `node` in the current pose, empty when it
    // has none.
    mtd const morphWeights(node: u32)->[..] const f32
    {
        let rig   = unwrap .rig
        let first = rig.nodeWeights[node]
        if first == Swag.U32.Max
        {
            return []
        }

        for mesh in rig.meshes where mesh.node == node
        {
            return .weights.toSlice()[first until first + mesh.weightCount]
        }

        return []
    }
}

private impl AnimationInstance
{
    // Samples the players over the rest pose, then computes the world transform of every node.
    mtd pose()
    {
        let rig = unwrap .rig
        for ref value in .coverage
        {
            deref value = {}
        }

        for ref value in .weights
        {
            deref value = 0
        }

        for ref value in .translations
        {
            deref value = {}
        }

        for ref value in .rotations
        {
            deref value = {0, 0, 0, 0}
        }

        for ref value in .scales
        {
            deref value = {}
        }

        for player in .players where player.isActive() and player.clip < rig.clips.count
        {
            .accumulate(player)
        }

        // Complete each property with the rest pose, then normalize by the total weight.
        for index in rig.parents.count
        {
            let covered = .coverage[index]
            .translations[index] = (.translations[index] + rig.translations[index] * Math.max(1 - covered.x, 0)) * (1 / Math.max(covered.x, 1))
            .scales[index]       = (.scales[index] + rig.scales[index] * Math.max(1 - covered.z, 0)) * (1 / Math.max(covered.z, 1))

            var rotation = .rotations[index]
            let rest     = rig.rotations[index]
            let restPart = Math.max(1 - covered.y, 0)
            if restPart > 0
            {
                let sign: f32 = covered.y > 0 and rotation.dot(rest) < 0 ? -1 : 1
                rotation = {rotation.x + rest.x * restPart * sign,
                            rotation.y + rest.y * restPart * sign,
                            rotation.z + rest.z * restPart * sign,
                            rotation.w + rest.w * restPart * sign}
            }

            .rotations[index] = rotation.normalized()
        }

        for mesh in rig.meshes where mesh.weightCount
        {
            let covered  = .coverage[mesh.node].w
            let restPart = Math.max(1 - covered, 0)
            let scale    = 1 / Math.max(covered, 1)
            for position in mesh.weightCount
            {
                let element = mesh.weightFirst + position
                .weights[element] = (.weights[element] + rig.restWeights[element] * restPart) * scale
            }
        }

        // World transforms, parents before children.
        for index in rig.order
        {
            let local  = rig.usesMatrix[index] ? rig.restMatrices[index] : composeTransform(.translations[index], .rotations[index], .scales[index])
            let parent = rig.parents[index]
            .worlds[index] = local.multiplied(parent == Swag.U32.Max ? .root : .worlds[parent])
        }
    }

    // Adds the values of `player`'s clip at its time, times its weight, to the pose.
    mtd accumulate(player: AnimationPlayer)
    {
        let rig    = unwrap .rig
        let clip   = ref rig.clips[player.clip]
        let weight = Math.min(player.weight, 1)
        let time   = player.time
        for channel in clip.channels
        {
            let sampler = ref clip.samplers[channel.sampler]
            let node    = channel.node
            let covered = ref .coverage[node]
            switch channel.path
            {
            case .Translation:
                var value: [3] f32
                sampleValues(sampler, time, value)
                .translations[node] += Vector3{value[0], value[1], value[2]} * weight
                covered.x += weight

            case .Scale:
                var value: [3] f32
                sampleValues(sampler, time, value)
                .scales[node] += Vector3{value[0], value[1], value[2]} * weight
                covered.z += weight

            case .Rotation:
                // Keep every sample on the hemisphere of the first one, so the mean is a rotation.
                var value = sampleRotation(sampler, time)
                let sum   = ref .rotations[node]
                if covered.y > 0 and value.dot(deref sum) < 0
                {
                    value = {-value.x, -value.y, -value.z, -value.w}
                }

                deref sum = {sum.x + value.x * weight, sum.y + value.y * weight, sum.z + value.z * weight, sum.w + value.w * weight}
                covered.y += weight

            case .Weights:
                let first = rig.nodeWeights[node]
                if first == Swag.U32.Max
                {
                    continue
                }

                let count = sampler.components
                sampleValues(sampler, time, .samples.toSlice()[0 until count])
                for position in count
                {
                    .weights[first + position] += .samples[position] * weight
                }

                covered.w += weight
            }
        }
    }

    // Writes the pose into the render world instances of the mesh nodes.
    mtd write(world: *RenderWorld)
    {
        let rig = unwrap .rig
        for mesh, index in rig.meshes
        {
            let handle = .handles[index]
            if not world.contains(handle)
            {
                continue
            }

            let nodeWorld = .worlds[mesh.node]
            world.setTransform(handle, mesh.transform.multiplied(nodeWorld))
            if mesh.weightCount
            {
                world.setMorphWeights(handle, .weights.toSlice()[mesh.weightFirst until mesh.weightFirst + mesh.weightCount])
            }

            let targets = rig.targetBoxes.toSlice()[mesh.targetFirst until mesh.targetFirst + mesh.weightCount]
            let morphed = morphedBounds(mesh.bounds, targets, .weights.toSlice()[mesh.weightFirst until mesh.weightFirst + mesh.weightCount])
            if mesh.skin == NoSkin
            {
                if mesh.weightCount
                {
                    world.setLocalBounds(handle, morphed)
                }

                continue
            }

            // A joint matrix takes bind space to the joint's world, then back to the node's space.
            let skin    = ref rig.skins[mesh.skin]
            let inverse = nodeWorld.inverted()
            var bounds: Bounds
            for joint, position in skin.joints
            {
                let toNode = (joint < .worlds.count ? .worlds[joint] : Matrix4x4.createIdentity()).multiplied(inverse)
                let matrix = skin.inverseBindMatrices[position].multiplied(toNode)
                .palette[position] = matrix
                if mesh.tightBoxes
                {
                    bounds.add(rig.jointBoxes[mesh.boxFirst + position].transformed(toNode).toBounds())
                }
                else
                {
                    bounds.add(morphed.transformed(matrix))
                }
            }

            world.setJointMatrices(handle, .palette.toSlice()[0 until skin.joints.count])
            world.setLocalBounds(handle, bounds)
        }
    }
}
