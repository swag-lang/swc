#global namespace Maya

using Core, Core.Math, Core.Errors

private const JointLimit = Swag.U16.Max

// Every skinned mesh gives the scene a skin listing its joints, so meshes times joints is bounded.
const MinSkinJoints = 1024_u64 * 1024
func maxSkinJoints()->u64 => hostLimit(MinSkinJoints, 128)

// Each cluster indexes the points of its source, so clusters that share one source multiply them.
private const MinSkinPoints = 16_u64 * 1024 * 1024
private func maxSkinPoints()->u64 => hostLimit(MinSkinPoints, 32)

// One skin cluster resolved to the source vertices of its undeformed shape and to DAG joint
// nodes. Every visible mesh that draws the source through the cluster shares it.
struct SkinBinding
{
    name:        string = ""
    source:      u32
    joints:      Array!{u32}
    inverseBind: Array!{Matrix4x4}
    pointIds:    HashTable!{u32, u32}
    weights:     JointInfluences
    ownJoint:    u32     // Slot after `joints`, which stands for the mesh itself when `needsOwn`.
    needsOwn:    bool
    bindShape:   Matrix4x4     // World matrix of the shape at bind time, in meters.
}

private struct SkinnedMesh
{
    node, binding: u32
}

struct SkinStore
{
    items: Array!{SkinSource}

    private
    {
        names:         HashTable!{string, u32}
        meshBindings:  HashTable!{u32, u32}
        meshes:        Array!{SkinnedMesh}
        bindings:      Array!{SkinBinding}
        meshMorphs:    HashTable!{u32, u32}
        morphs:        Array!{MorphBinding}
        missingBlend:  bool
        missingTarget: bool
        drivenWeights: bool
        notes:         Array!{String}     // Deformers left out, each naming its mesh.
        missingInput:  bool
        missingJoint:  bool
        linearized:    bool
        skippedTweaks: bool
    }
}

impl SkinStore
{
    mtd add(kind: SkinKind, name: string)->u32 fail
    {
        let shortName = withoutRootNamespace(name)
        if not shortName.count or .names.contains(shortName)
        {
            fail invalidError("Maya skin history node has an empty or duplicate name '%'", name)
        }

        if .items.count >= Missing
        {
            fail limitError("Maya file exceeds the limit of % skin history nodes", Missing)
        }

        let index = cast(u32, .items.count)
        discard .names.add(shortName, index)
        .items.add({kind: kind, name: shortName, geometryBind: Matrix4x4.createIdentity()})
        return index
    }

    mtd const find(name: string)->u32 => .names.getOrDefault(withoutRootNamespace(name), Missing)

    mtd readAscii(index: u32, name: string, reader: *Reader) fail
    {
        try .items[index].readAscii(name, reader)
    }

    mtd readBinary(index: u32, chunk: BinaryChunk) fail
    {
        try .items[index].readBinary(chunk)
    }

    mtd const binding(node: u32)->maybe *const SkinBinding
        where result from me
    {
        let index = .meshBindings.getOrDefault(node, Missing)
        return index == Missing ? null : ref .bindings[index]
    }

    mtd const morph(node: u32)->maybe *const MorphBinding
        where result from me
    {
        let index = .meshMorphs.getOrDefault(node, Missing)
        return index == Missing ? null : ref .morphs[index]
    }

    mtd const includeJoints(included: [..] bool)
    {
        for ref binding in .bindings
        {
            for joint in binding.joints
            {
                included[joint] = true
            }
        }

        for skinned in .meshes where .bindings[skinned.binding].needsOwn
        {
            included[skinned.node] = true
        }
    }

    mtd const publish(scene: *Scene, output: [..] const u32) fail
    {
        if .missingBlend
        {
            scene.noteIgnored("Maya blend shape input geometry")
        }

        if .missingTarget
        {
            scene.noteIgnored("Maya blend shape targets without stored points")
        }

        if .drivenWeights
        {
            scene.noteIgnored("Maya driven blend shape weights")
        }

        for note in .notes
        {
            scene.noteIgnored(note.toString())
        }

        if .missingInput
        {
            scene.noteIgnored("Maya skin cluster input geometry")
        }

        if .missingJoint
        {
            scene.noteIgnored("Maya unresolved skin influences")
        }

        if .linearized
        {
            scene.noteIgnored("Maya dual-quaternion skinning")
        }

        if .skippedTweaks
        {
            scene.noteIgnored("Maya skin history tweaks")
        }

        for skinned in .meshes
        {
            try checkImportCancellation("Maya")
            let mesh = output[skinned.node]
            if mesh == Missing or scene.nodes[mesh].mesh == NoMesh
            {
                continue
            }

            let binding = ref .bindings[skinned.binding]
            var skin    = Skin{name: binding.name, inverseBindMatrices: binding.inverseBind}
            for joint in binding.joints
            {
                let index = output[joint]
                if index == Missing
                {
                    fail invalidError("Maya skin '%' is missing an output joint node", binding.name)
                }

                skin.joints.add(index)
            }

            if binding.needsOwn
            {
                skin.joints.add(mesh)
                skin.inverseBindMatrices.add(Matrix4x4.createIdentity())
            }

            scene.nodes[mesh].skin = cast(u32, scene.skins.count)
            scene.skins.add(#move skin)
        }
    }
}

private func withoutRootNamespace(name: string)->string
    => name.count and name[0] == ':' ? name[1 until] : name

// Restores undeformed geometry through saved skinCluster, blendShape, groupParts and tweak links,
// before the visible mesh is triangulated and receives material, morph and skin assignments.
impl Document
{
    mtd prepareSkins(options: ImportOptions) fail
    {
        var hasDeformer = false
        for ref item in .skinStore.items where item.kind == .Cluster or item.kind == .Blend
        {
            hasDeformer = true
            break
        }

        if not hasDeformer
        {
            return
        }

        let graph = try SkinGraph.read(me)
        var clusters: HashTable!{u32, u32}       // Skin cluster, its binding or `Missing`.
        var morphKeys: HashTable!{u64, u32}      // Source and blend shapes, their morph binding or `Missing`.
        var skinJoints, skinPoints, offsetCount: u64
        for ref node, index in .nodes where node.shape != Missing
        {
            if index % 4096 == 0
            {
                try checkImportCancellation("Maya")
            }

            let target = ref .shapes[node.shape]
            if target.intermediate
            {
                continue
            }

            let mesh = cast(u32, index)
            let path = graph.skinPath(me, mesh)
            for name in path.unsupported
            {
                .skinStore.notes.add(Format.toString("Maya unsupported deformer % on mesh %", name, node.name))
            }

            var blends: Array!{BlendStage}
            for stage in path.blends
            {
                if stage.downstream
                {
                    let name = .skinStore.items[stage.node].name
                    .skinStore.notes.add(Format.toString("Maya blend shape % after the skin cluster on mesh %", name, node.name))
                }
                else
                {
                    blends.insertAt(0, stage)
                }
            }

            if path.stacked
            {
                .skinStore.notes.add(Format.toString("Maya stacked skin clusters on mesh %", node.name))
                continue
            }

            if path.cluster == Missing and path.blends.isEmpty()
            {
                continue
            }

            let originalIndex = path.source == Missing or path.source == mesh
                ? Missing : try .originalShape(graph, path.source, options)
            if originalIndex == Missing
            {
                if path.cluster != Missing
                {
                    .skinStore.missingInput = true
                }
                else
                {
                    .skinStore.missingBlend = true
                }

                continue
            }

            let original = ref .shapes[originalIndex]
            .skinStore.skippedTweaks = .skinStore.skippedTweaks or path.hasTweaks or not target.offsets.isEmpty()
            target.source = originalIndex

            if not blends.isEmpty()
            {
                var key = cast(u64, originalIndex)
                for stage in blends
                {
                    let words = [stage.node, stage.geometry]
                    key = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref words), #sizeof(words)), key)
                }

                var morphIndex: u32
                if let known = morphKeys.tryFind(key)
                {
                    morphIndex = known.value
                }
                else
                {
                    var binding = try buildMorph(me, blends.toSlice(), graph.blendLinks.toSlice(), original,
                                                 ref offsetCount, ref .skinStore.missingTarget)
                    for ref channel in binding.channels where channel.driver.node.count
                    {
                        let driver = .animationStore.find(channel.driver.node)
                        .skinStore.drivenWeights = .skinStore.drivenWeights or driver == Missing
                    }

                    morphIndex = Missing
                    if not binding.channels.isEmpty()
                    {
                        morphIndex = cast(u32, .skinStore.morphs.count)
                        .skinStore.morphs.add(#move binding)
                    }

                    discard morphKeys.add(key, morphIndex)
                }

                if morphIndex != Missing
                {
                    discard .skinStore.meshMorphs.add(mesh, morphIndex)
                }
            }

            if path.cluster == Missing
            {
                continue
            }

            let matrixInputs = graph.joints.tryFind(path.cluster)
            if not matrixInputs
            {
                .skinStore.missingJoint = true
                continue
            }

            var bindingIndex: u32
            if let known = clusters.tryFind(path.cluster)
            {
                bindingIndex = known.value
            }
            else
            {
                skinPoints += original.positions.count
                if skinPoints > maxSkinPoints()
                {
                    fail limitError("Maya skin clusters exceed the limit of % source points", maxSkinPoints())
                }

                let source       = ref .skinStore.items[path.cluster]
                var missingJoint = false
                var binding      = try bindSkin(source, ref matrixInputs.value, original, .meters, ref missingJoint)
                .skinStore.missingJoint = .skinStore.missingJoint or missingJoint
                bindingIndex = Missing
                if not binding.joints.isEmpty()
                {
                    .skinStore.linearized = .skinStore.linearized or source.method != 0
                    binding.source        = originalIndex
                    bindingIndex          = cast(u32, .skinStore.bindings.count)
                    .skinStore.bindings.add(#move binding)
                }

                discard clusters.add(path.cluster, bindingIndex)
            }

            if bindingIndex == Missing
            {
                continue
            }

            // A cluster holds one list of weights by vertex, so it deforms one source geometry.
            let binding = ref .skinStore.bindings[bindingIndex]
            if binding.source != originalIndex
            {
                .skinStore.missingInput = true
                continue
            }

            skinJoints += binding.joints.count + (binding.needsOwn ? 1 : 0)
            if skinJoints > maxSkinJoints()
            {
                fail limitError("Maya skins exceed the limit of % joints over all meshes", maxSkinJoints())
            }

            discard .skinStore.meshBindings.add(mesh, bindingIndex)
            .skinStore.meshes.add({mesh, bindingIndex})
        }
    }

    // The shape holding the undeformed geometry of the DAG mesh `source`, or `Missing` without one.
    private mtd originalShape(graph: SkinGraph, source: u32, options: ImportOptions)->u32 fail
    {
        var originalIndex = .nodes[source].shape
        if .shapes[originalIndex].source != Missing
        {
            originalIndex = .shapes[originalIndex].source
        }

        let original = ref .shapes[originalIndex]
        if not original.faceCount and original.binaryMesh.count
        {
            try readBinaryMesh(original.binaryMesh, original)
        }

        if not original.faceCount
        {
            let input     = graph.meshInputs.getOrDefault(source, {})
            let generator = .generators.find(input.node)
            if generator != Missing and (input.attribute == "out" or input.attribute == "output")
            {
                let item = ref .generators.items[generator]
                if item.usesCanonicalVertices()
                {
                    try .generators.fill(generator, original, .meters, options)
                }
            }
        }

        return not original.faceCount or original.positions.isEmpty() ? Missing : originalIndex
    }
}

private struct LogicalJoint
{
    slot, node: u32
}

private func bindSkin(source: *const SkinSource, inputs: *const HashTable!{u32, u32}, shape: *const Shape, meters: f32, missingJoint: *bool)->SkinBinding fail
{
    var result = SkinBinding{name: source.name, bindShape: try toSceneBind(source.geometryBind, meters)}
    var joints: Array!{LogicalJoint}
    for slot, node in deref inputs
    {
        if node == Missing
        {
            deref missingJoint = true
            continue
        }

        joints.add({slot, node})
    }

    if joints.isEmpty()
    {
        return result
    }

    if joints.count > JointLimit
    {
        fail limitError("Maya skin '%' exceeds the limit of % joint slots", source.name, JointLimit)
    }

    joints.sort(func(a, b: LogicalJoint)->s32 => a.slot <=> b.slot)
    var slots: HashTable!{u32, u32}
    for joint, index in joints
    {
        discard slots.add(joint.slot, cast(u32, index))
        result.joints.add(joint.node)
        let inverse = source.inverseBind.getOrDefault(joint.slot, Matrix4x4.createIdentity())
        result.inverseBind.add(try toSceneBind(source.geometryBind.multiplied(inverse), meters))
    }

    for point, _ in shape.positions
    {
        discard result.pointIds.add(point, cast(u32, result.pointIds.count))
    }

    let pointCount = result.pointIds.count
    var sums: Array!{f64}
    sums.resize(pointCount)
    var weights: Array!{JointInfluence}
    for key, weight in source.weights where weight > 0
    {
        let vertex = cast(u32, key >> 32)
        let slot   = cast(u32, key & Swag.U32.Max)
        let point  = result.pointIds.getOrDefault(vertex, Missing)
        if point == Missing
        {
            continue
        }

        let joint = slots.getOrDefault(slot, Missing)
        if joint == Missing
        {
            deref missingJoint = true
            continue
        }

        sums[point] += cast(f64, weight)
        if source.envelope > 0
        {
            weights.add({point, joint, weight})
        }
    }

    for ref weight in weights
    {
        weight.weight = cast(f32, cast(f64, weight.weight) / sums[weight.point]) * source.envelope
    }

    let ownJoint = cast(u32, result.joints.count)
    var needsOwn = false
    for sum, point in sums
    {
        if sum == 0
        {
            needsOwn = true
        }
        else if source.envelope < 1
        {
            needsOwn = true
            weights.add({cast(u32, point), ownJoint, 1 - source.envelope})
        }
    }

    result.needsOwn = needsOwn
    result.ownJoint = ownJoint
    result.weights  = JointInfluences.create(ref weights, pointCount)
    return result
}

private func toSceneBind(matrix: Matrix4x4, meters: f32)->Matrix4x4 fail
{
    var result = matrix
    for axis in 3
    {
        result.m[3, axis] *= meters
    }

    for row in 4
    {
        for column in 4 where not Math.isFinite(result.m[row, column])
        {
            fail InvalidFormatError{"Maya skin bind matrix exceeds the finite matrix range"}
        }
    }

    return result
}
