#global public

using Core, Core.Math

// One animated copy of an [[Prism.AnimationRig]]: its players, its pose, and the render world
// instances and lights it moves.
//
// [[Prism.AnimationInstance.create]] allocates every buffer the instance needs, so that posing it
// allocates nothing. [[Prism.AnimationInstance.evaluate]] samples the players, blends them over
// the rest pose, computes the world transform of every node from `root`, then moves what the
// nodes place, mesh instances and lights alike, and writes the joint poses, morph weights and
// culling boxes of the deformed instances. It writes into the render world items that
// [[Prism.AnimationInstance.attach]] added or [[Prism.AnimationInstance.bind]] found.
// [[Prism.Animator]] evaluates many instances in parallel.
//
// A clip can show and hide nodes, with their subtree ([[Prism.AnimationPath.Visibility]]). What such
// a node places keeps its handle while hidden: an instance is collapsed to a point, which draws,
// shadows and reflects nothing, and a light has no intensity.
//
// Players blend by weight: each property takes the weighted mean of the players that animate
// it, completed by the rest pose when their weights add up to less than one. Rotations are
// averaged on the same hemisphere and normalized.
#[Swag.NoCopy]
struct AnimationInstance
{
    public
    {
        players: Array!{AnimationPlayer}     // Clips blended into the pose.
        root:    Matrix4x4     // Placement of the scene roots in the world, for row vectors; the identity after `create`.
    }

    rig:          maybe *const AnimationRig     // Set by `create`.
    translations: Array!{Vector3}               // Pose: local translation of each node.
    rotations:    Array!{Quaternion}            // Pose: local rotation of each node.
    scales:       Array!{Vector3}               // Pose: local scale of each node.
    weights:      Array!{f32}                   // Pose: morph weights of every mesh node.
    coverage:     Array!{Vector4}               // Weight of the players that set translation, rotation, scale and morph weights of each node.
    visibility:   Array!{Vector2}               // Pose: visibility of each node and the weight of the players that set it, empty when no node blinks.
    shown:        Array!{bool}                  // Whether each node and its ancestors show in the pose, for the nodes that blink.
    worlds:       Array!{Matrix4x4}             // World transform of each node.
    poses:        Array!{Matrix4x4}             // Joint poses of the skin being written.
    samples:      Array!{f32}                   // Morph weights of one sample.
    items:        Array!{NodeItem}              // Render world item of each item of the rig.
    lights:       Array!{LightState}            // What was last written of each item that is a blinking light.
}

// Whether the light of a blinking node was last written lit or dark.
private enum LightState: u8
{
    Unknown
    Lit
    Dark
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
        result.poses.resize(rig.maxJoints)
        result.items.resize(rig.items.count)
        if rig.hasBlinks
        {
            result.visibility.resize(nodeCount)
            result.shown.resize(nodeCount)
            result.lights.resize(rig.items.count)
        }

        result.players.reserve(2)
        result.pose()
        return result
    }

    // Adds to `world` one instance per placement of each mesh node of the rig that is shown or that
    // a clip can show, and one light per light such nodes place, posed by the players and `root`.
    // `world` must draw the scene the rig was built from.
    mtd attach(world: *RenderWorld)
    {
        let rig = unwrap .rig
        .pose()
        .lights.fill(.Unknown)
        for item, index in rig.items
        {
            .items[index] = rig.showable[item.node] ? .addItem(world, item) : NodeItem{}
        }

        discard .write(world)
    }

    // Takes over the instances and lights that [[Prism.RenderWorld.extract]] made for the rig's
    // scene in `world`, instead of adding new ones.
    //
    // Bind again after a [[Prism.RenderWorld.refresh]] that showed a hidden node: the instances
    // and the light it gets are new ones.
    //
    // The world holds nothing for the nodes hidden at rest, so what a clip can show of them is
    // added to it, once: an instance bound again to the same world keeps what it added.
    mtd bind(world: *RenderWorld)
    {
        let rig = unwrap .rig
        .lights.fill(.Unknown)
        for item, index in rig.items
        {
            let found = world.nodeItem(item.node, item.kind, item.placement)
            if rig.shown[item.node] or not rig.showable[item.node] or world.containsItem(found)
            {
                .items[index] = found
            }
            else if not world.containsItem(.items[index])
            {
                .items[index] = .addItem(world, item)
            }
        }
    }

    // Removes the instances and lights the instance moves from `world`.
    mtd detach(world: *RenderWorld)
    {
        for ref item in .items
        {
            world.removeItem(deref item)
            deref item = {}
        }
    }

    // Poses the instance from its players and writes the result into `world`.
    mtd evaluate(world: *RenderWorld)
    {
        if not .rig
        {
            return
        }

        if .evaluatePose(world)
        {
            world.notePlacementChange()
        }
    }

    // Writes the pose and returns whether the batch needs a new placement revision.
    internal mtd evaluatePose(world: *RenderWorld)->bool
    {
        .pose()
        return .write(world)
    }

    // Samples the players and updates node transforms without writing to a render world.
    mtd evaluateNodes()
    {
        if .rig
        {
            .pose()
        }
    }

    // Returns the rig the instance poses.
    mtd const animationRig()->*const AnimationRig => unwrap .rig

    // Returns the world transform of node `node` in the current pose.
    mtd const nodeWorld(node: u32)->Matrix4x4 => .worlds[node]

    // Reports whether node `node` and its ancestors are shown in the current pose.
    mtd const nodeShown(node: u32)->bool
    {
        let rig = unwrap .rig
        return rig.blinks[node] ? .shown[node] : rig.shown[node]
    }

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
    // Adds `item` to `world`, where the current pose places it.
    mtd const addItem(world: *RenderWorld, item: RigItem)->NodeItem
    {
        let rig    = unwrap .rig
        let placed = item.offset.multiplied(.placementOf(item.node))
        switch item.kind
        {
        case .Instance:
            let mesh       = ref rig.meshes[item.source]
            let jointCount = mesh.skin != NoSkin ? cast(u32, rig.skins[mesh.skin].joints.count) : 0
            return NodeItem.of(world.addDeformed(mesh.mesh, placed, jointCount, mesh.weightCount))

        case .Light:
            return NodeItem.of(world.addLight(rig.lights[item.source], placed))
        }
    }

    // Returns the world transform that places what node `node` holds: its own, or one that
    // collapses everything to a point while a clip hides the node.
    mtd const placementOf(node: u32)->Matrix4x4
    {
        if .nodeShown(node) or not (unwrap .rig).blinks[node]
        {
            return .worlds[node]
        }

        let world = ref .worlds[node]
        return Matrix4x4.createTRS({world.m[3, 0], world.m[3, 1], world.m[3, 2]}, Quaternion.Identity, {})
    }

    // Lights or darkens the light of item `index` when its node was shown or hidden.
    mtd writeLight(world: *RenderWorld, item: RigItem, index: u64)
    {
        let state = .shown[item.node] ? LightState.Lit : LightState.Dark
        if .lights[index] == state or not world.containsItem(.items[index])
        {
            return
        }

        var light = (unwrap .rig).lights[item.source]
        if state == .Dark
        {
            light.intensity = 0
        }

        .lights[index] = state
        world.setLight(.items[index].light(), light)
    }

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

        for ref value in .visibility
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

        // The placements of a node share its weights: complete them once.
        var weightedNode = Swag.U32.Max
        for mesh in rig.meshes where mesh.weightCount and mesh.node != weightedNode
        {
            weightedNode = mesh.node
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
            if rig.hasBlinks
            {
                let covered = .visibility[index].y
                let rest    = rig.visible[index] ? Math.max(1 - covered, 0) : 0_f32
                let visible = (.visibility[index].x + rest) / Math.max(covered, 1) >= 0.5
                .shown[index] = visible and (parent == Swag.U32.Max or .shown[parent])
            }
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
                covered.z     += weight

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

            case .Visibility:
                var value: [1] f32
                sampleValues(sampler, time, value)
                .visibility[node] += Vector2{value[0], 1} * weight
            }
        }
    }

    // Writes the pose into the render world: moves every item the nodes place, then deforms the
    // instances of skinned and morphed meshes. Returns whether a mesh placement moved.
    mtd write(world: *RenderWorld)->bool
    {
        let rig   = unwrap .rig
        var moved = false
        for item, index in rig.items
        {
            if world.placeItem(.items[index], item.offset, .placementOf(item.node))
            {
                moved = true
            }

            if item.kind == .Light and rig.blinks[item.node]
            {
                .writeLight(world, item, index)
            }
        }

        // The placements of a node follow one another in the rig and share its pose, which the first
        // live one computes: `poses` then holds its joints and `bounds` its box.
        var posedNode = Swag.U32.Max
        var bounds: Bounds
        for mesh in rig.meshes where mesh.skin != NoSkin or mesh.weightCount
        {
            let handle = .items[mesh.item].instance()
            if not world.contains(handle)
            {
                continue
            }

            if mesh.node != posedNode
            {
                bounds    = .poseMesh(mesh)
                posedNode = mesh.node
            }

            if mesh.weightCount
            {
                world.setMorphWeights(handle, .weights.toSlice()[mesh.weightFirst until mesh.weightFirst + mesh.weightCount])
            }

            if mesh.skin != NoSkin
            {
                world.setJointPoses(handle, mesh.skin, .poses.toSlice()[0 until rig.skins[mesh.skin].joints.count])
            }

            world.setLocalBounds(handle, bounds)
        }

        return moved
    }

    // Computes the joint poses of the deformed mesh `mesh` into `poses` and returns its box in the
    // space of its node, as the current pose and weights deform it.
    mtd poseMesh(mesh: RigMesh)->Bounds
    {
        let rig     = unwrap .rig
        var morphed = mesh.bounds
        var bounds  = mesh.rigidBounds
        if mesh.weightCount
        {
            let weights = .weights.toSlice()[mesh.weightFirst until mesh.weightFirst + mesh.weightCount]
            let targets = rig.targetBoxes.toSlice()[mesh.targetFirst until mesh.targetFirst + mesh.weightCount]
            morphed = morphedBounds(mesh.bounds, targets, weights)
            bounds  = morphedBounds(mesh.rigidBounds, targets, weights)
        }

        if mesh.skin == NoSkin
        {
            return morphed
        }

        // A joint pose takes the joint's space to its world, then back to the node's space;
        // the renderer applies the inverse bind matrix of the joint before it.
        let skin    = ref rig.skins[mesh.skin]
        let inverse = .worlds[mesh.node].inverted()
        for joint, position in skin.joints
        {
            let toNode = (joint < .worlds.count ? .worlds[joint] : Matrix4x4.createIdentity()).multiplied(inverse)
            .poses[position] = toNode
            if mesh.tightBoxes
            {
                bounds.add(rig.jointBoxes[mesh.boxFirst + position].transformed(toNode).toBounds())
            }
            else
            {
                bounds.add(morphed.transformed(skin.inverseBindMatrices[position].multiplied(toNode)))
            }
        }

        return bounds
    }
}
