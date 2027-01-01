#global namespace Maya

using Core, Core.Math, Core.Errors

// Copies of joint hierarchies that the additional DAG paths of skinned meshes add to the scene.
private const MinJointCopies = 1024_u64 * 1024
private func maxJointCopies()->u64 => hostLimit(MinJointCopies, 128)

private const MinJointCopyBytes = 32_u64 * 1024 * 1024
private func maxJointCopyBytes()->u64 => hostLimit(MinJointCopyBytes, 1)

private struct JointCopies
{
    parents: Array!{u32}                      // Parent of each scene node before the copies.
    copies:  HashTable!{u32, Array!{u32}}     // Copies of each node, over all paths.
    count:   u64
    bytes:   u64
}

impl SkinStore
{
    // Maya skins the object space of a shape once, against the world matrix it had at bind time,
    // and every DAG path draws that result under its own transform. A scene skin follows its
    // joints in world space, so each additional path gets a skin over copies of the joints and
    // of their ancestors, moved from the bind placement to its own.
    mtd publishInstances(document: *Document, scene: *Scene, output: [..] const u32, options: ImportOptions, zUp: bool) fail
    {
        if document.dag.aliases.count == 0
        {
            return
        }

        var copies:      JointCopies
        var totalJoints: u64
        var up = Matrix4x4.createIdentity()
        if zUp
        {
            up = Quaternion.fromAxisAngle(Vector3.UnitX, -Math.ConstF32.Pi / 2).toMatrix4x4()
        }

        for skinned in .meshes
        {
            let aliases = document.dag.aliases.tryFind(skinned.node)
            if not aliases
            {
                continue
            }

            let original = output[skinned.node]
            if original == Missing or scene.nodes[original].skin == NoSkin
            {
                continue
            }

            let binding = ref .bindings[skinned.binding]
            let bind    = binding.bindShape.multiplied(up)
            if Math.abs(bind.determinant()) < 1e-12
            {
                scene.noteIgnored("Maya skin deformation on additional DAG paths of a singular bind matrix")
                continue
            }

            let toShape = bind.inverted()
            for path in aliases.value
            {
                try checkImportCancellation("Maya")
                let target = output[path]
                if target == Missing or scene.nodes[target].mesh == NoMesh
                {
                    continue
                }

                totalJoints += binding.joints.count + 1
                if totalJoints > maxSkinJoints()
                {
                    fail limitError("Maya skins exceed the limit of % joints over all meshes", maxSkinJoints())
                }

                try addPathSkin(scene, ref copies, scene.nodes[original].skin, target, toShape, binding, options)
            }
        }

        copyChannels(scene, ref copies)
    }
}

private func addPathSkin(scene: *Scene, state: *JointCopies, originalSkin, target: u32, toShape: Matrix4x4, binding: *const SkinBinding, options: ImportOptions) fail
{
    if state.parents.isEmpty()
    {
        state.parents.resize(scene.nodes.count)
        state.parents.fill(Missing)
        for ref node, index in scene.nodes
        {
            for child in node.children
            {
                state.parents[child] = cast(u32, index)
            }
        }
    }

    let root = try addCopy(scene, state, {hasMatrix: true, matrix: toShape}, target, options)
    var mapped: HashTable!{u32, u32}
    var skin = Skin{name: scene.skins[originalSkin].name}
    var chain: Array!{u32}
    for position in binding.joints.count
    {
        // The skin of the first path lists the scene nodes of the joints in the same order.
        let source = scene.skins[originalSkin].joints[position]
        chain.clear()
        var current = source
        while current != Missing and not mapped.contains(current)
        {
            chain.add(current)
            current = state.parents[current]
        }

        var parent = current == Missing ? root : mapped[current]
        for index in reversed(chain.count)
        {
            let node = ref scene.nodes[chain[index]]
            var copy = Node{name: node.name, translation: node.translation, rotation: node.rotation,
                            scale: node.scale, matrix: node.matrix, hasMatrix: node.hasMatrix}
            parent = try addCopy(scene, state, #move copy, parent, options)
            discard mapped.add(chain[index], parent)
            state.copies.findOrAdd(chain[index]).value.add(parent)
        }

        skin.joints.add(mapped[source])
        skin.inverseBindMatrices.add(binding.inverseBind[position])
    }

    if binding.needsOwn
    {
        skin.joints.add(target)
        skin.inverseBindMatrices.add(Matrix4x4.createIdentity())
    }

    scene.nodes[target].skin = cast(u32, scene.skins.count)
    scene.skins.add(#move skin)
}

private func addCopy(scene: *Scene, state: *JointCopies, node: Node, parent: u32, options: ImportOptions)->u32 fail
{
    state.count += 1
    state.bytes += node.name.count
    let maxNodes = Math.min(options.maxNodes, Swag.U32.Max)
    if state.count > maxJointCopies() or state.bytes > maxJointCopyBytes() or scene.nodes.count >= maxNodes
    {
        fail limitError("Maya skinned instances exceed the node limit of % joint copies", Math.min(maxNodes, maxJointCopies()))
    }

    let index = cast(u32, scene.nodes.count)
    scene.nodes.add(node)
    scene.nodes[parent].children.add(index)
    return index
}

// A copied node plays the same transform motion as its source.
private func copyChannels(scene: *Scene, state: *JointCopies)
{
    for ref clip in scene.animations
    {
        for index in clip.channels.count
        {
            let channel = clip.channels[index]
            if not channel.path.isTransform()
            {
                continue
            }

            if let targets = state.copies.tryFind(channel.target)
            {
                for target in targets.value
                {
                    var copy = channel
                    copy.target = target
                    clip.channels.add(copy)
                }
            }
        }
    }
}
