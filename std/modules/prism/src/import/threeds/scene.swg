#global namespace ThreeDs

using Core, Core.Math, Usd

private const FramesPerSecond = 30_f64

// Numbers in the keyframes of a scene.
private const MinBakedValues = 64_u64 * 1024 * 1024
private func maxBakedValues()->u64 => hostLimit(MinBakedValues, 4)

// Nodes nested deeper than this are refused.
private const MaxHierarchyDepth = 1024_u32

private const DummyObject = "$$$DUMMY"

// The mesh of an object, for the nodes that place it from the same point.
private struct BuiltMesh
{
    object: u32     // Index in `Document.meshes`.
    pivot:  Vector3
    mesh:   u32
}

// Builds a scene from what a file holds.
struct SceneBuilder
{
    document:  *const Document
    options:   ImportOptions
    scene:     *Scene
    budget:    *Budget
    materials: MaterialLibrary

    private
    {
        root:     u32
        nodeOf:   Array!{u32}                    // Scene node of each keyframer node, or `NoIndex`.
        parentOf: Array!{u32}                    // Index in `Document.nodes` of the parent of each one, or `NoIndex`.
        turnsOf:  Array!{Array!{Quaternion}}     // Rotation at each key of each one.
        isParent: Array!{bool}                   // Whether another node hangs from each one.
        targetOf: Array!{u32}                    // Index of the node that a camera or a light looks at, or `NoIndex`.
        objects:  HashTable!{string, u32}        // Mesh of each name.
        built:    HashTable!{u32, Array!{BuiltMesh}}
        placed:   HashTable!{string, bool}     // Names of the objects that a node shows.
        clip:     Animation
        baked:    u64
    }
}

impl SceneBuilder
{
    mtd run() fail
    {
        // The files have Z up, and no unit.
        .root = try .addNode({rotation: Quaternion.fromAxisAngle(Vector3.UnitX, -Math.ConstF32.Pi / 2)}, NoIndex)
        for ref mesh, index in .document.meshes where not .objects.contains(mesh.name.toString())
        {
            .objects.add(mesh.name.toString(), cast(u32, index))
        }

        try .linkNodes()
        try .addNodes()
        try .addOthers()
        for name in .document.ignored
        {
            .scene.noteIgnored(name.toString())
        }

        if not .clip.channels.isEmpty()
        {
            .scene.animations.add(#move .clip)
        }
    }

    private mtd addNode(node: #move Node, parent: u32)->u32 fail
    {
        if .scene.nodes.count >= .options.maxNodes
        {
            fail limitError("3DS scene exceeds the limit of % nodes", .options.maxNodes)
        }

        let index = cast(u32, .scene.nodes.count)
        .scene.nodes.add(#move node)
        if parent == NoIndex
        {
            .scene.roots.add(index)
        }
        else
        {
            .scene.nodes[parent].children.add(index)
        }

        return index
    }

    // Finds the parent of every node, and the target of each camera and light, which has its name.
    private mtd linkNodes() fail
    {
        var known:   HashTable!{u32, u32}
        var targets: [2] HashTable!{string, u32}
        for ref node, index in .document.nodes
        {
            if not known.contains(node.id)
            {
                known.add(node.id, cast(u32, index))
            }

            if node.kind == .CameraTarget or node.kind == .LightTarget
            {
                let table = ref targets[node.kind == .CameraTarget ? 0 : 1]
                if not table.contains(node.name.toString())
                {
                    table.add(node.name.toString(), cast(u32, index))
                }
            }
        }

        for ref node, index in .document.nodes
        {
            var parent = NoIndex
            if let entry = known.tryFind(node.parent)
            {
                parent = entry.value == index ? NoIndex : entry.value
            }

            .parentOf.add(parent)
            .turnsOf.add(node.rotation.turns())
            var target = NoIndex
            if node.kind == .Camera or node.kind == .Light
            {
                if let entry = targets[node.kind == .Camera ? 0 : 1].tryFind(node.name.toString())
                {
                    target = entry.value
                }
            }

            .targetOf.add(target)
        }

        .isParent.resize(.document.nodes.count)
        for parent in .parentOf where parent != NoIndex
        {
            .isParent[parent] = true
        }

        // A node that never reaches a root is in a cycle.
        for index in .document.nodes.count
        {
            var ancestor = .parentOf[index]
            var depth    = 0_u32
            while ancestor != NoIndex
            {
                depth    += 1
                ancestor = .parentOf[ancestor]
                if depth > MaxHierarchyDepth
                {
                    fail invalidError("3DS nodes form a cycle, or are nested deeper than the limit of %", MaxHierarchyDepth)
                }
            }
        }
    }

    // Adds the nodes of the keyframer, parents first.
    private mtd addNodes() fail
    {
        let count = .document.nodes.count
        .nodeOf.resize(count)
        .nodeOf.fill(NoIndex)
        var pending: Array!{u32}
        for index in count
        {
            // List the ancestors that are not in the scene yet.
            var current = cast(u32, index)
            pending.clear()
            while current != NoIndex and .nodeOf[current] == NoIndex
            {
                pending.add(current)
                current = .parentOf[current]
            }

            while not pending.isEmpty()
            {
                try .addEntry(pending.popBack())
            }
        }

        for index in count
        {
            try checkImportCancellation("3DS")
            try .fillEntry(cast(u32, index))
        }
    }

    private mtd addEntry(index: u32) fail
    {
        let entry  = ref .document.nodes[index]
        let parent = .parentOf[index] == NoIndex ? .root : .nodeOf[.parentOf[index]]
        switch entry.kind
        {
        case .Camera:
            for ref camera in .document.cameras where camera.name == entry.name
            {
                .nodeOf[index] = try .addCamera(camera, index)
                .note(entry.name.toString())
                return
            }

        case .Light:
            for ref light in .document.lights where light.name == entry.name
            {
                .nodeOf[index] = try .addLight(light, index)
                .note(entry.name.toString())
                return
            }

        // What the cameras and lights look at is in their rotation.
        case .CameraTarget, .LightTarget:
            if not .isParent[index]
            {
                return
            }

        default:
            break
        }

        // The scene rests on the pose of the frame where the animation starts.
        let start = cast(f64, .document.start)
        var node: Node
        node.name = entry.name == DummyObject and not entry.instance.isEmpty() ? entry.instance : entry.name
        let turns = ref .turnsOf[index]
        node.translation = entry.position.valueAt(start, {})
        if entry.kind == .Object
        {
            node.rotation = entry.rotation.rotationAt(start, turns)
            node.scale    = entry.scale.valueAt(start, {1, 1, 1})
        }

        .nodeOf[index] = try .addNode(#move node, parent)
        if entry.kind != .Object
        {
            return
        }

        var isShown = true
        for key in entry.hide.keys where key.frame <= .document.start
        {
            isShown = not isShown
        }

        .scene.nodes[.nodeOf[index]].visible = isShown
        try .bakeTrack(.nodeOf[index], .Translation, 3, ref entry.position, func|entry|(frame)->[4] f32
        {
            let value = entry.position.valueAt(frame, {})
            return [value.x, value.y, value.z, 0]
        })
        try .bakeTrack(.nodeOf[index], .Rotation, 4, ref entry.rotation, func|entry, turns|(frame)->[4] f32
        {
            let value = entry.rotation.rotationAt(frame, turns)
            return [value.x, value.y, value.z, value.w]
        })
        try .bakeTrack(.nodeOf[index], .Scale, 3, ref entry.scale, func|entry|(frame)->[4] f32
        {
            let value = entry.scale.valueAt(frame, {1, 1, 1})
            return [value.x, value.y, value.z, 0]
        })
        try .bakeHide(.nodeOf[index], ref entry.hide)
    }

    // Each key of the track shows or hides the node in turn.
    private mtd bakeHide(node: u32, track: *const Track) fail
    {
        var sampler = AnimationSampler{components: 1, interpolation: .Step}
        var isShown = true
        for key in track.keys
        {
            isShown = not isShown
            let time = .secondsOf(key.frame)
            if not sampler.times.isEmpty() and time <= sampler.times.back()
            {
                deref sampler.values.backPtr() = isShown ? 1 : 0
                continue
            }

            // The node shows until the first key.
            if sampler.times.isEmpty() and time > 0
            {
                sampler.times.add(0)
                sampler.values.add(1)
            }

            sampler.times.add(time)
            sampler.values.add(isShown ? 1 : 0)
        }

        if sampler.times.count > 1
        {
            .addChannel(node, .Visibility, #move sampler)
        }
    }

    private mtd addChannel(target: u32, path: AnimationPath, sampler: #move AnimationSampler)
    {
        .clip.channels.add({target: target, path: path, sampler: cast(u32, .clip.samplers.count)})
        .clip.samplers.add(#move sampler)
    }

    private mtd const secondsOf(frame: f64)->f32 => cast(f32, Math.max(frame - .document.start, 0) / FramesPerSecond)

    // Adds a channel for what one track holds, see `bake`.
    private mtd bakeTrack(target: u32, path: AnimationPath, width: u64, track: *const Track, sample: func||(f64)->[4] f32) fail
    {
        var tracks: Array!{*const Track}
        tracks.add(track)
        try .bake(target, path, width, tracks.toSlice(), sample)
    }

    // Adds a channel with the values that `sample` gives wherever one of `tracks` has something to
    // follow, when they change.
    private mtd bake(target: u32,
                     path: AnimationPath,
                     width: u64,
                     tracks: [..] *const Track,
                     sample: func||(f64)->[4] f32) fail
    {
        var frames: Array!{f64}
        for track in tracks
        {
            track.listFrames(ref frames, cast(f64, .document.start), cast(f64, .document.end))
        }

        if frames.isEmpty()
        {
            return
        }

        .baked += frames.count * width
        if .baked > maxBakedValues()
        {
            fail limitError("3DS animation exceeds the limit of % baked values", maxBakedValues())
        }

        frames.sort()
        var sampler  = AnimationSampler{components: cast(u32, width)}
        var isMoving = false
        for frame in frames
        {
            let time = .secondsOf(frame)
            if not sampler.times.isEmpty() and time <= sampler.times.back()
            {
                continue
            }

            var values = sample(frame)
            let count  = sampler.values.count
            if path == .Rotation and count
            {
                // Keep the shortest way from one rotation to the next.
                var cosine: f32
                for slot in 4_u32
                {
                    cosine += values[slot] * sampler.values[count - 4 + slot]
                }

                for ref value in values where cosine < 0
                {
                    deref value = -(deref value)
                }
            }

            for slot in width
            {
                isMoving = isMoving or (count and values[slot] != sampler.values[count - width + slot])
                sampler.values.add(values[slot])
            }

            sampler.times.add(time)
        }

        if isMoving
        {
            .addChannel(target, path, #move sampler)
        }
    }

    // Gives a node the mesh of its object.
    private mtd fillEntry(index: u32) fail
    {
        let entry = ref .document.nodes[index]
        let name  = entry.name.toString()
        if entry.kind != .Object
        {
            return
        }

        if let object = .objects.tryFind(name)
        {
            let node = .nodeOf[index]
            .scene.nodes[node].mesh = try .meshOf(object.value, entry.pivot, isPlaced: true)
            if .document.meshes[object.value].isHidden
            {
                .scene.nodes[node].visible = false
            }

            .note(name)
        }
    }

    private mtd note(name: string)
    {
        if not .placed.contains(name)
        {
            .placed.add(name, true)
        }
    }

    // Adds the objects that no node of the keyframer places, where the file has them.
    private mtd addOthers() fail
    {
        // The keyframer places one object of each name.
        for ref mesh, index in .document.meshes where .placed.contains(mesh.name.toString())
        {
            if .objects[mesh.name.toString()] != index
            {
                .scene.noteIgnored(Format.toString("3DS object '%' that shares its name with another", mesh.name))
            }
        }

        for ref mesh, index in .document.meshes where not .placed.contains(mesh.name.toString())
        {
            try checkImportCancellation("3DS")
            let node = try .addNode({name: mesh.name, visible: not mesh.isHidden}, .root)
            .scene.nodes[node].mesh = try .meshOf(cast(u32, index), {}, isPlaced: false)
        }

        for ref camera in .document.cameras where not .placed.contains(camera.name.toString())
        {
            discard try .addCamera(camera, NoIndex)
        }

        for ref light in .document.lights where not .placed.contains(light.name.toString())
        {
            discard try .addLight(light, NoIndex)
        }
    }

    // Returns the scene mesh of object `index`, or `NoMesh` when it has no face. `isPlaced` tells that
    // a node moves it around `pivot`, which the vertices then start from.
    private mtd meshOf(index: u32, pivot: Vector3, isPlaced: bool)->u32 fail
    {
        if not .built.contains(index)
        {
            .built.add(index, {})
        }

        for known in .built[index] where known.pivot == pivot
        {
            return known.mesh
        }

        let object = ref .document.meshes[index]
        var toNode = Matrix4x4.createIdentity()
        if isPlaced and object.hasAxes
        {
            // The vertices are where the object was when it was saved. The axes of a mirrored one turn the
            // other way, and its node does not mirror it back.
            var axes: Affine
            for row in 4
            {
                for column in 3
                {
                    axes.m[row, column] = object.axes.m[row, column]
                }
            }

            toNode = axes.inverted().toMatrix4x4()
            if axes.determinant() < 0
            {
                toNode = toNode.multiplied(Matrix4x4.createScale({-1, 1, 1}))
            }
        }

        if isPlaced
        {
            toNode = toNode.multiplied(Matrix4x4.createTranslation(-pivot))
        }

        let builder = MeshBuilder{mesh: object, options: .options, budget: .budget}
        var mesh    = Mesh{name: object.name}
        mesh.primitives = try builder.build(toNode)
        var result = NoMesh
        if mesh.primitives.isEmpty()
        {
            .scene.noteIgnored(Format.toString("3DS mesh '%' without a face that has an area", object.name))
        }
        else
        {
            for ref primitive in mesh.primitives where primitive.material != NoMaterial
            {
                primitive.material = .materials.resolve(object.groups[primitive.material].material)
                if object.texCoords.isEmpty() and primitive.material != NoMaterial and
                   isImageMapped(.scene.materials[primitive.material])
                {
                    .scene.noteIgnored(Format.toString("3DS textures of mesh '%', which has no texture coordinates", object.name))
                }
            }

            for ref position in mesh.primitives[0].positions where not position.isFinite()
            {
                fail invalidError("3DS mesh \"%\" has axes that are not finite", object.name)
            }

            result = cast(u32, .scene.meshes.count)
            .scene.meshes.add(#move mesh)
        }

        .built[index].add({index, pivot, result})
        return result
    }

    // Returns the position of node `index` at `frame`, in the space of the file. A camera or a light
    // that carries it counts for its position only: where it looks can depend on this node.
    private mtd const placeOf(index: u32, frame: f64)->Vector3
    {
        var result = .document.nodes[index].position.valueAt(frame, {})
        var parent = .parentOf[index]
        while parent != NoIndex
        {
            let entry = ref .document.nodes[parent]
            let scale = entry.scale.valueAt(frame, {1, 1, 1})
            result = entry.rotation.rotationAt(frame, ref .turnsOf[parent]).rotate(result * scale) + entry.position.valueAt(frame, {})
            parent = .parentOf[parent]
        }

        return result
    }

    // Lists the tracks that move node `index`.
    private mtd const listMoves(index: u32, tracks: *Array!{*const Track})
    {
        var current = index
        while current != NoIndex
        {
            let entry = ref .document.nodes[current]
            tracks.add(ref entry.position)
            tracks.add(ref entry.rotation)
            tracks.add(ref entry.scale)
            current = .parentOf[current]
        }
    }

    // Adds the scene node of a camera or a light that looks from `eye` to `target`, turned by `roll`
    // degrees. The keyframer node `index` moves it when there is one.
    private mtd addViewer(name: String, eye, target: Vector3, roll: f32, index: u32)->u32 fail
    {
        if index == NoIndex
        {
            return try .addNode({name: name, translation: eye, rotation: viewRotation(target - eye, roll)}, .root)
        }

        // What follows a target has the place that its node and those above give it, under the root.
        let goal    = .targetOf[index]
        let entry   = ref .document.nodes[index]
        let builder = me
        let isBound = entry.position.keys.isEmpty()
        let first   = cast(f64, .document.start)
        let start   = isBound ? eye : .placeOf(index, first)
        let end     = goal == NoIndex or .document.nodes[goal].position.keys.isEmpty() ? target : .placeOf(goal, first)
        let turn    = entry.roll.keys.isEmpty() ? roll : entry.roll.valueAt(first, {}).x
        let node    = try .addNode({name: name, translation: start, rotation: viewRotation(end - start, turn)}, .root)
        if isBound
        {
            return node
        }

        var tracks: Array!{*const Track}
        .listMoves(index, ref tracks)
        try .bake(node, .Translation, 3, tracks.toSlice(), func|builder, index|(frame)->[4] f32
        {
            let value = builder.placeOf(index, frame)
            return [value.x, value.y, value.z, 0]
        })

        let isAimed = goal != NoIndex and not .document.nodes[goal].position.keys.isEmpty()
        if isAimed
        {
            .listMoves(goal, ref tracks)
        }

        tracks.add(ref entry.roll)
        try .bake(node, .Rotation, 4, tracks.toSlice(), func|builder, index, goal, target, roll, isAimed|(frame)->[4] f32
        {
            let rolls = ref builder.document.nodes[index].roll
            let from  = builder.placeOf(index, frame)
            let goals = isAimed ? builder.placeOf(goal, frame) : target
            let value = viewRotation(goals - from, rolls.keys.isEmpty() ? roll : rolls.valueAt(frame, {}).x)
            return [value.x, value.y, value.z, value.w]
        })
        return node
    }

    private mtd addCamera(entry: *const CameraEntry, index: u32)->u32 fail
    {
        let node   = try .addViewer(entry.name, entry.position, entry.target, entry.roll, index)
        let number = cast(u32, .scene.cameras.count)
        var camera = Camera{name: entry.name, verticalFov: Angle.fromRadians(fovOf(entry.lens > 0 ? FovPerLens / entry.lens : 45))}
        if entry.near > 0
        {
            camera.nearPlane = entry.near
        }

        // The range of a camera only fades what is far, so nothing is cut there.
        .scene.cameras.add(#move camera)
        .scene.nodes[node].camera = number
        if index == NoIndex
        {
            return node
        }

        let track = ref .document.nodes[index].fov
        if not track.keys.isEmpty()
        {
            .scene.cameras[number].verticalFov = Angle.fromRadians(fovOf(track.valueAt(cast(f64, .document.start), {}).x))
        }

        try .bakeTrack(number, .VerticalFov, 1, track, func|track|(frame)->[4] f32 => [fovOf(track.valueAt(frame, {}).x), 0, 0, 0])
        return node
    }

    private mtd addLight(entry: *const LightEntry, index: u32)->u32 fail
    {
        let node  = try .addViewer(entry.name, entry.position, entry.isSpot ? entry.target : entry.position - Vector3.UnitZ, 0, index)
        // The keyframer has the last word on what the light is when the animation starts.
        var color   = entry.color
        var hotspot = entry.hotspot
        var falloff = entry.falloff
        if index != NoIndex
        {
            let source = ref .document.nodes[index]
            let first  = cast(f64, .document.start)
            let shown  = source.color.valueAt(first, color)
            color   = {Math.max(shown.x, 0), Math.max(shown.y, 0), Math.max(shown.z, 0)}
            hotspot = source.hotspot.valueAt(first, {hotspot, 0, 0}).x
            falloff = source.falloff.valueAt(first, {falloff, 0, 0}).x
        }

        var light = Light{name: entry.name, kind: entry.isSpot ? .Spot : .Point, color: color, intensity: entry.isOff ? 0 : entry.intensity, range: entry.range}
        light.outerConeAngle = coneOf(falloff)
        light.innerConeAngle = coneOf(Math.min(hotspot, falloff))
        let number = cast(u32, .scene.lights.count)
        .scene.lights.add(#move light)
        .scene.nodes[node].light = number
        if index == NoIndex
        {
            return node
        }

        let source = ref .document.nodes[index]
        try .bakeTrack(number, .LightColor, 3, ref source.color, func|source|(frame)->[4] f32
        {
            let value = source.color.valueAt(frame, {})
            return [Math.max(value.x, 0), Math.max(value.y, 0), Math.max(value.z, 0), 0]
        })
        try .bakeTrack(number, .OuterConeAngle, 1, ref source.falloff, func|source|(frame)->[4] f32 => [coneOf(source.falloff.valueAt(frame, {}).x).radians, 0, 0, 0])
        try .bakeTrack(number, .InnerConeAngle, 1, ref source.hotspot, func|source|(frame)->[4] f32 => [coneOf(source.hotspot.valueAt(frame, {}).x).radians, 0, 0, 0])
        return node
    }
}

// Whether an image of the material is placed by texture coordinates. A sphere map needs none.
private func isImageMapped(material: Material)->bool
{
    for slot in [TextureSlot.BaseColor, .Opacity, .Normal, .SpecularColor, .Emissive, .MetallicRoughness]
    {
        if material.texture(slot).isPresent()
        {
            return true
        }
    }

    return false
}

// Product of the focal length in millimeters and of the horizontal field of view in degrees.
private const FovPerLens = 2400_f32

// Returns the vertical field of view, in radians, of a horizontal one in degrees. The program showed
// views four units wide for three high.
private func fovOf(degrees: f32)->f32
{
    const Ratio = 4.0_f32 / 3
    return 2 * Math.atan(Math.tan(Math.toRadians(Math.clamp(degrees, 0.01, 175)) / 2) / Ratio)
}

// Returns the angle from the axis of a full cone angle in degrees.
private func coneOf(degrees: f32)->Angle => Angle.fromDegrees(Math.clamp(degrees, 0.01, 179) / 2)

// Returns the rotation of a node that looks along `direction` with Z up, turned by `roll` degrees.
private func viewRotation(direction: Vector3, roll: f32)->Quaternion
{
    let back = (-direction).normalizedOrZero()
    if back.isZero()
    {
        return Quaternion.Identity
    }

    var side = Vector3.UnitZ.cross(back).normalizedOrZero()
    if side.length() < 0.5
    {
        side = Vector3.UnitX
    }

    let up    = back.cross(side)
    var frame = Affine.Identity
    for vector, row in [side, up, back]
    {
        frame.m[row, 0] = vector.x
        frame.m[row, 1] = vector.y
        frame.m[row, 2] = vector.z
    }

    // The camera turns counterclockwise, seen from behind it.
    let turn = Quaternion.fromAxisAngle(Vector3.UnitZ, Math.toRadians(roll))
    return frame.decomposed().placement.rotation.toQuaternion().multiply(turn).normalized()
}
