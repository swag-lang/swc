#global namespace Blender

using Core, Core.Math, Core.Errors

private const MaxBakedValues = 64_u64 * 1024 * 1024
private const NoNode         = Swag.U32.Max

private struct AnimatedObject
{
    address: u64
    record:  Record
    node:    u32
}

private struct AnimatedNode
{
    basis: TransformValues
    adjustment: Matrix4x4
    connected: bool
}

private struct ShapeTarget
{
    name:  String
    muted: bool
}

private struct ActionClip
{
    name: String
    motions: Array!{NodeMotion}
    motionOf: HashTable!{u64, u64}
    start: f64 = Swag.F64.Inf
    stop:  f64 = -Swag.F64.Inf
}

struct AnimationStore
{
    document: *const Document
    options:  ImportOptions
    private secondsPerFrame: f64 = 1_f64 / 24
    private objects:    Array!{AnimatedObject}
    private transforms: HashTable!{u32, AnimatedNode}
    private bones:      HashTable!{String, u32}
    private clips:      Array!{ActionClip}
    private clipOf:     HashTable!{u64, u64}
    private parents:    Array!{u32}
    private prepared:   HashTable!{u32, bool}
    private keyBudget:  u64 = MaxBakedValues
}

impl AnimationStore
{
    mtd setTime(scene: Record) fail
    {
        if let field = .document.schema.find(scene.structure, "r")
        {
            let render = try .document.embedded(scene, deref field)
            let fps = try .document.numberIf(render, "frs_sec", 24)
            let base = try .document.floatIf(render, "frs_sec_base", 1)
            if fps and base > 0
            {
                .secondsPerFrame = cast(f64, base) / cast(f64, fps)
            }
        }
    }

    mtd addObject(address: u64, node: u32, object: Record, parented: bool, rootAdjustment: Matrix4x4) fail
    {
        .objects.add({address, object, node})
        if try .document.pointerIf(object, "adt")
        {
            let adjustment = parented ? try .document.objectAdjustment(object, true) : rootAdjustment
            .transforms.add(node, {basis: try .document.objectValues(object), adjustment: adjustment})
        }
    }

    mtd addBone(armature: u64, node: u32, channel: Record, restLocal: Matrix4x4, connected: bool) fail
    {
        let name = try .document.name(channel, try .document.field(channel, "name"))
        .bones.add(boneKey(armature, name.toString()), node)
        .transforms.add(node, {try .document.poseValues(channel, connected), restLocal, connected})
    }

    mtd publish(scene: *Scene) fail
    {
        for ref object in .objects
        {
            try .collect(deref object, object.record, [], scene)
            if scene.nodes[object.node].weights.count
            {
                let meshAddress = try .document.pointerIf(object.record, "data")
                let mesh = try .document.record(try .document.requireBlock(meshAddress), "Mesh")
                let address = try .document.pointerIf(mesh, "key")
                if address
                {
                    let key = try .document.record(try .document.requireBlock(address), "Key")
                    if try .document.pointerIf(key, "adt")
                    {
                        let targets = try .shapeTargets(key)
                        if targets.count != scene.nodes[object.node].weights.count
                        {
                            fail invalidError("Blender shape animation does not match the mesh targets")
                        }

                        try .collect(deref object, key, targets.toSlice(), scene)
                    }
                }
            }

            try checkImportCancellation("Blender")
        }

        if .clips.isEmpty()
        {
            return
        }

        .parents.resize(scene.nodes.count)
        .parents.fill(NoNode)
        for ref node, index in scene.nodes
        {
            for child in node.children
            {
                .parents[child] = cast(u32, index)
            }
        }

        var budget = MaxBakedValues
        for ref source in .clips
        {
            if source.motions.isEmpty()
            {
                continue
            }

            var clip = Animation{name: source.name}
            for ref motion in source.motions
            {
                var values: TransformValues
                if motion.path.isTransform()
                {
                    let entry = unwrap .transforms.tryFind(motion.node)
                    values = entry.value.basis
                    try .prepareNode(scene, motion.node, entry.value)
                }

                let weights = scene.nodes[motion.node].weights.toSlice()
                let sampler = try motion.bake(values, weights, source.start, source.stop, .secondsPerFrame, ref budget)
                if sampler.times.count
                {
                    clip.channels.add({target: motion.node, path: motion.path, sampler: cast(u32, clip.samplers.count)})
                    clip.samplers.add(#move sampler)
                }
            }

            if not clip.channels.isEmpty()
            {
                scene.animations.add(#move clip)
            }
        }
    }

    private mtd collect(object: AnimatedObject, source: Record, shapes: [..] const ShapeTarget, scene: *Scene) fail
    {
        let reader = ActionReader{document: .document}
        let bindings = try reader.bindings(source, scene)
        var used: HashTable!{ActionBinding, bool}
        for bind in bindings where not used.contains(bind)
        {
            used.add(bind, true)
            let block = try .document.requireBlock(bind.address)
            if block.code == #run blockCode("ID")
            {
                scene.noteIgnored("Blender linked libraries")
                continue
            }

            let action = try .document.record(block, "bAction")
            let curveRecords = try reader.curves(action, bind.slot, scene)
            if curveRecords.isEmpty()
            {
                continue
            }

            var clip: u64
            if let entry = .clipOf.tryFind(bind.address)
            {
                clip = entry.value
            }
            else
            {
                clip = .clips.count
                .clipOf.add(bind.address, clip)
                .clips.add({name: try .document.idName(action)})
            }

            for record in curveRecords
            {
                let count = try .document.numberIf(record, "totvert")
                if count > .keyBudget
                {
                    fail limitError("Blender animation exceeds the stored keyframe limit")
                }

                .keyBudget -= count
                var curve = try FCurve.read(.document, record)
                if curve.keys.isEmpty()
                {
                    continue
                }

                if curve.hasUnsupportedFeature
                {
                    scene.noteIgnored("Blender F-Curve easing and modifiers")
                }

                try .bindCurve(clip, object, shapes, ref curve, scene)
            }
        }
    }

    private mtd bindCurve(clip: u64, object: AnimatedObject, shapes: [..] const ShapeTarget,
                          curve: *FCurve, scene: *Scene) fail
    {
        let path = curve.path.toString()
        var node = object.node
        var route: TrackRoute
        if shapes.count
        {
            let indexed = indexedPath(path, "key_blocks[\"")
            if indexed.property == "value"
            {
                for ref target, index in shapes where target.name == indexed.name
                {
                    if not target.muted
                    {
                        curve.component = index
                        route = {isValid: true, path: .Weights, property: .Shape}
                    }

                    break
                }
            }
        }
        else
        {
            let indexed = indexedPath(path, "pose.bones[\"")
            if indexed.property.count
            {
                if let bone = .bones.tryFind(boneKey(object.address, indexed.name.toString()))
                {
                    node = bone.value
                    let basis = unwrap .transforms.tryFind(node)
                    if basis.value.connected and indexed.property == "location"
                    {
                        return
                    }

                    route = transformRoute(indexed.property.toString(), curve.component, basis.value.basis.rotationMode, true)
                }
            }
            else
            {
                if let basis = .transforms.tryFind(node)
                {
                    route = transformRoute(path, curve.component, basis.value.basis.rotationMode, false)
                }
            }
        }

        if not route.isValid
        {
            scene.noteIgnored("Blender unsupported animation properties")
            return
        }

        let target = ref .clips[clip]
        let key = cast(u64, node) << 8 | cast(u64, route.path)
        var motion: u64
        if let existing = target.motionOf.tryFind(key)
        {
            motion = existing.value
        }
        else
        {
            motion = target.motions.count
            target.motionOf.add(key, motion)
            target.motions.add({node: node, path: route.path})
        }

        let nodeMotion = ref target.motions[motion]
        for ref track in nodeMotion.tracks where track.property == route.property and track.curve.component == curve.component
        {
            return
        }

        target.start = Math.min(target.start, curve.keys[0].point.frame)
        target.stop = Math.max(target.stop, curve.keys.back().point.frame)
        nodeMotion.tracks.add({property: route.property, curve: #move deref curve})
    }

    private mtd const shapeTargets(key: Record)->Array!{ShapeTarget} fail
    {
        var result: #returntype
        let basis = try .document.pointerIf(key, "refkey")
        let count = try .document.count(key, "totkey", "totkey")
        var pointer = try .document.first(key, "block")
        for count
        {
            let block = try .document.requireBlock(pointer, key.owner)
            let item = try .document.record(block, "KeyBlock")
            if pointer != basis
            {
                let group = try .document.name(item, try .document.field(item, "vgroup"))
                if group.isEmpty()
                {
                    let name = try .document.name(item, try .document.field(item, "name"))
                    result.add({name: name, muted: (try .document.numberIf(item, "flag") & 1) != 0})
                }
            }

            pointer = try .document.pointerIf(item, "next")
        }

        return result
    }

    // Prism animates TRS components. Keep Blender's affine correction as a fixed parent so the
    // animated node still sees the same bone rest matrix or object-parent inverse at every frame.
    private mtd prepareNode(scene: *Scene, index: u32, source: AnimatedNode) fail
    {
        if .prepared.contains(index)
        {
            return
        }

        .prepared.add(index, true)
        let identity = Matrix4x4.createIdentity()
        var changed = false
        for row in 4
        {
            for column in 4 where source.adjustment.m[row, column] != identity.m[row, column]
            {
                changed = true
            }
        }

        if changed
        {
            if scene.nodes.count >= Math.min(.options.maxNodes, cast(u64, Swag.U32.Max))
            {
                fail limitError("Blender animated transforms exceed the output node limit")
            }

            var adjustment = Node{hasMatrix: true, matrix: source.adjustment}
            adjustment.children.add(index)
            let parent = .parents[index]
            let insertion = cast(u32, scene.nodes.count)
            if parent == NoNode
            {
                for ref root in scene.roots where deref root == index
                {
                    deref root = insertion
                }
            }
            else
            {
                for ref child in scene.nodes[parent].children where deref child == index
                {
                    deref child = insertion
                }
            }

            scene.nodes.add(#move adjustment)
        }

        let node = ref scene.nodes[index]
        node.hasMatrix = false
        node.translation = source.basis.translation()
        node.rotation = source.basis.rotation()
        node.scale = source.basis.scaled()
    }
}

private func boneKey(armature: u64, name: string)->String => Format.toString("%:%", armature, name)
