#global public

using Core, Core.Math

// One animated copy of an [[Prism.AnimationRig]]: its players, its pose, and the render world
// instances and lights it moves.
//
// [[Prism.AnimationInstance.create]] allocates every buffer the instance needs, so that posing it
// allocates nothing. Clips that move no node cost what they animate, whatever the size of the
// scene. [[Prism.AnimationInstance.evaluate]] samples the players, blends them over
// the rest pose, computes the world transform of every node from `root`, then moves what the
// nodes place, mesh instances and lights alike, and writes the joint poses, morph weights and
// culling boxes of the deformed instances. It writes into the render world items that
// [[Prism.AnimationInstance.attach]] added or [[Prism.AnimationInstance.bind]] found.
// [[Prism.Animator]] evaluates many instances in parallel.
//
// Players blend by weight: each property takes the weighted mean of the players that animate
// it, completed by the rest pose when their weights add up to less than one. Rotations are
// averaged on the same hemisphere and normalized. A visibility is not averaged: a node is visible
// when the players that show it, and its rest pose, hold at least half of the weight.
//
// A node that a clip shows gets its mesh instances and its light when it appears, and loses them
// when it is hidden, as [[Prism.RenderWorld.refresh]] does; their handles change each time.
//
// Clips also animate the parameters of materials, lights and cameras. The lights an instance
// places are its own. Materials belong to the scene, not to an instance: every copy of a scene in
// a [[Prism.RenderWorld]] is drawn with the same ones, so the last instance evaluated sets
// them. Give copies that must differ materials of their own in the scene. Cameras are not placed
// in the world: read them with [[Prism.AnimationInstance.camera]] and
// [[Prism.AnimationInstance.nodeWorld]].
#[Swag.NoCopy]
struct AnimationInstance
{
    public
    {
        players: Array!{AnimationPlayer}     // Clips blended into the pose.
        root:    Matrix4x4     // Placement of the scene roots in the world, for row vectors; the identity after `create`.
    }

    rig:           maybe *const AnimationRig     // Set by `create`.
    translations:  Array!{Vector3}               // Pose: local translation of each node.
    rotations:     Array!{Quaternion}            // Pose: local rotation of each node.
    scales:        Array!{Vector3}               // Pose: local scale of each node.
    weights:       Array!{f32}                   // Pose: morph weights of every mesh node.
    coverage:      Array!{Vector4}               // Weight of the players that set translation, rotation, scale and morph weights of each node.
    worlds:        Array!{Matrix4x4}             // World transform of each node.
    poses:         Array!{Matrix4x4}             // Joint poses of the skin being written.
    samples:       Array!{f32}                   // Morph weights of one sample.
    items:         Array!{NodeItem}              // Render world item of each item of the rig.
    still:         bool                          // Whether the nodes hold their rest pose under `stillRoot`.
    stillRoot:     Matrix4x4
    cachedClip:    u32
    cachedTime:    f32
    cachedWeight:  f32
    cachedPose:    bool     // The pose was sampled from one player at these exact inputs.
    writtenWorld:  u64     // Address of the world whose items hold the still pose, while its placements are those of `writtenPlaced`.
    writtenPlaced: u64
    bound:         bool     // Whether the items are those the world extracted, which it finds by node.

    // Pose of the other properties the clips animate, empty when they animate none.
    values:        Array!{f32}          // Numbers of every track of the rig.
    valueCoverage: Array!{f32}          // Weight of the players that set each track.
    shown:         Array!{bool}         // Whether each node and the nodes above it are visible.
    trackShows:    Array!{bool}         // Whether each visibility track shows its node.
    showing:       bool                 // Whether `shown` was computed.
    materials:     Array!{Material}     // Materials the clips animate, in the order of the rig's.
    lights:        Array!{Light}        // Lights of the scene.
    environmentLight: f32 = 1          // Intensity of the posed environment.
    cameras:       Array!{Camera}       // Cameras of the scene.
    toggled:       bool                 // Whether a node was shown or hidden since its items were placed.
}

impl AnimationInstance
{
    // Creates an instance of `rig` in its rest pose, with no player. The rig must outlive it.
    func create(rig: *const AnimationRig)->AnimationInstance
    {
        var result = AnimationInstance{rig: rig, environmentLight: rig.environmentIntensity}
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
        result.players.reserve(2)
        result.values.resize(rig.restValues.count)
        result.valueCoverage.resize(rig.tracks.count)
        if rig.animatesNodes
        {
            result.shown.resize(nodeCount)
            result.trackShows.resize(rig.tracks.count)
        }

        for material in rig.materials
        {
            result.materials.add(material.rest)
        }

        if rig.animatesLights
        {
            result.lights = rig.lights
        }

        if rig.animatesCameras
        {
            result.cameras = rig.cameras
        }

        result.pose()
        return result
    }

    // Adds to `world` one instance per placement of each shown mesh node of the rig, and one light
    // per light its shown nodes place, posed by the players and `root`. `world` must draw the scene
    // the rig was built from.
    mtd attach(world: *RenderWorld)
        where ends world.lights.generations
        where ends world.lights.records
    {
        .pose()
        .bound        = false
        .writtenWorld = 0
        for item, index in (unwrap .rig).items
        {
            .items[index] = .nodeShown(item.node) ? .addItem(world, item) : NodeItem{}
        }

        discard .write(world)
        .settle(world)
        world.recastShadows()
    }

    // Takes over the instances and lights that [[Prism.RenderWorld.extract]] made for the rig's
    // scene in `world`, instead of adding new ones.
    //
    // Bind again after a [[Prism.RenderWorld.refresh]] that showed a hidden node: the instances
    // and the light it gets are new ones.
    mtd bind(world: *RenderWorld)
    {
        .bound        = true
        .writtenWorld = 0
        for item, index in (unwrap .rig).items
        {
            .items[index] = world.nodeItem(item.node, item.kind, item.placement)
        }
    }

    // Removes the instances and lights the instance moves from `world`.
    mtd detach(world: *RenderWorld)
        where ends world.freeSlots
        where ends world.lights.freeSlots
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
            world.notePlacementChange(depthChanged: true)
        }

        .settle(world)
        world.recastShadows()
    }

    // Writes what jobs cannot write side by side: the items that appear or go, and the materials,
    // which the instances of a scene share.
    internal mtd settle(world: *RenderWorld)
    {
        let rig = unwrap .rig
        if .toggled
        {
            .toggled = false
            for item, index in rig.items where item.toggles
            {
                let shown = .nodeShown(item.node)
                if shown == world.containsItem(.items[index])
                {
                    continue
                }

                if shown
                {
                    .items[index] = .addItem(world, item)
                }
                else
                {
                    world.removeItem(.items[index])
                    .items[index] = {}
                }

                if .bound
                {
                    world.setNodeItem(item.node, item.kind, item.placement, .items[index])
                }
            }

            // The new instances take the pose of their node.
            .writtenWorld = 0
            discard .write(world)
        }

        for material, entry in rig.materials
        {
            if world.placeMaterial(material.index, ref .materials[entry], entry)
            {
                world.queueCasters(material.meshes.toSlice())
            }
        }
    }

    // Writes the pose and returns whether the batch needs a new placement revision.
    // [[AnimationInstance.settle]] completes it once no other job writes the world.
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

    // Returns the local translation, rotation and scale of node `node` in the current pose.
    mtd const nodePose(node: u32)->Transform3 => {.translations[node], .rotations[node], .scales[node]}

    // Reports whether node `node` and every node above it are visible in the current pose.
    mtd const nodeShown(node: u32)->bool => .shown.isEmpty() ? (unwrap .rig).shown[node] : .shown[node]

    // Returns material `material` of the scene in the current pose, without its name, or null when
    // no clip animates it.
    mtd const material(material: u32)->maybe *const Material
    {
        for entry, index in (unwrap .rig).materials where entry.index == material
        {
            return ref .materials[index]
        }

        return null
    }

    // Returns light `light` of the scene in the current pose, without its name.
    mtd const light(light: u32)->Light => .lights.isEmpty() ? (unwrap .rig).lights[light] : .lights[light]

    // Returns the environment intensity in the current pose.
    mtd const environmentIntensity()->f32 => .environmentLight

    // Returns camera `camera` of the scene in the current pose, without its name.
    //
    // The node that places it gives its position, with [[Prism.AnimationInstance.nodeWorld]].
    mtd const camera(camera: u32)->Camera => .cameras.isEmpty() ? (unwrap .rig).cameras[camera] : .cameras[camera]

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
    // Adds item `item` of the rig to `world` where the pose places its node.
    mtd const addItem(world: *RenderWorld, item: RigItem)->NodeItem
    {
        let rig    = unwrap .rig
        let placed = item.offset.multiplied(.worlds[item.node])
        switch item.kind
        {
        case .Instance:
            let mesh       = ref rig.meshes[item.source]
            let jointCount = mesh.skin != NoSkin ? cast(u32, rig.skins[mesh.skin].joints.count) : 0
            return NodeItem.of(world.addDeformed(mesh.mesh, placed, jointCount, mesh.weightCount))

        case .Light:
            return NodeItem.of(world.addLight(.light(item.source), placed))
        }
    }

    // Completes the numbers of every track with the rest values, then gives them to the nodes,
    // materials, lights and cameras they belong to.
    mtd poseTracks()
    {
        let rig = unwrap .rig
        for track, index in rig.tracks
        {
            let covered  = .valueCoverage[index]
            let restPart = Math.max(1 - covered, 0)
            let scale    = 1 / Math.max(covered, 1)
            for component in track.components
            {
                let element = track.first + component

                // An attenuation distance can be infinite at rest: it only counts when it has a part.
                if restPart > 0
                {
                    .values[element] += rig.restValues[element] * restPart
                }

                .values[element] *= scale
            }

            var numbers: [*] f32
            switch track.path.target()
            {
            case .Node:     continue
            case .Material: numbers = materialNumbers(ref .materials[track.target], track.path, track.slot, track.parameterIndex)
            case .Light:    numbers = lightNumbers(ref .lights[track.target], track.path)
            case .Camera:   numbers = cameraNumbers(ref .cameras[track.target], track.path)
            case .Environment: numbers = cast([*] f32, ref .environmentLight)
            }

            for component in track.components
            {
                numbers[component] = clampNumber(track.path, .values[track.first + component])
            }
        }

        if not rig.animatesNodes
        {
            return
        }

        // The nodes below follow only when a node appears or goes.
        var changed = not .showing
        for track, index in rig.tracks where track.path == .Visibility
        {
            let shows = .values[track.first] >= 0.5
            changed = changed or shows != .trackShows[index]
            .trackShows[index] = shows
        }

        if not changed
        {
            return
        }

        .showing = true
        for visible, node in rig.visible
        {
            .shown[node] = visible
        }

        for track, index in rig.tracks where track.path == .Visibility
        {
            .shown[track.target] = .trackShows[index]
        }

        for index in rig.order
        {
            let parent = rig.parents[index]
            .shown[index] = .shown[index] and (parent == Swag.U32.Max or .shown[parent])
        }
    }

    // Samples the players over the rest pose, then computes the world transform of every node.
    mtd pose()
    {
        let rig = unwrap .rig
        // The player is public data: compare its sampling inputs, not its pause flag. A
        // held end frame or a zero-speed player can reuse the same pose as a paused one.
        if .players.count == 1
        {
            let player = ref .players[0]
            if .cachedPose and player.clip == .cachedClip and
               Memory.bytesEqual(ref player.time, ref .cachedTime) and
               Memory.bytesEqual(ref player.weight, ref .cachedWeight) and
               Memory.bytesEqual(ref .root, ref .stillRoot)
            {
                return
            }

            .cachedClip   = player.clip
            .cachedTime   = player.time
            .cachedWeight = player.weight
            .cachedPose   = true
        }
        else
        {
            .cachedPose = false
        }

        for ref value in .values
        {
            deref value = 0
        }

        for ref value in .valueCoverage
        {
            deref value = 0
        }

        var moves = false
        for player in .players where player.isActive() and player.clip < rig.clips.count
        {
            moves = moves or rig.clipMoves[player.clip]
        }

        // The nodes already hold the rest pose: only the other properties change.
        if not moves and .still and Memory.compare(ref .root, ref .stillRoot, #sizeof(Matrix4x4)) == 0
        {
            for player in .players where player.isActive() and player.clip < rig.clips.count
            {
                .accumulate(player)
            }

            .poseTracks()
            return
        }

        .still        = not moves
        .stillRoot    = .root
        .writtenWorld = 0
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

        .poseTracks()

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
        for channel, index in clip.channels
        {
            let sampler = ref clip.samplers[channel.sampler]
            let track   = rig.clipTracks[player.clip][index]
            if track != Swag.U32.Max
            {
                .accumulateTrack(track, sampler, time, weight)
                continue
            }

            let node    = channel.target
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

            default:
                break
            }
        }
    }

    // Adds the value of `sampler` at `time`, times `weight`, to track `index` of the rig.
    mtd accumulateTrack(index: u32, sampler: *const AnimationSampler, time, weight: f32)
    {
        let track = ref (unwrap .rig).tracks[index]
        .valueCoverage[index] += weight
        if track.path == .Visibility
        {
            .values[track.first] += sampleHeld(sampler, time) != 0 ? weight : 0
            return
        }

        var value: [4] f32
        sampleValues(sampler, time, value[0 until sampler.components])
        for component in track.components
        {
            .values[track.first + component] += value[component] * weight
        }
    }

    // Writes the pose into the render world: moves every item the nodes place, then deforms the
    // instances of skinned and morphed meshes. Returns whether a mesh placement moved.
    mtd write(world: *RenderWorld)->bool
    {
        let rig = unwrap .rig
        if .bound and rig.animatesEnvironment
        {
            world.environmentIntensity = .environmentLight
        }

        for index in rig.livelyItems
        {
            let item   = ref rig.items[index]
            let placed = .items[index]
            if item.kind == .Light and rig.animatesLights and world.containsItem(placed)
            {
                world.setLight(placed.light(), .lights[item.source])
            }

            if item.toggles and .nodeShown(item.node) != world.containsItem(placed)
            {
                .toggled = true
            }
        }

        // The world already holds this pose, and nothing else moved its instances since.
        if .writtenWorld == cast(u64, world) and .writtenPlaced == world.placementRevision
        {
            return false
        }

        var moved = false
        for item, index in rig.items
        {
            if world.placeItem(.items[index], item.offset, .worlds[item.node])
            {
                moved = true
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

        if .still
        {
            .writtenWorld  = cast(u64, world)
            .writtenPlaced = world.placementRevision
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
