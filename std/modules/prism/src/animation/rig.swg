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
    source:    u32           // Index in the rig's `meshes` for an instance, in the scene's lights for a light.
    toggles:   bool          // Whether a clip shows or hides its node or an ancestor.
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
// placement of a mesh, and the light of every node that places one and that is shown or that a
// clip can show, so an animated light follows its node as a mesh does.
//
// A clip can also animate the visibility of nodes and the parameters of materials, lights and
// cameras. The rig then keeps the rest values of each of those properties once, so the pose of a
// rig that animates none of them costs nothing more.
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
    visible:      Array!{bool}           // Whether each node is visible at rest, whatever its ancestors are.
    shown:        Array!{bool}           // Whether the roots reach a node through visible nodes only, at rest.
    nodeWeights:  Array!{u32}            // First morph weight of each node in an instance's weights, or `Swag.U32.Max`.
    restWeights:  Array!{f32}            // Morph weights of the rest pose, per mesh node.
    clips:        Array!{Animation}
    durations:    Array!{f32}     // Length of each clip.
    meshes:       Array!{RigMesh}
    lights:       Array!{Light}       // Lights of the scene, without their names.
    environmentIntensity: f32 = 1     // Authored environment lighting at rest.
    cameras:      Array!{Camera}      // Cameras of the scene, without their names.
    items:        Array!{RigItem}     // What the nodes place: mesh placements, then lights.
    skins:        Array!{RigSkin}
    jointBoxes:   Array!{WorldBox}     // Joint-space box of the vertices each joint moves.
    targetBoxes:  Array!{Bounds}       // Box of the position offsets of each morph target.
    maxJoints:    u32

    // Properties that clips animate besides transforms and morph weights.
    tracks:            Array!{RigTrack}
    restValues:        Array!{f32}             // Numbers of every track in the scene.
    clipTracks:        Array!{Array!{u32}}     // Track of each channel of each clip, `Swag.U32.Max` for a transform or weights.
    materials:         Array!{RigMaterial}     // Materials with a track.
    clipMoves:         Array!{bool}            // Whether each clip moves nodes or morphs meshes.
    livelyItems:       Array!{u32}             // Items a clip that moves no node can change: those that toggle, and animated lights.
    animatesNodes:     bool                    // Whether a clip shows or hides nodes.
    animatesMaterials: bool
    animatesLights:    bool
    animatesCameras:   bool
    animatesEnvironment: bool
}

impl AnimationRig
{
    // Builds the rig of `scene`.
    func create(scene: *const Scene)->AnimationRig
    {
        var result: #returntype
        result.environmentIntensity = scene.environmentIntensity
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
            result.usesMatrix[index] = node.hasMatrix
            result.visible.add(node.visible)
        }

        for light in scene.lights
        {
            var copy: Light = light
            copy.name.clear()
            result.lights.add(#move copy)
        }

        for camera in scene.cameras
        {
            var copy: Camera = camera
            copy.name.clear()
            result.cameras.add(#move copy)
        }

        var known: HashTable!{u64, u32}

        // A node given as a matrix but animated by a clip takes its translation, rotation and
        // scale, as glTF forbids animating it otherwise.
        for clip in scene.animations
        {
            result.clips.add(clip)
            result.durations.add(clip.duration())
            for channel in clip.channels where channel.path.isTransform()
            {
                result.usesMatrix[channel.target] = false
            }

            result.addTracks(scene, clip, ref known)
        }

        // Parents before children, from the roots in order.
        var pending: Array!{u32}
        for root in scene.roots.reversed()
        {
            pending.add(root)
        }

        // A node toggles with its own visibility and with that of the nodes above it.
        var toggles: Array!{bool}
        toggles.resize(nodeCount)
        for track in result.tracks where track.path == .Visibility
        {
            toggles[track.target] = true
        }

        result.shown.resize(nodeCount)
        while not pending.isEmpty()
        {
            let index  = pending.popBack()
            let parent = result.parents[index]
            result.shown[index] = scene.nodes[index].visible and (parent == Swag.U32.Max or result.shown[parent])
            toggles[index]      = toggles[index] or (parent != Swag.U32.Max and toggles[parent])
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

        result.addCasters(scene)
        result.addLights(scene, toggles.toSlice())
        for ref item in result.items
        {
            item.toggles = toggles[item.node]
        }

        for item, index in result.items where item.toggles or (item.kind == .Light and result.animatesLights)
        {
            result.livelyItems.add(cast(u32, index))
        }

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
    // Records the properties that the channels of `clip` animate and that no clip before did.
    // `known` finds the track of a property, and the entry of a material, from one clip to the next.
    mtd addTracks(scene: *const Scene, clip: *const Animation, known: *HashTable!{u64, u32})
    {
        var channelTracks: Array!{u32}
        var moves = false
        for channel in clip.channels
        {
            if channel.path.isTransform() or channel.path == .Weights
            {
                moves = true
                channelTracks.add(Swag.U32.Max)
                continue
            }

            // A track names its material by its place among the animated ones.
            let kind   = channel.path.target()
            let slot   = channel.path.isTextureTransform() ? channel.slot : TextureSlot.BaseColor
            let object = (cast(u64, kind) << 56) | channel.target
            let member = channel.path == .MaterialShaderParameter ? cast(u64, channel.parameterIndex) : cast(u64, slot)
            let key    = object | (cast(u64, channel.path) << 40) | (member << 32)
            if let found = known.tryFind(key)
            {
                channelTracks.add(found.value)
                continue
            }

            channelTracks.add(cast(u32, .tracks.count))
            discard known.add(key, cast(u32, .tracks.count))
            var target = channel.target
            if kind == .Material
            {
                target = .materialEntry(scene, channel.target, known)
            }

            let components = channel.path.components()
            .tracks.add(RigTrack{target, channel.path, slot, cast(u32, .restValues.count), components, channel.parameterIndex})
            var numbers: [*] f32
            switch kind
            {
            case .Node:
                .animatesNodes = true
                .restValues.add(.visible[target] ? 1 : 0)
                continue

            case .Material:
                .animatesMaterials = true
                numbers = materialNumbers(ref .materials[target].rest, channel.path, slot, channel.parameterIndex)

            case .Light:
                .animatesLights = true
                numbers         = lightNumbers(ref .lights[target], channel.path)

            case .Camera:
                .animatesCameras = true
                numbers = cameraNumbers(ref .cameras[target], channel.path)

            case .Environment:
                .animatesEnvironment = true
                .restValues.add(.environmentIntensity)
                continue
            }

            for component in components
            {
                .restValues.add(numbers[component])
            }
        }

        .clipTracks.add(#move channelTracks)
        .clipMoves.add(moves)
    }

    // Returns the place of material `index` of `scene` among the animated ones, adding it at need.
    mtd materialEntry(scene: *const Scene, index: u32, known: *HashTable!{u64, u32})->u32
    {
        const EntryKey = 0xFF_u64 << 56
        if let found = known.tryFind(EntryKey | index)
        {
            return found.value
        }

        discard known.add(EntryKey | index, cast(u32, .materials.count))
        var rest: Material = scene.materials[index]
        rest.name.clear()
        .materials.add(RigMaterial{index: index, rest: rest})
        return cast(u32, .materials.count - 1)
    }

    // Records the meshes that cast another shadow when an animated material changes: those it covers
    // in part, or lets light through.
    mtd addCasters(scene: *const Scene)
    {
        var entries: HashTable!{u32, u32}
        for track in .tracks where shapesShadow(track.path)
        {
            let material = ref .materials[track.target]
            if material.rest.alphaMode != .Opaque or
               material.rest.transmission > 0 or
               material.rest.diffuseTransmission.factor > 0 or
               track.path == .Transmission or
               track.path == .DiffuseTransmission
            {
                discard entries.add(material.index, track.target)
            }
        }

        if entries.isEmpty()
        {
            return
        }

        for mesh, index in scene.meshes
        {
            for primitive in mesh.primitives
            {
                if let entry = entries.tryFind(primitive.material)
                {
                    let meshes = ref .materials[entry.value].meshes
                    if meshes.isEmpty() or meshes.back() != index
                    {
                        meshes.add(cast(u32, index))
                    }
                }
            }
        }
    }

    // Reports whether the light a surface stops or filters can depend on `path`.
    func shapesShadow(path: AnimationPath)->bool
    {
        switch path
        {
        case .BaseColor, .AlphaCutoff, .Metallic, .Roughness, .Dispersion:   return true
        case .Transmission, .DiffuseTransmission, .DiffuseTransmissionColor: return true
        case .Thickness, .AttenuationDistance, .AttenuationColor:            return true
        case .TextureOffset, .TextureRotation, .TextureScale:                return true
        default: return false
        }
    }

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
                    for influence in 4_u32 where weight[influence] > 0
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
    // them, or that a clip can show: a node that stays hidden places no light, and neither do the
    // nodes under it.
    mtd addLights(scene: *const Scene, toggles: [..] const bool)
    {
        for index in .order
        {
            let node = ref scene.nodes[index]
            if (.shown[index] or toggles[index]) and node.light < scene.lights.count
            {
                .items.add(RigItem{node: index, kind: .Light, source: node.light, offset: Matrix4x4.createIdentity()})
            }
        }
    }
}
