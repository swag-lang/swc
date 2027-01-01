#global namespace Blender

using Core, Core.Math, Core.Errors

private const MinBakedValues = 64_u64 * 1024 * 1024
private func maxBakedValues()->u64 => hostLimit(MinBakedValues, 4)

private const NoNode         = Swag.U32.Max

private struct AnimatedObject
{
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

// A curve of one action bound to a data-block, with the clip of that action.
private struct BoundCurve
{
    clip:  u64
    curve: FCurve
}

// What one animated object, or its shape keys, contributes to the composed timeline.
private struct TimelineSource
{
    object: AnimatedObject
    shapes: Array!{ShapeTarget}
    stack:  NlaStack
}

// A data-block curve that the timeline reads as it is.
private struct TimelineView
{
    kind:   DatablockKind
    target: u32
    route:  DatablockRoute
    curve:  FCurve
}

private struct ActionClip
{
    name: String
    motions: Array!{NodeMotion}
    motionOf: HashTable!{u64, u64}
    datablocks: Array!{DatablockMotion}
    datablockOf: HashTable!{u64, u64}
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
    private keyBudget:  u64 = MinBakedValues     // Set by [[setTime]] for the machine.
    private usesNla:         bool
    private timelineSources: Array!{TimelineSource}
    private timelineViews:   Array!{TimelineView}
}

impl AnimationStore
{
    mtd setTime(scene: Record) fail
    {
        .keyBudget = maxBakedValues()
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

    mtd addObject(node: u32, object: Record, adjustment: Matrix4x4) fail
    {
        .objects.add({object, node})
        if try .document.pointerIf(object, "adt")
        {
            .transforms.add(node, {basis: try .document.objectValues(object), adjustment: adjustment})
        }
    }

    // Reports whether an action of the object keys its viewport visibility.
    mtd const animatesVisibility(object: Record, scene: *Scene)->bool fail
    {
        let reader = ActionReader{document: .document}
        for bind in try reader.bindings(object, scene)
        {
            let block = try .document.requireBlock(bind.address)
            if block.code == #run blockCode("ID")
            {
                continue
            }

            let action = try .document.record(block, "bAction")
            for record in try reader.curves(action, bind.slot, scene)
            {
                let curve = try FCurve.read(.document, record)
                if curve.path == "hide_viewport" and not curve.keys.isEmpty()
                {
                    return true
                }
            }
        }

        return false
    }

    mtd addBone(armature, node: u32, channel: Record, restLocal: Matrix4x4, connected: bool) fail
    {
        let name = try .document.name(channel, try .document.field(channel, "name"))
        .bones.add(boneKey(armature, name.toString()), node)
        .transforms.add(node, {try .document.poseValues(channel, connected), restLocal, connected})
    }

    mtd publish(scene: *Scene, views: *const ViewObjects, materials: *const MaterialStore) fail
    {
        .usesNla = .hasStructure("NlaStrip")
        try .collectViews(scene, views)
        try .collectMaterials(scene, materials)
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

        try .composeTimeline(scene)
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

        var budget = maxBakedValues()
        for ref source in .clips
        {
            if source.motions.isEmpty() and source.datablocks.isEmpty()
            {
                continue
            }

            var clip = Animation{name: source.name}
            for ref motion in source.datablocks
            {
                try motion.bake(views, scene, ref clip, source.start, source.stop, .secondsPerFrame, ref budget)
            }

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

        try .separateHiddenSubtrees(scene)
    }

    // Prism hides a node together with its children, Blender only the object itself. Move what
    // an animated visibility hides to a leaf of its own when the node has children.
    private mtd separateHiddenSubtrees(scene: *Scene) fail
    {
        var leaves: HashTable!{u32, u32}
        for ref animation in scene.animations
        {
            for ref channel in animation.channels where channel.path == .Visibility
            {
                let index = channel.target
                if let leaf = leaves.tryFind(index)
                {
                    channel.target = leaf.value
                    continue
                }

                if scene.nodes[index].children.isEmpty()
                {
                    continue
                }

                if scene.nodes.count >= Math.min(.options.maxNodes, cast(u64, Swag.U32.Max))
                {
                    fail limitError("Blender animated visibility exceeds the output node limit")
                }

                let leaf = cast(u32, scene.nodes.count)
                var node: Node
                node.name    = scene.nodes[index].name
                node.mesh    = scene.nodes[index].mesh
                node.camera  = scene.nodes[index].camera
                node.light   = scene.nodes[index].light
                node.skin    = scene.nodes[index].skin
                node.weights = scene.nodes[index].weights
                node.visible = scene.nodes[index].visible

                let owner = ref scene.nodes[index]
                owner.mesh    = NoMesh
                owner.camera  = NoCamera
                owner.light   = NoLight
                owner.skin    = NoSkin
                owner.visible = true
                owner.weights.clear()
                owner.children.add(leaf)
                scene.nodes.add(#move node)
                leaves.add(index, leaf)
                channel.target = leaf
            }
        }

        for ref animation in scene.animations
        {
            for ref channel in animation.channels where channel.path == .Weights
            {
                if let leaf = leaves.tryFind(channel.target)
                {
                    channel.target = leaf.value
                }
            }
        }
    }

    // Reads the curves of every action that animates `source`, in binding order.
    private mtd curvesOf(source: Record, scene: *Scene)->Array!{BoundCurve} fail
    {
        var result: #returntype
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
                    scene.noteIgnored("Blender F-Curve modifiers")
                }

                result.add({clip, #move curve})
            }
        }

        return result
    }

    private mtd const hasStructure(name: string)->bool
    {
        for ref block in .document.blocks
        {
            if block.structure < .document.schema.structures.count and
               .document.schema.structures[block.structure].name == name
            {
                return true
            }
        }

        return false
    }

    // Adds the clip that evaluates the scene timeline when a data-block uses NLA strips.
    private mtd composeTimeline(scene: *Scene) fail
    {
        var composed = false
        for ref source in .timelineSources
        {
            composed = composed or source.stack.hasStrips
        }

        if not composed
        {
            return
        }

        var first = Swag.F64.Inf
        var last  = -Swag.F64.Inf
        for ref source in .timelineSources
        {
            if source.stack.hasStrips
            {
                source.stack.addRange(ref first, ref last)
                continue
            }

            for ref layer in source.stack.layers
            {
                for ref strip in layer.strips
                {
                    for ref curve in strip.curves
                    {
                        first = Math.min(first, curve.keys[0].point.frame)
                        last  = Math.max(last, curve.keys.back().point.frame)
                    }
                }
            }
        }

        for ref view in .timelineViews
        {
            first = Math.min(first, view.curve.keys[0].point.frame)
            last  = Math.max(last, view.curve.keys.back().point.frame)
        }

        if not Math.isFinite(first) or not Math.isFinite(last) or last < first
        {
            return
        }

        if (last - first) * 2 >= cast(f64, maxTimelineSamples())
        {
            scene.noteIgnored("Blender NLA timeline longer than the sample limit")
            return
        }

        let clip = .clips.count
        .clips.add({name: "NLA Timeline", start: first, stop: last})
        for ref source in .timelineSources
        {
            var curves: Array!{FCurve}
            if source.stack.hasStrips
            {
                curves = try source.stack.compose(first, last, scene, ref .keyBudget)
            }
            else
            {
                for ref layer in source.stack.layers
                {
                    for ref strip in layer.strips
                    {
                        curves.add(strip.curves.toSlice())
                    }
                }
            }

            for ref curve in curves
            {
                try .bindCurve(clip, source.object, source.shapes.toSlice(), curve, scene)
            }
        }

        for ref view in .timelineViews
        {
            var curve = view.curve
            .bindDatablock(clip, view.kind, view.target, view.route, ref curve, scene)
        }
    }

    // Data-block properties join the timeline only when no NLA strips drive them.
    private mtd addTimelineView(source: Record, kind: DatablockKind, target: u32, route: DatablockRoute,
                                curve: *const FCurve, scene: *Scene) fail
    {
        if not .usesNla or not route.isValid or route.paths.isEmpty()
        {
            return
        }

        let pointer = try .document.pointerIf(source, "adt")
        let data = try .document.record(try .document.requireBlock(pointer, source.owner), "AnimData")
        if try .document.first(data, "nla_tracks")
        {
            scene.noteIgnored("Blender NLA timeline of data-block properties")
            return
        }

        .timelineViews.add({kind, target, route, deref curve})
    }

    private mtd collect(object: AnimatedObject, source: Record, shapes: [..] const ShapeTarget, scene: *Scene) fail
    {
        if .usesNla
        {
            let reader = NlaReader{document: .document}
            var entry = TimelineSource{object: object, stack: try reader.stack(source, scene, ref .keyBudget)}
            if not entry.stack.layers.isEmpty()
            {
                entry.shapes.add(shapes)
                .timelineSources.add(#move entry)
            }
        }

        var curves = try .curvesOf(source, scene)
        for ref bound in curves
        {
            try .bindCurve(bound.clip, object, shapes, ref bound.curve, scene)
        }
    }

    private mtd collectViews(scene: *Scene, views: *const ViewObjects) fail
    {
        for ref source, index in views.cameraSources
        {
            try .collectView(scene, source.address, "Camera", .Camera, cast(u32, index), source)
        }

        for ref source, index in views.lightSources
        {
            try .collectView(scene, source.address, "Lamp", .Light, cast(u32, index), source)
        }
    }

    private mtd collectView(scene: *Scene, address: u64, type: string, kind: DatablockKind, target: u32,
                           source: *const ViewSource) fail
    {
        let record = try .document.record(try .document.requireBlock(address), type)
        var curves = try .curvesOf(record, scene)
        for ref bound in curves
        {
            let path  = bound.curve.path.toString()
            let route = kind == .Camera ? cameraRoute(path, deref source)
                        : lightRoute(path, bound.curve.component, deref source)
            try .addTimelineView(record, kind, target, route, ref bound.curve, scene)
            .bindDatablock(bound.clip, kind, target, route, ref bound.curve, scene)
        }
    }

    private mtd collectMaterials(scene: *Scene, materials: *const MaterialStore) fail
    {
        for source in materials.sources
        {
            let record = try .document.record(try .document.requireBlock(source.address), "Material")
            try .collectMaterial(scene, materials, source, record, false)
            let tree = try .document.pointerIf(record, "nodetree")
            if tree
            {
                let treeRecord = try .document.record(try .document.requireBlock(tree, record.owner), "bNodeTree")
                try .collectMaterial(scene, materials, source, treeRecord, true)
            }

            try checkImportCancellation("Blender")
        }
    }

    private mtd collectMaterial(scene: *Scene, materials: *const MaterialStore, source: MaterialSource,
                               record: Record, inTree: bool) fail
    {
        var curves = try .curvesOf(record, scene)
        for ref bound in curves
        {
            let route = try materials.animationRoute(source.address, bound.curve.path.toString(),
                                                     bound.curve.component, inTree, scene)

            // An opaque material would hide the animation of its alpha.
            let alpha = route.isValid and route.param == cast(u32, MaterialParam.Alpha)
            if alpha and scene.materials[source.index].alphaMode == .Opaque
            {
                scene.materials[source.index].alphaMode = .Blend
            }

            try .addTimelineView(record, .Material, source.index, route, ref bound.curve, scene)
            .bindDatablock(bound.clip, .Material, source.index, route, ref bound.curve, scene)
        }
    }

    private mtd bindDatablock(clip: u64, kind: DatablockKind, target: u32, route: DatablockRoute,
                             curve: *FCurve, scene: *Scene)
    {
        if not route.isValid
        {
            scene.noteIgnored("Blender unsupported animation properties")
            return
        }

        if route.paths.isEmpty()
        {
            return
        }

        let entry = ref .clips[clip]
        let key   = cast(u64, target) << 8 | cast(u64, kind)
        var motion: u64
        if let existing = entry.datablockOf.tryFind(key)
        {
            motion = existing.value
        }
        else
        {
            motion = entry.datablocks.count
            entry.datablockOf.add(key, motion)
            entry.datablocks.add({kind: kind, target: target})
        }

        let data = ref entry.datablocks[motion]
        for ref track in data.tracks where track.param == route.param
        {
            return
        }

        for path in route.paths
        {
            data.addPath(path)
        }

        entry.start = Math.min(entry.start, curve.keys[0].point.frame)
        entry.stop  = Math.max(entry.stop, curve.keys.back().point.frame)
        data.tracks.add({param: route.param, curve: #move deref curve})
    }

    private mtd bindCurve(clip: u64, object: AnimatedObject, shapes: [..] const ShapeTarget, curve: *FCurve, scene: *Scene) fail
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
        else if path == "hide_viewport"
        {
            var visibility = DatablockRoute{isValid: true}
            visibility.paths.add(.Visibility)
            .bindDatablock(clip, .Visibility, node, visibility, curve, scene)
            return
        }
        else if path == "hide_render"
        {
            scene.noteIgnored("Blender render visibility animation")
            return
        }
        else
        {
            let indexed = indexedPath(path, "pose.bones[\"")
            if indexed.property.count
            {
                if let bone = .bones.tryFind(boneKey(object.node, indexed.name.toString()))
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
        for _ in count
        {
            let block = try .document.requireBlock(pointer, key.owner)
            let item = try .document.record(block, "KeyBlock")
            if pointer != basis
            {
                let name = try .document.name(item, try .document.field(item, "name"))
                result.add({name: name, muted: (try .document.numberIf(item, "flag") & 1) != 0})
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

private func boneKey(armature: u32, name: string)->String => Format.toString("%:%", armature, name)
