#global namespace Usd

using Core, Core.Math

// Joint of the skeleton of a mesh that only morphs. UsdSkel deforms nothing without a skeleton.
private const StandInJoint = "root"

// One joint of a USD skeleton.
struct SkeletonJoint
{
    node: u32 = NoNode     // Node it follows, or `NoNode` for one that never moves.
    path: String           // Names of its ancestors and its own, joined by `/`.
    name: String           // Name of the node.
    rest: Matrix4x4        // Transform relative to its parent joint.
    bind: Matrix4x4        // Transform to the space of the scene when the mesh was bound.
}

// The morph weights that one placed mesh takes from the animation of its skeleton.
struct MorphPlacement
{
    node:  u32
    names: String     // Prefix of the names of its targets.
}

// Writes skins and morph targets with UsdSkel.
impl SceneWriter
{
    // Writes a `SkelRoot` for every skin in use, with its skeleton and the meshes it deforms.
    mtd writeSkins() fail
    {
        let shown = .scene.reachedNodes()
        for skin in cast(u32, .scene.skins.count)
        {
            var placed:    Array!{u32}
            var instanced: Array!{u32}
            for index in .skinned where .skinOf(index) == skin
            {
                let list = .scene.nodes[index].instances.isEmpty() ? ref placed : ref instanced
                list.add(index)
            }

            if placed.isEmpty() and instanced.isEmpty()
            {
                continue
            }

            try checkExportCancellation()
            let joints = try .skeletonJoints(skin)
            for index in instanced
            {
                try .writeSkinnedInstances(index, skin, joints.toSlice())
            }

            if placed.isEmpty()
            {
                continue
            }

            let skelRoot = .addPrim(.root, .scene.skins[skin].name, "Skin", "SkelRoot")
            let skeleton = .addSkeleton(skelRoot, joints.toSlice())
            var morphs: Array!{MorphPlacement}
            for index in placed
            {
                let mesh = .scene.nodes[index].mesh
                var names: String
                if .scene.meshes[mesh].targetCount()
                {
                    names = Format.toString("mesh%_", morphs.count)
                    morphs.add(MorphPlacement{index, names})
                }

                let prim = .placeGeometry(skelRoot, mesh, skin, names)
                if not shown[index]
                {
                    .layer.prims[prim].authorToken("visibility", "invisible")
                }
            }

            .writeSkelAnimation(skelRoot, skeleton, joints.toSlice(), morphs.toSlice())
        }
    }

    // Writes the instances of node `index`, whose mesh `skin` deforms, as prims under the one of
    // the node that share a `SkelRoot`.
    //
    // The joints give the pose in the space of the scene and each instance places it in the space
    // of the node, so the shared root has the inverse of the transform of the node.
    private mtd writeSkinnedInstances(index, skin: u32, joints: [..] const SkeletonJoint) fail
    {
        let node      = ref .scene.nodes[index]
        let mesh      = ref .scene.meshes[node.mesh]
        let prototype = .addPrototype(mesh.name)
        let skelRoot  = .addPrim(prototype, .scene.skins[skin].name, "Skin", "SkelRoot")
        try .writeInverseTransform(skelRoot, index)

        let skeleton = .addSkeleton(skelRoot, joints)
        var morphs: Array!{MorphPlacement}
        if mesh.targetCount()
        {
            morphs.add(MorphPlacement{node: index})
        }

        discard .placeGeometry(skelRoot, node.mesh, skin, "")
        .writeSkelAnimation(skelRoot, skeleton, joints, morphs.toSlice())

        let path = .layer.pathOf(prototype)
        for ref instance, position in node.instances
        {
            if position % 4096 == 0
            {
                try checkExportCancellation()
            }

            let result = .addPrim(.nodePrims[index], mesh.name, "Mesh", "Xform")
            let prim   = ref .layer.prims[result]
            prim.references.prepended.add(Reference{primPath: path})
            prim.metadata.add(Field{"instanceable", scalarValue!{bool}(.Bool, true)})
            prim.author("xformOp:translate", "double3", vector3dValue(instance.position))
            prim.author("xformOp:orient", "quatf", scalarValue!{Quaternion}(.Quatf, instance.rotation.normalized()))
            prim.author("xformOp:scale", "float3", scalarValue!{Vector3}(.Vec3f, instance.scale))
            let operations: [?] String = [String.from("xformOp:translate"), "xformOp:orient", "xformOp:scale"]
            prim.author("xformOpOrder", "token[]", tokensValue(operations)).uniform = true
        }
    }

    // Gives `prim` the transform from the space of the scene to the one of node `index`, at every
    // time code while the clip moves the node.
    private mtd writeInverseTransform(prim, index: u32) fail
    {
        var times: Array!{f32}
        var ancestor = index
        while ancestor != NoNode
        {
            for path in [AnimationPath.Translation, .Rotation, .Scale]
            {
                if let sampler = .clip.sampler(ancestor, path)
                {
                    .clip.addDenseTimes(ref times, sampler)
                }
            }

            ancestor = .tree.parents[ancestor]
        }

        ClipTracks.order(ref times)
        let world = .scene.worldTransforms()[index]
        if not hasInverse(world)
        {
            fail invalidError("USD cannot store node %: it instances a skinned mesh, and its transform has no inverse", index)
        }

        let property = .layer.prims[prim].author("xformOp:transform", "matrix4d", matricesValue([world.inverted()], isArray: false))
        for time in times
        {
            var moved = Matrix4x4.createIdentity()
            ancestor = index
            while ancestor != NoNode
            {
                moved    = moved.multiplied(.clip.localTransform(.scene.nodes[ancestor], ancestor, time))
                ancestor = .tree.parents[ancestor]
            }

            // A node scaled to nothing shows nothing, whatever the pose.
            if hasInverse(moved)
            {
                property.samples.times.add(.clip.timeCode(time))
                property.samples.values.add(matricesValue([moved.inverted()], isArray: false))
            }
        }

        let operations: [?] String = [String.from("xformOp:transform")]
        .layer.prims[prim].author("xformOpOrder", "token[]", tokensValue(operations)).uniform = true
    }

    // Writes the rigid mesh of node `index`, whose morph targets need a skeleton, under `parent`.
    mtd writeMorphedMesh(parent, index: u32)->u32
    {
        let node   = ref .scene.nodes[index]
        let result = .addPrim(parent, .scene.meshes[node.mesh].name, "Mesh", "SkelRoot")

        var joint: SkeletonJoint
        joint.path = StandInJoint
        joint.rest.setIdentity()
        joint.bind.setIdentity()
        let skeleton = .addSkeleton(result, [joint])
        discard .placeGeometry(result, node.mesh, NoSkin, "")
        .writeSkelAnimation(result, skeleton, [joint], [MorphPlacement{node: index}])
        return result
    }

    // Writes the joint sets of `primitive`, renumbered from the skin to its skeleton.
    mtd writeInfluences(prim: *Prim, primitive: Primitive)
    {
        func addInfluences(prim: *Prim, name, typeName: string, value: Value, setCount: u64)
        {
            let primvar = prim.author(name, typeName, value)
            primvar.addMetadata("elementSize", scalarValue!{s32}(.Int, cast(s32, setCount * 4)))
            primvar.addMetadata("interpolation", Value.ofToken("vertex"))
        }

        let vertexCount = primitive.positions.count
        let setCount    = primitive.influences.count
        var indices: Array!{u32}
        var weights: Array!{f32}
        indices.reserve(vertexCount * setCount * 4)
        weights.reserve(vertexCount * setCount * 4)
        for vertex in vertexCount
        {
            for ref influence in primitive.influences
            {
                for slot in 4
                {
                    indices.add(.jointOrder[influence.joints[vertex * 4 + slot]])
                }

                let weight = influence.weights[vertex]
                weights.add([weight.x, weight.y, weight.z, weight.w])
            }
        }

        prim.applySchema("SkelBindingAPI")
        addInfluences(prim, "primvars:skel:jointIndices", "int[]", arrayValue!{u32}(.Int, indices.toSlice()), setCount)
        addInfluences(prim, "primvars:skel:jointWeights", "float[]", arrayValue!{f32}(.Float, weights.toSlice()), setCount)
    }

    // Writes the targets of `primitive` as child prims of its mesh, prim `index`.
    //
    // Their names start with `prefix`. The primitives of a mesh use the same ones, since the same
    // weights drive them. Tangent offsets are left out: USD has no tangents to move.
    mtd writeMorphTargets(index: u32, primitive: Primitive, prefix: string)
    {
        if primitive.targets.isEmpty()
        {
            return
        }

        var names: Array!{String}
        var paths: Array!{String}
        for ref target, targetIndex in primitive.targets
        {
            let name  = targetName(prefix, targetIndex)
            let shape = .layer.addPrim(index, name, "BlendShape")
            names.add(name)
            paths.add(.layer.pathOf(shape))

            // The schema requires offsets, even of a target that moves normals only.
            var still: Array!{Vector3}
            if target.positions.isEmpty()
            {
                still.resize(primitive.positions.count)
                still.fill(Vector3.Zero)
            }

            let offsets = target.positions.isEmpty() ? still.toSlice() : target.positions.toSlice()
            let prim    = ref .layer.prims[shape]
            prim.author("offsets", "vector3f[]", arrayValue!{Vector3}(.Vec3f, offsets)).uniform = true
            if not target.normals.isEmpty()
            {
                let normals = arrayValue!{Vector3}(.Vec3f, target.normals.toSlice())
                prim.author("normalOffsets", "vector3f[]", normals).uniform = true
            }
        }

        let prim = ref .layer.prims[index]
        prim.applySchema("SkelBindingAPI")
        prim.author("skel:blendShapes", "token[]", tokensValue(names.toSlice())).uniform = true
        prim.authorRelationship("skel:blendShapeTargets", paths.toSlice())
    }

    // Lists the joints of `skin` with their ancestors, parents first as UsdSkel requires, and maps
    // the joints of the skin to them in `jointOrder`.
    //
    // With its ancestors, a joint keeps the transform of its node, and an animated ancestor moves
    // it. The skeleton then needs no transform of its own.
    private mtd skeletonJoints(skin: u32)->Array!{SkeletonJoint} fail
    {
        let source = ref .scene.skins[skin]
        var needed: Array!{bool}
        needed.resize(.scene.nodes.count)
        needed.fill(false)
        for joint in source.joints where joint != Swag.U32.Max and .tree.reached[joint]
        {
            var ancestor = joint
            while ancestor != NoNode and not needed[ancestor]
            {
                needed[ancestor] = true
                ancestor         = .tree.parents[ancestor]
            }
        }

        // The names of joints are unique among siblings, like those of prims.
        var result:  #returntype
        let worlds = .scene.worldTransforms()
        var entries: Array!{u32}
        entries.resize(.scene.nodes.count)
        for index in .tree.order where needed[index]
        {
            let node   = ref .scene.nodes[index]
            let parent = .tree.parents[index]
            var parentPath: String
            if parent != NoNode
            {
                parentPath = result[entries[parent]].path
            }

            var joint: SkeletonJoint
            joint.node     = index
            joint.name     = node.name
            joint.path     = .jointPath(skin, parentPath, node.name)
            joint.rest     = node.localTransform()
            joint.bind     = worlds[index]
            entries[index] = cast(u32, result.count)
            result.add(joint)
        }

        .jointOrder.clear()
        var bound: Array!{bool}
        bound.resize(result.count)
        bound.fill(false)
        for index, position in source.joints
        {
            // A joint the scene lacks never moves. One listed twice, with two bind poses, takes a
            // still child of the first.
            let isKnown = index != Swag.U32.Max and .tree.reached[index]
            var entry   = isKnown ? entries[index] : 0_u32
            if not isKnown or bound[entry]
            {
                var extra: SkeletonJoint
                extra.path = .jointPath(skin, isKnown ? result[entry].path.toString() : "", "still")
                extra.rest.setIdentity()
                extra.bind.setIdentity()
                entry = cast(u32, result.count)
                result.add(extra)
                bound.add(false)
            }

            bound[entry] = true
            .jointOrder.add(entry)
            if source.inverseBindMatrices.isEmpty()
            {
                result[entry].bind.setIdentity()
                continue
            }

            let inverseBind = ref source.inverseBindMatrices[position]
            let determinant = inverseBind.determinant()
            if determinant == 0 or not Math.isFinite(determinant)
            {
                fail invalidError("USD cannot store skin %: the inverse bind matrix of joint % has no inverse", skin, position)
            }

            result[entry].bind = inverseBind.inverted()
        }

        return result
    }

    // Returns a path for the joint `name` under the joint at `parent`, unique in the skeleton of `skin`.
    private mtd jointPath(skin: u32, parent, name: string)->String
    {
        let result = .claimName(Format.toString("joints/%/%", skin, parent), name, "joint")
        return parent.count ? Format.toString("%/%", parent, result) : result
    }

    private mtd addSkeleton(skelRoot: u32, joints: [..] const SkeletonJoint)->u32
    {
        let result = .addPrim(skelRoot, "", "Skeleton", "Skeleton")
        var paths: Array!{String}
        var names: Array!{String}
        var binds: Array!{Matrix4x4}
        var rests: Array!{Matrix4x4}
        for ref joint in joints
        {
            paths.add(joint.path)
            names.add(joint.name)
            binds.add(joint.bind)
            rests.add(joint.rest)
        }

        let prim = ref .layer.prims[result]
        prim.author("joints", "token[]", tokensValue(paths.toSlice())).uniform                             = true
        prim.author("jointNames", "token[]", tokensValue(names.toSlice())).uniform                         = true
        prim.author("bindTransforms", "matrix4d[]", matricesValue(binds.toSlice(), isArray: true)).uniform = true
        prim.author("restTransforms", "matrix4d[]", matricesValue(rests.toSlice(), isArray: true)).uniform = true

        // Every mesh under the root inherits the binding.
        let owner = ref .layer.prims[skelRoot]
        owner.applySchema("SkelBindingAPI")
        owner.authorRelationship("skel:skeleton", [.layer.pathOf(result)])
        return result
    }

    // Writes the animation of a skeleton when the clip moves its joints or its meshes morph.
    //
    // Joints the clip leaves alone keep the rest transform of the skeleton. Each property has the
    // keyframes of its own channels, all joints at once.
    private mtd writeSkelAnimation(skelRoot, skeleton: u32, joints: [..] const SkeletonJoint, morphs: [..] const MorphPlacement)
    {
        var moved: Array!{SkeletonJoint}
        for ref joint in joints where joint.node != NoNode and .clip.moves(joint.node)
        {
            moved.add(joint)
        }

        if moved.isEmpty() and not morphs.count
        {
            return
        }

        let animation = .addPrim(skelRoot, "", "Animation", "SkelAnimation")
        let owner     = ref .layer.prims[skeleton]
        owner.applySchema("SkelBindingAPI")
        owner.authorRelationship("skel:animationSource", [.layer.pathOf(animation)])
        .writeMorphWeights(animation, morphs)

        // UsdSkel ignores an animation that lacks one of the three, so all are written.
        if not moved.isEmpty()
        {
            var paths: Array!{String}
            for ref joint in moved
            {
                paths.add(joint.path)
            }

            let prim = ref .layer.prims[animation]
            prim.author("joints", "token[]", tokensValue(paths.toSlice())).uniform = true
            .writeJointTracks(prim, moved.toSlice(), .Translation)
            .writeJointTracks(prim, moved.toSlice(), .Rotation)
            .writeJointTracks(prim, moved.toSlice(), .Scale)
        }
    }

    // Writes one property of the moving `joints`: its rest value, then its time samples.
    private mtd writeJointTracks(prim: *Prim, joints: [..] const SkeletonJoint, path: AnimationPath)
    {
        var times: Array!{f32}
        for ref joint in joints
        {
            if let sampler = .clip.sampler(joint.node, path)
            {
                .clip.addTimes(ref times, sampler)
            }
        }

        ClipTracks.order(ref times)

        // Without a time, the joints are at rest.
        func evaluate(writer: *const SceneWriter,
                      joints: [..] const SkeletonJoint,
                      path: AnimationPath,
                      time: maybe *const f32)->Value
        {
            var vectors:   Array!{Vector3}
            var rotations: Array!{Quaternion}
            let seconds = time ? deref time : 0_f32
            for ref joint in joints
            {
                let node    = ref writer.scene.nodes[joint.node]
                let sampler = time ? writer.clip.sampler(joint.node, path) : null
                if path == .Rotation
                {
                    rotations.add(sampler ? sampleRotation(sampler, seconds) : node.rotation.normalized())
                }
                else if sampler
                {
                    vectors.add(sampleVector(sampler, seconds))
                }
                else
                {
                    vectors.add(path == .Translation ? node.translation : node.scale)
                }
            }

            switch path
            {
            case .Rotation: return arrayValue!{Quaternion}(.Quatf, rotations.toSlice())
            case .Scale:    return halfVectorsValue(vectors.toSlice())
            default:        return arrayValue!{Vector3}(.Vec3f, vectors.toSlice())
            }
        }

        const Names     = ["translations", "rotations", "scales"]
        const TypeNames = ["float3[]", "quatf[]", "half3[]"]
        let kind     = cast(u32, path)
        let property = prim.author(Names[kind], TypeNames[kind], evaluate(me, joints, path, null))
        for ref time in times
        {
            property.samples.times.add(.clip.timeCode(deref time))
            property.samples.values.add(evaluate(me, joints, path, time))
        }
    }

    // Writes the weights of the morph targets of every mesh in `morphs`, one after the other.
    private mtd writeMorphWeights(animation: u32, morphs: [..] const MorphPlacement)
    {
        if not morphs.count
        {
            return
        }

        var names: Array!{String}
        var times: Array!{f32}
        for ref morph in morphs
        {
            for target in .targetCount(morph.node)
            {
                names.add(targetName(morph.names, target))
            }

            if let sampler = .clip.sampler(morph.node, .Weights)
            {
                .clip.addTimes(ref times, sampler)
            }
        }

        ClipTracks.order(ref times)

        func evaluate(writer: *const SceneWriter, morphs: [..] const MorphPlacement, time: maybe *const f32)->Value
        {
            var weights: Array!{f32}
            let seconds = time ? deref time : 0_f32
            for ref morph in morphs
            {
                let sampler = time ? writer.clip.sampler(morph.node, .Weights) : null
                let still   = writer.scene.morphWeights(morph.node)
                let count   = writer.targetCount(morph.node)
                if sampler
                {
                    let first = weights.count
                    weights.resize(first + count)
                    sampleValues(sampler, seconds, weights[first until first + count])
                }
                else if still.count
                {
                    weights.add(still)
                }
                else
                {
                    for count
                    {
                        weights.add(0)
                    }
                }
            }

            return arrayValue!{f32}(.Float, weights.toSlice())
        }

        let prim = ref .layer.prims[animation]
        prim.author("blendShapes", "token[]", tokensValue(names.toSlice())).uniform = true
        let property = prim.author("blendShapeWeights", "float[]", evaluate(me, morphs, null))
        for ref time in times
        {
            property.samples.times.add(.clip.timeCode(deref time))
            property.samples.values.add(evaluate(me, morphs, time))
        }
    }

    private mtd const targetCount(node: u32)->u64 => .scene.meshes[.scene.nodes[node].mesh].targetCount()
}

private func hasInverse(matrix: Matrix4x4)->bool
{
    let determinant = matrix.determinant()
    return determinant != 0 and Math.isFinite(determinant)
}

private func targetName(prefix: string, target: u64)->String => Format.toString("%target_%", prefix, target)
