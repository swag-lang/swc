#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math, Swag

// Deepest node hierarchy the exporter writes. Readers bound the nesting of prims, and the prims of
// meshes, skeletons and prototypes nest a few levels below their node.
private const MaxNodeDepth = 200_u32

// The nodes the roots reach, checked to form trees.
struct NodeTree
{
    order:   Array!{u32}      // Reached nodes, parents before children, siblings in order.
    parents: Array!{u32}      // Parent of each node of the scene, `NoNode` for a root or an unreached node.
    reached: Array!{bool}     // Whether a root reaches each node, hidden or not.
}

// Checks every index and count of `scene` that the exporter follows, so the rest of the exporter
// can trust them. A scene built by hand has passed no importer. Returns its hierarchy.
func checkScene(scene: Scene)->NodeTree fail
{
    try checkMaterials(scene)
    for ref mesh, index in scene.meshes
    {
        try checkMesh(scene, mesh, index)
    }

    for ref skin, index in scene.skins
    {
        if not skin.inverseBindMatrices.isEmpty() and skin.inverseBindMatrices.count != skin.joints.count
        {
            fail invalidError("USD cannot store skin %: it has % inverse bind matrices for % joints",
                              index,
                              skin.inverseBindMatrices.count,
                              skin.joints.count)
        }

        for joint in skin.joints where joint != Swag.U32.Max and joint >= scene.nodes.count
        {
            fail invalidError("USD cannot store skin %: it refers to missing node %", index, joint)
        }
    }

    let tree = try checkHierarchy(scene)
    for index in tree.order
    {
        try checkNode(scene, scene.nodes[index], index)
    }

    return tree
}

// Checks the channels and the keyframes of clip `index`.
func checkAnimation(scene: Scene, index: u32) fail
{
    let clip = ref scene.animations[index]
    for ref channel, channelIndex in clip.channels
    {
        var targets: u64
        switch channel.path.target()
        {
        case .Node:     targets = scene.nodes.count
        case .Material: targets = scene.materials.count
        case .Light:    targets = scene.lights.count
        case .Camera:   targets = scene.cameras.count
        case .Environment: targets = 1
        }

        if channel.target >= targets or channel.sampler >= clip.samplers.count
        {
            fail invalidError("USD cannot store animation %: channel % refers to a missing object or sampler", index, channelIndex)
        }

        if channel.path.isTextureTransform() and cast(u32, channel.slot) >= TextureSlotCount
        {
            fail invalidError("USD cannot store animation %: channel % refers to a missing texture slot", index, channelIndex)
        }

        if channel.path == .MaterialShaderParameter and channel.parameterIndex >= MaterialShaderParameterCount
        {
            fail invalidError("USD cannot store animation %: channel % refers to a missing shader parameter", index, channelIndex)
        }

        var components = cast(u64, channel.path.components())
        if channel.path == .Weights
        {
            let mesh = scene.nodes[channel.target].mesh
            components = mesh == NoMesh ? 0 : scene.meshes[mesh].targetCount()
        }

        let sampler = ref clip.samplers[channel.sampler]
        if sampler.components != components
        {
            fail invalidError("USD cannot store animation %: channel % has % components instead of %",
                              index,
                              channelIndex,
                              sampler.components,
                              components)
        }
    }

    for ref sampler, samplerIndex in clip.samplers
    {
        let valuesPerKey = cast(u64, sampler.components) * (sampler.interpolation == .CubicSpline ? 3 : 1)
        if sampler.times.isEmpty() or sampler.values.count != sampler.times.count * valuesPerKey
        {
            fail invalidError("USD cannot store animation %: sampler % has % values for % keyframes",
                              index,
                              samplerIndex,
                              sampler.values.count,
                              sampler.times.count)
        }

        for time, key in sampler.times
        {
            if not Math.isFinite(time) or (key and time <= sampler.times[key - 1])
            {
                fail invalidError("USD cannot store animation %: the times of sampler % do not increase", index, samplerIndex)
            }
        }
    }
}

private func checkMaterials(scene: Scene) fail
{
    for ref texture, index in scene.textures
    {
        if texture.image != NoImage and texture.image >= scene.images.count
        {
            fail invalidError("USD cannot store texture %: it refers to missing image %", index, texture.image)
        }

        if texture.sampler != NoSampler and texture.sampler >= scene.samplers.count
        {
            fail invalidError("USD cannot store texture %: it refers to missing sampler %", index, texture.sampler)
        }
    }

    for ref material, index in scene.materials
    {
        for ref reference in material.textures where reference.isPresent() and reference.texture >= scene.textures.count
        {
            fail invalidError("USD cannot store material %: it refers to missing texture %", index, reference.texture)
        }
    }
}

private func checkMesh(scene: Scene, mesh: Mesh, index: u64) fail
{
    let targetCount = mesh.targetCount()
    if not mesh.weights.isEmpty() and mesh.weights.count != targetCount
    {
        fail invalidError("USD cannot store mesh %: it has % default weights for % morph targets",
                          index,
                          mesh.weights.count,
                          targetCount)
    }

    for ref primitive, part in mesh.primitives
    {
        if not primitive.deferred.isEmpty()
        {
            fail unsupportedError("USD cannot store mesh %: the geometry of primitive % was left in its files; import it without `deferMeshBuffers`",
                                  index,
                                  part)
        }

        if primitive.targets.count != targetCount
        {
            fail invalidError("USD cannot store mesh %: its primitives have different numbers of morph targets", index)
        }

        if primitive.material != NoMaterial and primitive.material >= scene.materials.count
        {
            fail invalidError("USD cannot store mesh %: primitive % refers to missing material %",
                              index,
                              part,
                              primitive.material)
        }

        for ref mapping in primitive.variants
        {
            if mapping.variant >= scene.variants.count or
               (mapping.material != NoMaterial and mapping.material >= scene.materials.count)
            {
                fail invalidError("USD cannot store mesh %: primitive % gives variant % the material %, and one of them is missing",
                                  index,
                                  part,
                                  mapping.variant,
                                  mapping.material)
            }
        }

        try checkGeometry(primitive, index, part)
    }

    for ref marks, part in mesh.marks
    {
        try checkMarks(scene, marks, index, part)
    }
}

private func checkMarks(scene: Scene, marks: MarkSet, mesh, part: u64) fail
{
    if marks.positions.count > Swag.S32.Max or marks.indices.count > Swag.S32.Max
    {
        fail limitError("USD cannot store mesh %: mark set % has more elements than a 32-bit index names", mesh, part)
    }

    if marks.kind == .Lines and marks.indices.count % 2
    {
        fail invalidError("USD cannot store mesh %: mark set % has an incomplete line", mesh, part)
    }

    for vertex in marks.indices where vertex >= marks.positions.count
    {
        fail invalidError("USD cannot store mesh %: mark set % refers to missing vertex %", mesh, part, vertex)
    }

    if not marks.colors.isEmpty() and marks.colors.count != marks.positions.count
    {
        fail invalidError("USD cannot store mesh %: mark set % has an attribute without one value per vertex", mesh, part)
    }

    var materials: Array!{u32}
    materials.add(marks.material)
    for ref mapping in marks.variants
    {
        if mapping.variant >= scene.variants.count
        {
            fail invalidError("USD cannot store mesh %: mark set % refers to missing variant %", mesh, part, mapping.variant)
        }

        materials.add(mapping.material)
    }

    for material in materials where material != NoMaterial and material >= scene.materials.count
    {
        fail invalidError("USD cannot store mesh %: mark set % refers to missing material %", mesh, part, material)
    }
}

private func checkGeometry(primitive: Primitive, mesh, part: u64) fail
{
    func fits(count, vertexCount: u64)->bool => count == 0 or count == vertexCount

    let vertexCount = primitive.positions.count
    if vertexCount > Swag.S32.Max or primitive.indices.count > Swag.S32.Max
    {
        fail limitError("USD cannot store mesh %: primitive % has more elements than a 32-bit index names", mesh, part)
    }

    if primitive.indices.count % 3
    {
        fail invalidError("USD cannot store mesh %: primitive % has an incomplete triangle", mesh, part)
    }

    for vertex in primitive.indices where vertex >= vertexCount
    {
        fail invalidError("USD cannot store mesh %: primitive % refers to missing vertex %", mesh, part, vertex)
    }

    var consistent = fits(primitive.normals.count, vertexCount) and fits(primitive.colors.count, vertexCount)
    for ref set in primitive.texCoordSets
    {
        consistent = consistent and fits(set.count, vertexCount)
    }

    for ref target in primitive.targets
    {
        consistent = consistent and
                     fits(target.positions.count, vertexCount) and
                     fits(target.normals.count, vertexCount)
    }

    for ref influence in primitive.influences
    {
        consistent = consistent and
                     influence.joints.count == vertexCount * 4 and
                     influence.weights.count == vertexCount
    }

    if not consistent
    {
        fail invalidError("USD cannot store mesh %: primitive % has an attribute without one value per vertex", mesh, part)
    }
}

private func checkNode(scene: Scene, node: Node, index: u32) fail
{
    if (node.mesh != NoMesh and node.mesh >= scene.meshes.count) or
       (node.light != NoLight and node.light >= scene.lights.count) or
       (node.camera != NoCamera and node.camera >= scene.cameras.count) or
       (node.skin != NoSkin and node.skin >= scene.skins.count)
    {
        fail invalidError("USD cannot store node %: it refers to a missing mesh, light, camera or skin", index)
    }

    if node.mesh == NoMesh
    {
        return
    }

    let mesh = ref scene.meshes[node.mesh]
    if not node.weights.isEmpty() and node.weights.count != mesh.targetCount()
    {
        fail invalidError("USD cannot store node %: it has % weights for % morph targets",
                          index,
                          node.weights.count,
                          mesh.targetCount())
    }

    if node.skin != NoSkin and mesh.isSkinned()
    {
        try checkSkinnedNode(scene, node, index)
    }
}

private func checkSkinnedNode(scene: Scene, node: Node, index: u32) fail
{
    let jointCount = scene.skins[node.skin].joints.count
    for ref primitive in scene.meshes[node.mesh].primitives
    {
        if primitive.influences.isEmpty()
        {
            fail invalidError("USD cannot store node %: a primitive of its skinned mesh names no joints", index)
        }

        for ref influence in primitive.influences
        {
            for joint in influence.joints where joint >= jointCount
            {
                fail invalidError("USD cannot store node %: its mesh refers to missing joint % of skin %",
                                  index,
                                  joint,
                                  node.skin)
            }
        }
    }
}

// Walks the hierarchy from the roots. Each node is reached once, or it has two parents or a cycle.
private func checkHierarchy(scene: Scene)->NodeTree fail
{
    struct Visit
    {
        node:   u32
        parent: u32
        depth:  u32
    }

    var result: NodeTree
    result.parents.resize(scene.nodes.count)
    result.parents.fill(NoNode)
    result.reached.resize(scene.nodes.count)
    result.reached.fill(false)

    var pending: Array!{Visit}
    for root in scene.roots.reversed()
    {
        pending.add(Visit{root, NoNode, 0})
    }

    while not pending.isEmpty()
    {
        let visit = pending.popBack()
        if visit.node >= scene.nodes.count
        {
            fail invalidError("USD cannot store the scene: its hierarchy refers to missing node %", visit.node)
        }

        if result.reached[visit.node]
        {
            fail invalidError("USD cannot store the scene: its hierarchy reaches node % twice", visit.node)
        }

        if visit.depth >= MaxNodeDepth
        {
            fail limitError("USD cannot store the scene: its hierarchy is deeper than % nodes", MaxNodeDepth)
        }

        result.order.add(visit.node)
        result.parents[visit.node] = visit.parent
        result.reached[visit.node] = true
        for child in scene.nodes[visit.node].children.reversed()
        {
            pending.add(Visit{child, visit.node, visit.depth + 1})
        }
    }

    return result
}
