#global public

using Core, Core.Math

// A node of an [[Prism.AnimationRig]] that places a mesh.
internal struct RigMesh
{
    node:        u32        // Index of the node in the scene.
    mesh:        u32        // Index of the mesh in the scene.
    skin:        u32        // Index in the rig's skins, or `NoSkin` when the mesh is not skinned.
    weightFirst: u32        // First morph weight of the node in an instance's weights.
    weightCount: u32        // Morph targets of the mesh.
    boxFirst:    u32        // First joint box in `jointBoxes` for a skinned mesh with tight boxes.
    targetFirst: u32        // First target box in `targetBoxes`.
    bounds:      Bounds     // Rest box of the mesh, in its own space.
    rigidBounds: Bounds     // Rest box of the primitives that are not skinned.
    tightBoxes:  bool       // Whether `jointBoxes` bound its skinned vertices joint by joint.
    item:        u32        // Index of the placement in the rig's items.
}

// Something a node of an [[Prism.AnimationRig]] places in a render world, and that the pose moves:
// a placement of a mesh or a light.
internal struct RigItem
{
    node:      u32     // Index of the node in the scene.
    kind:      NodeItemKind
    source:    u32           // Index in the rig's `meshes` for an instance, in its `lights` for a light.
    placement: u32           // Index among the placements of the node, see [[Prism.Node.instances]].
    offset:    Matrix4x4     // Placement relative to the node, applied before the node's world transform.
}

// A joint hierarchy of an [[Prism.AnimationRig]].
internal struct RigSkin
{
    joints: Array!{u32}     // Scene nodes, `Swag.U32.Max` for an absent one.
    inverseBindMatrices: Array!{Matrix4x4}
}

// What every animated copy of a scene shares: its hierarchy, rest pose, clips and skins.
//
// A rig is built once from a [[Prism.Scene]] by [[Prism.AnimationRig.create]] and never changes;
// it keeps no pointer into the scene. Each [[Prism.AnimationInstance]] borrows a rig and owns only
// its pose, so a thousand characters made from one model share one rig. The clips of the rig
// are the scene's [[Prism.Scene.animations]], with the same indices.
//
// The pose moves everything the nodes place in a render world through one list of items: each
// placement of a mesh, and the light of every node shown that places one, so an animated light
// follows its node as a mesh does.
//
// Culling boxes of skinned meshes are bounded joint by joint: the rig stores, for every joint,
// the box of the vertices it moves in the joint's own space, so the box of a posed mesh is the
// union of those boxes carried by the joints. A mesh that is both skinned and morphed takes the
// looser box of its whole rest box, grown by its morph offsets, under every joint.
#[Swag.Opaque]
struct AnimationRig
{
    parents:      Array!{u32}            // Parent of each scene node, `Swag.U32.Max` for a root.
    order:        Array!{u32}            // Nodes the roots reach, parents before children.
    translations: Array!{Vector3}        // Rest translation of each node.
    rotations:    Array!{Quaternion}     // Rest rotation of each node.
    scales:       Array!{Vector3}        // Rest scale of each node.
    restMatrices: Array!{Matrix4x4}      // Local transform of nodes given as a matrix.
    usesMatrix:   Array!{bool}           // Whether a node keeps its matrix: given as one and never animated.
    visible:      Array!{bool}           // Whether each node shows itself at rest.
    shown:        Array!{bool}           // Whether the roots reach a node through visible nodes only, at rest.
    blinks:       Array!{bool}           // Whether a clip shows or hides a node, itself or an ancestor.
    showable:     Array!{bool}           // Whether a node is shown, or can be by a clip.
    hasBlinks:    bool                   // Whether any node blinks.
    nodeWeights:  Array!{u32}            // First morph weight of each node in an instance's weights, or `Swag.U32.Max`.
    restWeights:  Array!{f32}            // Morph weights of the rest pose, per mesh node.
    clips:        Array!{Animation}
    durations:    Array!{f32}     // Length of each clip.
    meshes:       Array!{RigMesh}
    lights:       Array!{Light}       // Lights the nodes place, in the order of their items.
    items:        Array!{RigItem}     // What the nodes place: mesh placements, then lights.
    skins:        Array!{RigSkin}
    jointBoxes:   Array!{WorldBox}     // Joint-space box of the vertices each joint moves.
    targetBoxes:  Array!{Bounds}       // Box of the position offsets of each morph target.
    maxJoints:    u32
}

impl AnimationRig
{
    // Builds the rig of `scene`.
    func create(scene: *const Scene)->AnimationRig
    {
        var result: #returntype
        let nodeCount = scene.nodes.count
        result.parents.resize(nodeCount)
        result.nodeWeights.resize(nodeCount)
        result.usesMatrix.resize(nodeCount)
        for index in nodeCount
        {
            result.parents[index]     = Swag.U32.Max
            result.nodeWeights[index] = Swag.U32.Max
        }

        for node, index in scene.nodes
        {
            for child in node.children
            {
                result.parents[child] = cast(u32, index)
            }

            result.translations.add(node.translation)
            result.rotations.add(node.rotation)
            result.scales.add(node.scale)
            result.restMatrices.add(node.matrix)
            result.visible.add(node.visible)
            result.usesMatrix[index] = node.hasMatrix
        }

        // A node given as a matrix but animated by a clip takes its translation, rotation and
        // scale, as glTF forbids animating it otherwise.
        result.blinks.resize(nodeCount)
        for clip in scene.animations
        {
            result.clips.add(clip)
            result.durations.add(clip.duration())
            for channel in clip.channels
            {
                switch channel.path
                {
                case .Translation, .Rotation, .Scale: result.usesMatrix[channel.node] = false
                case .Visibility: result.blinks[channel.node] = true
                case .Weights:    break
                }
            }
        }

        // Parents before children, from the roots in order.
        var pending: Array!{u32}
        for root in scene.roots.reversed()
        {
            pending.add(root)
        }

        result.shown.resize(nodeCount)
        result.showable.resize(nodeCount)
        while not pending.isEmpty()
        {
            let index    = pending.popBack()
            let parent   = result.parents[index]
            let isRoot   = parent == Swag.U32.Max
            let visible  = result.visible[index]
            let animated = result.blinks[index]
            result.shown[index]    = visible and (isRoot or result.shown[parent])
            result.showable[index] = (visible or animated) and (isRoot or result.showable[parent])
            result.blinks[index]   = animated or (not isRoot and result.blinks[parent])
            result.hasBlinks       = result.hasBlinks or animated
            result.order.add(index)
            for child in scene.nodes[index].children.reversed()
            {
                pending.add(child)
            }
        }

        for skin in scene.skins
        {
            result.skins.add(RigSkin{skin.joints, skin.inverseBindMatrices})
            result.maxJoints = Math.max(result.maxJoints, cast(u32, skin.joints.count))
        }

        for index in result.order where scene.nodes[index].mesh != NoMesh
        {
            result.addMesh(scene, index)
        }

        result.addLights(scene)
        return result
    }

    // Returns the number of clips.
    mtd const clipCount()->u64 => .clips.count

    // Returns the length of clip `clip` in seconds.
    mtd const duration(clip: u32)->f32 => .durations[clip]

    // Returns the name of clip `clip`.
    mtd const clipName(clip: u32)->string => .clips[clip].name
}

private impl AnimationRig
{
    // Records mesh node `index`, with the boxes that bound its deformation.
    mtd addMesh(scene: *const Scene, index: u32)
    {
        let node  = ref scene.nodes[index]
        let mesh  = ref scene.meshes[node.mesh]
        var entry = RigMesh{node: index, mesh: node.mesh, skin: NoSkin, bounds: mesh.bounds()}

        // Morph weights, the node's own or the mesh defaults.
        let targetCount = mesh.targetCount()
        if targetCount
        {
            entry.weightFirst   = cast(u32, .restWeights.count)
            entry.weightCount   = cast(u32, targetCount)
            .nodeWeights[index] = entry.weightFirst
            let weights = scene.morphWeights(index)
            .restWeights.resize(.restWeights.count + targetCount)
            for weight, position in weights
            {
                .restWeights[entry.weightFirst + position] = weight
            }

            entry.targetFirst = cast(u32, .targetBoxes.count)
            .targetBoxes.resize(.targetBoxes.count + targetCount)
            mesh.addMorphTargetBounds(.targetBoxes.toSlice()[entry.targetFirst until .targetBoxes.count])
        }

        if node.skin == NoSkin or not mesh.isSkinned()
        {
            .addPlacements(node, entry)
            return
        }

        entry.skin = node.skin
        for primitive in mesh.primitives where primitive.influences.isEmpty()
        {
            entry.rigidBounds.add(primitive.bounds())
        }

        if targetCount
        {
            .addPlacements(node, entry)
            return
        }

        // The box of the vertices each joint moves, in the joint's space.
        let skin = ref scene.skins[node.skin]
        entry.boxFirst   = cast(u32, .jointBoxes.count)
        entry.tightBoxes = true
        var boxes: Array!{Bounds}
        boxes.resize(skin.joints.count)
        for primitive in mesh.primitives
        {
            for set in primitive.influences
            {
                for position, vertex in primitive.positions
                {
                    let weights         = set.weights[vertex]
                    let weight: [4] f32 = [weights.x, weights.y, weights.z, weights.w]
                    for influence in 4 where weight[influence] > 0
                    {
                        let joint = set.joints[vertex * 4 + influence]
                        let local = skin.inverseBindMatrices[joint].transformPoint(position)
                        boxes[joint].add(local)
                    }
                }
            }
        }

        for box in boxes
        {
            .jointBoxes.add(WorldBox.from(box))
        }

        .addPlacements(node, entry)
    }

    // Records `entry` once per placement of `node`: every placement shares the pose of the node.
    mtd addPlacements(node: Node, entry: RigMesh)
    {
        for placement in node.placementCount()
        {
            var copy = entry
            copy.item = cast(u32, .items.count)
            .items.add(RigItem{node: entry.node,
                               kind: .Instance,
                               source: cast(u32, .meshes.count),
                               placement: cast(u32, placement),
                               offset: node.instances.isEmpty() ? Matrix4x4.createIdentity() : node.instances[placement].toMatrix4x4()})
            .meshes.add(copy)
        }
    }

    // Records the light of every node that places one and is shown, as a render world extracts
    // them: a hidden node places no light, and neither do the nodes under it, unless a clip can
    // show them.
    mtd addLights(scene: *const Scene)
    {
        for index in .order
        {
            let node = ref scene.nodes[index]
            if not .showable[index] or node.light >= scene.lights.count
            {
                continue
            }

            .items.add(RigItem{node: index, kind: .Light, source: cast(u32, .lights.count), offset: Matrix4x4.createIdentity()})
            .lights.add(scene.lights[node.light])
        }
    }
}
