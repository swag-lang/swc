#global namespace Gltf

using Core, Core.Math

// Skins, morph targets and animations: the parts of a glTF document that move a scene.
//
// `KHR_animation_pointer` channels name their property by a JSON pointer ([[parsePointer]]). One
// that the scene cannot hold is skipped, and lists the extension in `Scene.ignoredExtensions`.
impl Parser
{
    // Reads the joint influence sets and the morph targets of `primitive` into `result`, whose
    // positions are already read.
    mtd importDeformation(primitive: PrimitiveEntry, user: string, result: *Primitive) fail
        where ends result.influences
        where ends result.targets
    {
        let vertexCount = result.positions.count

        // Joints are unsigned integers; weights are floats or normalized unsigned integers.
        for set in MaxInfluenceSets
        {
            let influence = primitive.attributes.influences(set)
            let joints    = influence.joints
            let weights   = influence.weights
            if joints == Missing and weights == Missing
            {
                continue
            }

            if joints == Missing or weights == Missing
            {
                fail invalidError("glTF % has JOINTS_% or WEIGHTS_% without the other", user, set, set)
            }

            let jointData  = try .vertexAccessor(joints, "JOINTS", "unsigned byte or short VEC4", 4, .Uint8 | .Uint16, vertexCount, user)
            let weightData = try .vertexAccessor(weights, "WEIGHTS", "float or normalized unsigned VEC4", 4, .Float | .Unorm8 | .Unorm16, vertexCount, user)
            var influences: SkinInfluences
            jointData.appendJoints(ref influences.joints)
            weightData.appendVectors(ref influences.weights)
            result.influences.add(#move influences)
        }

        // Target offsets are floats, or integers under KHR_mesh_quantization.
        let quantizedPositions = .quantized ? Encoding.Normalized | Encoding.Integer : Encoding.None
        let quantizedVectors   = .quantized ? Encoding.Snorm8 | Encoding.Snorm16 : Encoding.None
        for attributes, index in primitive.targets
        {
            let targetUser = Format.toString("% morph target %", user, index)
            var target: MorphTarget
            if attributes.position != Missing
            {
                let data = try .vertexAccessor(attributes.position, "POSITION", "float VEC3", 3, .Float | quantizedPositions, vertexCount, targetUser)
                try .countCopiedBytes(data.count * #sizeof(Vector3))
                data.appendVectors(ref target.positions)
            }

            if attributes.normal != Missing
            {
                let data = try .vertexAccessor(attributes.normal, "NORMAL", "float VEC3", 3, .Float | quantizedVectors, vertexCount, targetUser)
                try .countCopiedBytes(data.count * #sizeof(Vector3))
                data.appendVectors(ref target.normals)
            }

            if attributes.tangent != Missing
            {
                let data = try .vertexAccessor(attributes.tangent, "TANGENT", "float VEC3", 3, .Float | quantizedVectors, vertexCount, targetUser)
                try .countCopiedBytes(data.count * #sizeof(Vector3))
                data.appendVectors(ref target.tangents)
            }

            result.targets.add(#move target)
        }
    }

    // Returns the elements of the per-vertex accessor `accessor`, checked against its shape and
    // the vertex count.
    mtd vertexAccessor(accessor: u32, name, expected: string, components: u32, allowed: Encoding, vertexCount: u64, user: string)->AccessorData fail
    {
        let shape = try .accessorShape(accessor, user)
        if shape.isShaped(components, allowed) and shape.count != vertexCount
        {
            fail invalidError("glTF % has % % values for % positions", user, shape.count, name, vertexCount)
        }

        let data = try .accessor(accessor, user)
        if not data.isShaped(components, allowed)
        {
            fail invalidError("glTF accessor % holds % values that are not %", accessor, name, expected)
        }

        return data
    }

    // Checks that every primitive of mesh `index` has as many morph targets as the mesh has
    // default weights.
    //
    // Points and lines are not morphed: the weights of a mesh made of them alone are checked
    // against the targets its primitives declare, then dropped.
    mtd checkTargets(mesh: *Mesh, index: u32) fail
        where ends .markTargets
    {
        let source      = ref .document.meshes[index].primitives
        var isMarksOnly = not source.isEmpty()
        for primitive in deref source where primitive.mode >= TrianglesMode
        {
            isMarksOnly = false
            break
        }

        var targetCount = mesh.targetCount()
        if isMarksOnly
        {
            targetCount = source[0].targets.count
            for primitive in deref source where primitive.targets.count != targetCount
            {
                fail invalidError("glTF mesh % has primitives with different numbers of morph targets", index)
            }
        }
        else
        {
            for primitive in mesh.primitives where primitive.targets.count != targetCount
            {
                fail invalidError("glTF mesh % has primitives with different numbers of morph targets", index)
            }
        }

        if not mesh.weights.isEmpty() and mesh.weights.count != targetCount
        {
            fail invalidError("glTF mesh % has % default weights for % morph targets", index, mesh.weights.count, targetCount)
        }

        .markTargets.add(isMarksOnly ? targetCount : 0)
        if isMarksOnly
        {
            mesh.weights.clear()
        }
    }

    // Checks the skin and the morph weights of document node `index`.
    mtd checkNodeDeformation(scene: *Scene, index: u32) fail
    {
        let node = ref .document.nodes[index]
        if node.skin != Missing and node.skin >= .document.skins.count
        {
            fail invalidError("glTF node % refers to missing skin %", index, node.skin)
        }

        if node.weights.isEmpty()
        {
            return
        }

        if node.mesh == Missing
        {
            fail invalidError("glTF node % has morph weights but no mesh", index)
        }

        let targetCount = .markTargets[node.mesh] ? .markTargets[node.mesh] : scene.meshes[node.mesh].targetCount()
        if node.weights.count != targetCount
        {
            fail invalidError("glTF node % has % morph weights for % morph targets", index, node.weights.count, targetCount)
        }
    }

    // Reads every skin, then checks the joints that the vertices of skinned meshes name.
    mtd importSkins(scene: *Scene)->Array!{Skin} fail
    {
        var result: #returntype
        for entry, index in .document.skins
        {
            let user = Format.toString("skin %", index)
            if entry.joints.isEmpty()
            {
                fail invalidError("glTF % has no joints", user)
            }

            var skin: Skin
            skin.name = entry.name
            skin.joints.reserve(entry.joints.count)
            for joint in entry.joints
            {
                skin.joints.add(try .importedNode(joint, user))
            }

            if entry.skeleton != Missing
            {
                skin.skeleton = try .importedNode(entry.skeleton, user)
            }

            // One matrix per joint, the identity when the file gives none.
            skin.inverseBindMatrices.resize(entry.joints.count)
            if entry.inverseBindMatrices == Missing
            {
                for ref matrix in skin.inverseBindMatrices
                {
                    matrix.setIdentity()
                }
            }
            else
            {
                let data = try .accessor(entry.inverseBindMatrices, user)
                if not data.isShaped(16, .Float)
                {
                    fail invalidError("glTF accessor % holds inverse bind matrices that are not float MAT4", entry.inverseBindMatrices)
                }

                if data.count < entry.joints.count
                {
                    fail invalidError("glTF % has % inverse bind matrices for % joints", user, data.count, entry.joints.count)
                }

                // Column-major for column vectors, read in order into rows: the same transform
                // for row vectors.
                for ref matrix, joint in skin.inverseBindMatrices
                {
                    for element in 16
                    {
                        matrix.m[element / 4, element % 4] = data.float(joint, cast(u32, element))
                    }
                }
            }

            result.add(#move skin)
        }

        // A vertex must not lean on a joint its skin lacks. A joint index that only carries a zero
        // weight is set to the first joint, so that no reader indexes past the skin.
        for node, index in scene.nodes where node.skin != NoSkin and node.mesh != NoMesh
        {
            let jointCount = result[node.skin].joints.count
            for ref primitive in scene.meshes[node.mesh].primitives
            {
                for ref set in primitive.influences
                {
                    for ref joint, position in set.joints where deref joint >= jointCount
                    {
                        let weights         = set.weights[position / 4]
                        let weight: [4] f32 = [weights.x, weights.y, weights.z, weights.w]
                        if weight[position % 4] != 0
                        {
                            fail invalidError("glTF node % skins a vertex with joint %, beyond the % joints of skin %", index, deref joint, jointCount, node.skin)
                        }

                        deref joint = 0
                    }
                }
            }
        }

        return result
    }

    // Returns the scene index of document node `node`, which `user` names.
    mtd const importedNode(node: u32, user: string)->u32 fail
    {
        if node >= .document.nodes.count
        {
            fail invalidError("glTF % refers to missing node %", user, node)
        }

        // A node outside the imported scene keeps no index; its user treats it as absent.
        return .sceneNodes[node]
    }

    // Returns the property that the JSON pointer `pointer` names, its index being that of its owner
    // in `scene`, or [[UnknownPointer]] when the scene holds no such property.
    mtd pointedProperty(scene: *Scene, pointer: string)->PointedProperty
    {
        let property = parsePointer(pointer)
        if not property.known
        {
            return UnknownPointer
        }

        switch property.path.target()
        {
        case .Node:

            // A node outside the imported scene animates nothing that could be missed.
            return property.index < .document.nodes.count ? property : UnknownPointer

        case .Material:
            if property.index >= scene.materials.count or
               (property.path.isTextureTransform() and not scene.materials[property.index].texture(property.slot).isPresent())
            {
                return UnknownPointer
            }

        case .Light:
            if property.index >= scene.lights.count
            {
                return UnknownPointer
            }

        case .Environment: return UnknownPointer

        case .Camera:
            if property.index >= scene.cameras.count or
               (scene.cameras[property.index].kind == .Orthographic) != Utf8.contains(pointer, "/orthographic/")
            {
                return UnknownPointer
            }
        }

        return property
    }

    // Reads every animation. Channels that target no imported node are dropped, and so are those
    // whose pointer names nothing the scene holds.
    mtd importAnimations(scene: *Scene)->Array!{Animation} fail
        where ends scene.ignoredExtensions
    {
        var result: #returntype
        var unread = false
        for entry, index in .document.animations
        {
            var animation: Animation
            animation.name = entry.name
            animation.samplers.resize(entry.samplers.count)
            for channel, channelIndex in entry.channels
            {
                let user = Format.toString("animation % channel %", index, channelIndex)
                if channel.sampler >= entry.samplers.count
                {
                    fail invalidError("glTF % refers to missing sampler %", user, channel.sampler)
                }

                var path:     AnimationPath
                var target = channel.target.node
                var slot:     TextureSlot
                let pathName: string = channel.target.path
                switch pathName
                {
                case "translation":
                    path = .Translation

                case "rotation":
                    path = .Rotation

                case "scale":
                    path = .Scale

                case "weights":
                    path = .Weights

                case "pointer":
                    let property = .pointedProperty(scene, channel.target.extensions.KHR_animation_pointer.pointer)
                    if not property.known
                    {
                        unread = true
                        continue
                    }

                    path   = property.path
                    target = property.index
                    slot   = property.slot

                default:
                    fail invalidError("glTF % animates the unknown property \"%\"", user, channel.target.path)
                }

                if target == Missing
                {
                    continue
                }

                if path.target() == .Node
                {
                    target = try .importedNode(target, user)
                    if target == Missing
                    {
                        continue
                    }
                }

                // Weights need a mesh with targets, one value per target.
                var components = path.components()
                if path == .Weights
                {
                    let mesh = scene.nodes[target].mesh

                    // Points and lines do not move: their clip is checked, then left out.
                    if mesh != NoMesh and .markTargets[mesh]
                    {
                        discard try .importAnimationSampler(entry.samplers[channel.sampler], path, cast(u32, .markTargets[mesh]), user)
                        continue
                    }

                    let targetCount = mesh == NoMesh ? 0 : scene.meshes[mesh].targetCount()
                    if targetCount == 0
                    {
                        fail invalidError("glTF % animates the morph weights of a node without morph targets", user)
                    }

                    components = cast(u32, targetCount)
                }

                let sampler = ref animation.samplers[channel.sampler]
                if sampler.components == 0
                {
                    deref sampler = try .importAnimationSampler(entry.samplers[channel.sampler], path, components, user)
                }
                else if sampler.components != components
                {
                    fail invalidError("glTF % shares a sampler with a channel of another shape", user)
                }

                animation.channels.add({target, path, channel.sampler, slot})
            }

            result.add(#move animation)
        }

        if unread
        {
            scene.ignoredExtensions.add("KHR_animation_pointer")
        }

        return result
    }

    // Reads the keyframes of `entry` for a channel animating `path` with `components` numbers per
    // value.
    mtd importAnimationSampler(entry: AnimationSamplerEntry, path: AnimationPath, components: u32, user: string)->AnimationSampler fail
    {
        var result: #returntype
        result.components = components
        let interpolation: string = entry.interpolation
        switch interpolation
        {
        case "", "LINEAR":  result.interpolation = .Linear
        case "STEP":        result.interpolation = .Step
        case "CUBICSPLINE": result.interpolation = .CubicSpline
        default:            fail invalidError("glTF % has the unknown interpolation \"%\"", user, entry.interpolation)
        }

        let input = try .accessor(entry.input, user)
        if not input.isShaped(1, .Float)
        {
            fail invalidError("glTF accessor % holds keyframe times that are not float scalars", entry.input)
        }

        if input.count == 0
        {
            fail invalidError("glTF % has no keyframes", user)
        }

        // Times never go back. Equal times are accepted: the later keyframe wins from that time.
        try .countCopiedBytes(input.count * #sizeof(f32))
        result.times.reserve(input.count)
        for key in input.count
        {
            let time = input.float(key, 0)
            if Math.isNaN(time) or (key and time < result.times.back())
            {
                fail invalidError("glTF accessor % holds keyframe times that decrease", entry.input)
            }

            result.times.add(time)
        }

        // Rotations and weights may be normalized integers; under KHR_mesh_quantization,
        // translations and scales may be integers too. A visibility is a boolean, stored in bytes.
        var allowed = Encoding.Float
        switch path
        {
        case .Rotation, .Weights:
            allowed |= Encoding.Normalized

        case .Visibility:
            allowed |= Encoding.Uint8

        default:
            if path.target() != .Node
            {
                allowed |= Encoding.Normalized
            }

            if .quantized
            {
                allowed |= Encoding.Normalized | Encoding.Integer
            }
        }

        let shape    = path == .Weights ? 1 : components
        let perKey   = cast(u64, path == .Weights ? components : 1) * (result.interpolation == .CubicSpline ? 3 : 1)
        let declared = try .accessorShape(entry.output, user)
        if declared.isShaped(shape, allowed) and declared.count != input.count * perKey
        {
            fail invalidError("glTF % has % output values for % keyframes", user, declared.count, input.count)
        }

        let output = try .accessor(entry.output, user)
        if not output.isShaped(shape, allowed)
        {
            fail invalidError("glTF accessor % holds animated values of the wrong type", entry.output)
        }

        try .countCopiedBytes(output.count * shape * #sizeof(f32))
        result.values.reserve(output.count * shape)
        output.readFloats(result.values.storage())
        result.values.count = output.count * shape
        return result
    }
}
