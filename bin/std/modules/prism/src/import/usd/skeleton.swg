#global namespace Usd

using Core, Core.Math

// A skeleton placed in the scene, with one node per joint.
private struct PlacedSkeleton
{
    node:        u32                // Node of the skeleton prim, whose children are the root joints.
    animation:   u32 = NoPrim       // `SkelAnimation` that drives it, or `NoPrim`.
    joints:      Array!{u32}        // Node of each joint, in the order of the skeleton.
    indices:     HashTable!{String, u32}     // Position in `joints` by name.
    inverseBind: Array!{Affine}     // From the space of the skeleton at bind time to each joint.
}

// Remembers what a skin was made from, so that the parts of a character share one.
private struct SkinSource
{
    skeleton: u32             // Index in `SkeletonBuilder.skeletons`.
    geometry: Affine = Affine.Identity     // Space of the mesh at bind time.
    joints:   Array!{u32}     // Positions of the joints in the skeleton.
}

// Creates the joints, the skins and the skeletal animation of a scene whose other nodes exist.
private struct SkeletonBuilder
{
    builder:    *SceneBuilder
    parents:    Array!{u32}     // Parent of each node, `NoNode` for a root.
    placements: Array!{u32}     // Number of nodes of each prim.
    skeletons:  Array!{PlacedSkeleton}
    skins:      Array!{SkinSource}     // Indexed like `Scene.skins`.
}

// Binds every mesh built with influences to its skeleton, and animates skeletons and blend
// shapes. Called once, after every node of the scene exists.
//
// A joint becomes a node under the one of its skeleton. The nodes take the pose of the first
// frame, and the keyframes join the animation of the rest of the stage.
func finishSkeletons(builder: *SceneBuilder) fail
{
    var skeletons = SkeletonBuilder{builder: builder}
    skeletons.linkNodes()
    let nodeCount = builder.scene.nodes.count
    for index in nodeCount
    {
        let mesh = builder.scene.nodes[index].mesh
        if mesh == NoMesh or index >= builder.nodePrims.count or builder.nodePrims[index] == NoPrim
        {
            continue
        }

        let isSkinned = builder.scene.meshes[mesh].isSkinned()
        let isMorphed = builder.scene.meshes[mesh].targetCount() != 0
        if isSkinned or isMorphed
        {
            try checkImportCancellation("USD")
            try skeletons.bindMesh(cast(u32, index), isSkinned, isMorphed)
        }
    }
}

private impl SkeletonBuilder
{
    mtd linkNodes()
    {
        let nodes = ref .builder.scene.nodes
        .parents.resize(nodes.count)
        for ref parent in .parents
        {
            deref parent = NoNode
        }

        for ref node, index in deref nodes
        {
            for child in node.children
            {
                .parents[child] = cast(u32, index)
            }
        }

        .placements.resize(.builder.stage.prims.count)
        for prim in .builder.nodePrims where prim != NoPrim
        {
            .placements[prim] += 1
        }
    }

    // Returns the prims from the one of `node` up to the root of the stage, each instance in the
    // place of its prototype.
    mtd const ancestorsOfNode(node: u32)->Array!{u32}
    {
        var result: #returntype
        let stage   = .builder.stage
        var current = node
        while current != NoNode
        {
            let prim   = .builder.nodePrims[current]
            let parent = .parents[current]
            let above  = parent == NoNode ? NoPrim : .builder.nodePrims[parent]
            current = parent
            if prim == NoPrim
            {
                continue
            }

            // Prims between two nodes have none of their own, such as scopes.
            let prototype = above == NoPrim ? NoPrim : stage.prims[above].prototype
            var step      = prim
            while step != NoPrim and step != above and step != prototype
            {
                result.add(step)
                step = stage.prims[step].parent
            }
        }

        return result
    }

    // Returns the node of `prim` closest to `node` in the hierarchy: the one of the same instance
    // when several instances place the prim. `NoNode` when it has none.
    mtd const nodeNear(prim, node: u32)->u32
    {
        let first = .builder.primNodes[prim]
        if first == NoNode or .placements[prim] <= 1
        {
            return first
        }

        // Climb from `node`; the first ancestor above a node of the prim is the closest one.
        var depths: HashTable!{u32, u32}
        var current = node
        var depth   = 0_u32
        while current != NoNode
        {
            depths.add(current, depth)
            current = .parents[current]
            depth   += 1
        }

        var result  = first
        var nearest = Swag.U32.Max
        for owner, index in .builder.nodePrims where owner == prim
        {
            current = cast(u32, index)
            while current != NoNode and not depths.contains(current)
            {
                current = .parents[current]
            }

            let climbed = current == NoNode ? depth : depths[current]
            if climbed < nearest
            {
                nearest = climbed
                result  = cast(u32, index)
            }
        }

        return result
    }

    mtd bindMesh(node: u32, isSkinned, isMorphed: bool) fail
    {
        let ancestors = .ancestorsOfNode(node)
        let skeleton  = inheritedTarget(.builder, ancestors.toSlice(), "skel:skeleton", "Skeleton")
        var animation = inheritedTarget(.builder, ancestors.toSlice(), "skel:animationSource", "SkelAnimation")
        if skeleton != NoPrim
        {
            let skeletonNode = .nodeNear(skeleton, node)
            if skeletonNode == NoNode
            {
                fail invalidError("USD skeleton \"%\" is outside the scene that its mesh is in", .builder.stage.pathOf(skeleton))
            }

            let placed = try .placeSkeleton(skeleton, skeletonNode, animation)
            if .skeletons[placed].animation != NoPrim
            {
                animation = .skeletons[placed].animation
            }

            if isSkinned
            {
                .builder.scene.nodes[node].skin = try .skinFor(node, ancestors.toSlice(), skeleton, placed)
            }
        }

        if isMorphed and animation != NoPrim
        {
            try .animateWeights(node, animation)
        }
    }

    // Returns the skeleton placed by `node`, creating its joints the first time. A skeleton
    // without an animation of its own takes the one its mesh names, `fallback`.
    mtd placeSkeleton(prim, node, fallback: u32)->u32 fail
    {
        for ref known, index in .skeletons where known.node == node
        {
            return cast(u32, index)
        }

        let skeleton = ref .builder.stage.prims[prim]
        let path     = .builder.stage.pathOf(prim)
        let joints   = skeleton.property("joints")
        let count    = joints == null ? 0_u64 : joints.value.strings.count
        if count > Swag.U16.Max
        {
            fail limitError("USD skeleton \"%\" has % joints, more than %", path, count, Swag.U16.Max)
        }

        if .builder.scene.nodes.count + count > .builder.options.maxNodes
        {
            fail limitError("USD skeleton \"%\" exceeds the limit of % nodes with its % joints", path, .builder.options.maxNodes, count)
        }

        var placed    = PlacedSkeleton{node: node}
        let ancestors = .ancestorsOfNode(node)
        placed.animation = inheritedTarget(.builder, ancestors.toSlice(), "skel:animationSource", "SkelAnimation")
        if placed.animation == NoPrim
        {
            placed.animation = fallback
        }

        // Name the joints first: a parent can be listed after its children.
        for index in count
        {
            let name = ref joints!.value.strings[index]
            if placed.indices.contains(deref name)
            {
                fail invalidError("USD skeleton \"%\" lists joint \"%\" twice", path, deref name)
            }

            placed.indices.add(deref name, cast(u32, index))
        }

        var parents: Array!{u32}
        for index in count
        {
            parents.add(parentJoint(ref placed.indices, joints!.value.strings[index]))
        }

        let bind = try jointMatrices(skeleton, "bindTransforms", count, path)
        let rest = try jointMatrices(skeleton, "restTransforms", count, path)
        if bind.isEmpty() and rest.isEmpty() and count != 0
        {
            fail invalidError("USD skeleton \"%\" has neither bind nor rest transforms", path)
        }

        .addJoints(ref placed, joints, parents.toSlice(), bind.toSlice(), rest.toSlice())
        try addInverseBinds(ref placed, bind.toSlice(), rest.toSlice(), parents.toSlice(), path)
        if placed.animation != NoPrim
        {
            try .animateJoints(ref placed)
        }

        .skeletons.add(#move placed)
        return cast(u32, .skeletons.count - 1)
    }

    // Adds one node per joint, at rest: the authored rest pose, else the one of the binding.
    mtd addJoints(placed: *PlacedSkeleton, joints: maybe *const Property, parents: [..] const u32, bind, rest: [..] const Affine)
    {
        let first = cast(u32, .builder.scene.nodes.count)
        for parent, index in parents
        {
            var local = rest.count ? rest[index] : bind[index]
            if not rest.count and parent != NoNode and bind[parent].determinant() != 0
            {
                local = bind[index].multiplied(bind[parent].inverted())
            }

            let name = joints!.value.strings[index].toString()
            let pose = local.decomposed()
            var node: Node
            node.name        = lastElement(name)
            node.translation = pose.placement.translationVector()
            node.rotation    = pose.placement.rotation.toQuaternion()
            node.scale       = pose.placement.scaleVector()
            if not pose.isExact
            {
                node.matrix    = local.toMatrix4x4()
                node.hasMatrix = true
            }

            let owner = parent == NoNode ? placed.node : first + parent
            placed.joints.add(first + cast(u32, index))
            .builder.scene.nodes.add(#move node)
            .builder.nodePrims.add(NoPrim)
            .parents.add(owner)
        }

        for joint in placed.joints
        {
            .builder.scene.nodes[.parents[joint]].children.add(joint)
        }
    }

    // Returns the skin of mesh node `node`, shared by the meshes bound the same way.
    mtd skinFor(node: u32, ancestors: [..] const u32, skeleton, placed: u32)->u32 fail
    {
        let stage  = .builder.stage
        let path   = stage.pathOf(.builder.nodePrims[node])
        var source = SkinSource{skeleton: placed}
        if let property = inheritedProperty(stage, ancestors, "primvars:skel:geomBindTransform")
        {
            if let value = constantValue(property) where elementLayout(value.type).count == 16 and value.count() > 0
            {
                source.geometry = affineAt(value, 0)
            }
        }

        for name in boundJoints(stage, ancestors, skeleton)
        {
            let joint = .skeletons[placed].indices.tryFind(deref name)
            if joint == null
            {
                fail invalidError("USD mesh \"%\" is bound to joint \"%\", which its skeleton lacks", path, deref name)
            }

            source.joints.add(joint.value)
        }

        // Another instance of the mesh can be under a skeleton with fewer joints.
        for ref primitive in .builder.scene.meshes[.builder.scene.nodes[node].mesh].primitives
        {
            for ref set in primitive.influences
            {
                for joint in set.joints where joint >= source.joints.count
                {
                    fail invalidError("USD mesh \"%\" leans on joint %, beyond the % joints it is bound to", path, joint, source.joints.count)
                }
            }
        }

        for ref known, index in .skins where known.skeleton == placed and known.geometry.m == source.geometry.m
        {
            if known.joints.toSlice() == source.joints.toSlice()
            {
                return cast(u32, index)
            }
        }

        var skin: Skin
        skin.name     = .builder.nameOf(skeleton)
        skin.skeleton = .skeletons[placed].node
        for joint in source.joints
        {
            skin.joints.add(.skeletons[placed].joints[joint])
            skin.inverseBindMatrices.add(source.geometry.multiplied(.skeletons[placed].inverseBind[joint]).toMatrix4x4())
        }

        .skins.add(#move source)
        .builder.scene.skins.add(#move skin)
        return cast(u32, .skins.count - 1)
    }

    // Animates the joints of `placed` with the translations, rotations and scales of its source.
    mtd animateJoints(placed: *PlacedSkeleton) fail
    {
        let animation = ref .builder.stage.prims[placed.animation]
        let names     = animation.property("joints")
        if names == null
        {
            return
        }

        // Joints the skeleton lacks are left out, and the ones it adds stay at rest.
        var nodes: Array!{u32}
        for name in names.value.strings
        {
            let joint = placed.indices.tryFind(deref name)
            nodes.add(joint == null ? NoNode : placed.joints[joint.value])
        }

        let path = .builder.stage.pathOf(placed.animation)
        for channel in [AnimationPath.Translation, AnimationPath.Rotation, AnimationPath.Scale]
        {
            let name     = channel == .Translation ? "translations" : (channel == .Rotation ? "rotations" : "scales")
            let property = animation.property(name)
            if property == null
            {
                continue
            }

            let track = try .readTrack(property, channel == .Rotation ? 4 : 3, nodes.count, path)
            for node, index in nodes where node != NoNode
            {
                .animateJoint(node, channel, track, index)
            }
        }
    }

    // Moves `node` to the first frame of value `index` of `track`, and adds its keyframes when it
    // changes.
    mtd animateJoint(node: u32, path: AnimationPath, track: *const AnimationTrack, index: u64)
    {
        if track.times.isEmpty()
        {
            return
        }

        let components = track.components
        var sampler    = AnimationSampler{times: track.times, components: cast(u32, components)}
        for ref key in track.keys
        {
            let first = index * components
            if path != .Rotation
            {
                sampler.values.add(key.toSlice()[first until first + components])
                continue
            }

            // Half-precision rotations are not quite unit ones.
            let turn = Quaternion{key[first], key[first + 1], key[first + 2], key[first + 3]}.normalized()
            sampler.values.add([turn.x, turn.y, turn.z, turn.w])
        }

        let start  = startValue(ref sampler, path == .Rotation)
        let target = ref .builder.scene.nodes[node]
        target.hasMatrix = false
        switch path
        {
        case .Translation: target.translation = {start[0], start[1], start[2]}
        case .Rotation:    target.rotation = {start[0], start[1], start[2], start[3]}
        case .Scale:       target.scale = {start[0], start[1], start[2]}
        case .Weights, .Visibility: break
        }

        if isMoving(ref sampler)
        {
            .addChannel(node, path, #move sampler)
        }
    }

    // Animates the morph target weights of mesh node `node`, whose blend shapes the source names
    // in an order of its own.
    mtd animateWeights(node, animation: u32) fail
    {
        let stage    = .builder.stage
        let mesh     = ref stage.prims[.builder.nodePrims[node]]
        let names    = mesh.property("skel:blendShapes")
        let source   = stage.prims[animation].property("blendShapes")
        let property = stage.prims[animation].property("blendShapeWeights")
        let count    = .builder.scene.meshes[.builder.scene.nodes[node].mesh].targetCount()
        let shapes   = shapeWeightsOf(.builder, .builder.nodePrims[node])
        if names == null or
           source == null or
           property == null or
           names.value.strings.count != shapes.count
        {
            return
        }

        let path  = stage.pathOf(animation)
        let track = try .readTrack(property, 1, source.value.strings.count, path)
        if track.times.isEmpty()
        {
            return
        }

        var indices: HashTable!{String, u32}
        for name, index in source.value.strings
        {
            indices.add(deref name, cast(u32, index))
        }

        // Weight of the source that drives each shape, or `NoNode`.
        var drivers: Array!{u32}
        for name in names.value.strings
        {
            let driver = indices.tryFind(deref name)
            drivers.add(driver == null ? NoNode : driver.value)
        }

        // A weight that crosses an inbetween turns there, so the clip needs a keyframe.
        let limit   = .builder.options.maxVertices / count
        var sampler = AnimationSampler{components: cast(u32, count)}
        var spread: Array!{f32}
        var turns:  Array!{f32}
        for ref key, index in track.keys
        {
            turns.clear()
            let time     = track.times[index]
            let previous = index ? index - 1 : 0_u64
            let start    = track.times[previous]
            for driver, shape in drivers where driver != NoNode
            {
                shapes[shape].addTurns(start, time, track.keys[previous][driver], key[driver], ref turns)
            }

            turns.add(time)
            Slice.sort(turns.toSlice())
            if sampler.times.count + turns.count > limit
            {
                fail limitError("USD animation \"%\" has too many blend shape weights", path)
            }

            for turn in turns
            {
                if not sampler.times.isEmpty() and turn <= sampler.times.back()
                {
                    continue
                }

                let blend = time > start ? (turn - start) / (time - start) : 1_f32
                sampler.times.add(turn)
                for driver, shape in drivers
                {
                    let weight = driver == NoNode ? 0_f32 : Math.lerp(track.keys[previous][driver], key[driver], blend)
                    spread.resize(shapes[shape].targetCount())
                    shapes[shape].spread(weight, spread.toSlice())
                    sampler.values.add(spread.toSlice())
                }
            }
        }

        .builder.scene.nodes[node].weights = startValue(ref sampler, false)
        if isMoving(ref sampler)
        {
            .addChannel(node, .Weights, #move sampler)
        }
    }

    // Adds a channel to the one clip of the scene, which the animated transforms share.
    mtd addChannel(node: u32, path: AnimationPath, sampler: #move AnimationSampler)
    {
        let animations = ref .builder.scene.animations
        if animations.isEmpty()
        {
            animations.add({})
        }

        let clip = ref animations[0]
        clip.channels.add({node, path, cast(u32, clip.samplers.count)})
        clip.samplers.add(#move sampler)
    }

    // Reads the values of an array attribute over time, `count` elements of `components` each.
    mtd const readTrack(property: *const Property, components, count: u64, path: string)->AnimationTrack fail
    {
        var result: #returntype
        result.components = components
        if property.samples.times.count != property.samples.values.count
        {
            fail invalidError("USD animation \"%\" has % times for % samples of \"%\"", path, property.samples.times.count, property.samples.values.count, property.name)
        }

        for ref sample, index in property.samples.values where sample.isValid()
        {
            // Two time codes can fall on the same second once rounded.
            let time = .builder.seconds(property.samples.times[index])
            if not Math.isFinite(time) or (not result.times.isEmpty() and time <= result.times.back())
            {
                continue
            }

            result.times.add(time)
            result.keys.add(try elementsOf(sample, components, count, path, property.name))
        }

        if result.times.isEmpty() and property.value.isValid()
        {
            result.times.add(0)
            result.keys.add(try elementsOf(ref property.value, components, count, path, property.name))
        }

        return result
    }
}

// The keyframes of an array attribute.
private struct AnimationTrack
{
    times:      Array!{f32}             // Seconds, strictly increasing.
    keys:       Array!{Array!{f32}}     // Every element at each time.
    components: u64                     // Numbers per element.
}

private func elementsOf(value: *const Value, components, count: u64, path, name: string)->Array!{f32} fail
{
    var result: #returntype = value.floats()
    if elementLayout(value.type).count != components or result.count != components * count
    {
        fail invalidError("USD animation \"%\" has % \"%\" for % names", path, value.count(), name, count)
    }

    for ref number in result where not Math.isFinite(deref number)
    {
        deref number = 0
    }

    return result
}

// Returns the value of `sampler` at time zero, the first frame.
private func startValue(sampler: *const AnimationSampler, isRotation: bool)->Array!{f32}
{
    let size = cast(u64, sampler.components)
    var next = 0_u64
    while next < sampler.times.count and sampler.times[next] <= 0
    {
        next += 1
    }

    let last  = next == 0 ? 0_u64 : next - 1
    let after = Math.min(next, sampler.times.count - 1)
    let span  = sampler.times[after] - sampler.times[last]
    let blend = span > 0 ? -sampler.times[last] / span : 0_f32
    let from  = sampler.values.toSlice()[last * size until (last + 1) * size]
    let goal  = sampler.values.toSlice()[after * size until (after + 1) * size]
    var result: Array!{f32}
    if isRotation
    {
        let turn = Quaternion.slerp({from[0], from[1], from[2], from[3]}, {goal[0], goal[1], goal[2], goal[3]}, blend)
        result.add([turn.x, turn.y, turn.z, turn.w])
        return result
    }

    for i in size
    {
        result.add(from[i] + (goal[i] - from[i]) * blend)
    }

    return result
}

// Reports whether a keyframe differs from the first.
private func isMoving(sampler: *const AnimationSampler)->bool
{
    for value, index in sampler.values where value != sampler.values[index % sampler.components]
    {
        return true
    }

    return false
}

// Returns the position of the nearest listed ancestor of the joint path `name`, or `NoNode`.
private func parentJoint(indices: *const HashTable!{String, u32}, name: string)->u32
{
    var end = name.count
    while end > 0
    {
        end -= 1
        if name[end] != '/'
        {
            continue
        }

        if let parent = indices.tryFind(name[0 until end])
        {
            return parent.value
        }
    }

    return NoNode
}

private func lastElement(path: string)->string
{
    var start = path.count
    while start > 0 and path[start - 1] != '/'
    {
        start -= 1
    }

    return path[start to]
}

// Reads one matrix per joint, or none when the attribute is absent.
private func jointMatrices(skeleton: *const Prim, name: string, count: u64, path: string)->Array!{Affine} fail
{
    var result: #returntype
    let property = skeleton.property(name)
    if property == null or property.value.count() == 0
    {
        return result
    }

    if elementLayout(property.value.type).count != 16 or property.value.count() != count
    {
        fail invalidError("USD skeleton \"%\" has % \"%\" for % joints", path, property.value.count(), name, count)
    }

    for index in count
    {
        let matrix = affineAt(ref property.value, index)
        if not matrix.isFinite()
        {
            fail invalidError("USD skeleton \"%\" has \"%\" that are not finite for joint %", path, name, index)
        }

        result.add(matrix)
    }

    return result
}

private func affineAt(value: *const Value, index: u64)->Affine
{
    var result: #returntype
    for row in 4_u64
    {
        for column in 3_u64
        {
            result.m[row, column] = value.number(index * 16 + row * 4 + column)
        }
    }

    return result
}

// Inverts the bind transforms, or the rest pose brought to the space of the skeleton when the
// file has none.
private func addInverseBinds(placed: *PlacedSkeleton, bind, rest: [..] const Affine, parents: [..] const u32, path: string) fail
{
    for _, index in parents
    {
        var world = bind.count ? bind[index] : rest[index]
        if not bind.count
        {
            var parent = parents[index]
            while parent != NoNode
            {
                world  = world.multiplied(rest[parent])
                parent = parents[parent]
            }
        }

        let determinant = world.determinant()
        if determinant == 0 or not Math.isFinite(1 / determinant)
        {
            fail invalidError("USD skeleton \"%\" binds joint % with a transform that has no inverse", path, index)
        }

        placed.inverseBind.add(world.inverted())
    }
}
