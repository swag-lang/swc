#global namespace Fbx

using Core, Core.Math

// Numbers in all the baked keyframes of a scene.
private const MinBakedValues = 64 * 1024 * 1024_u64
private func maxBakedValues()->u64 => hostLimit(MinBakedValues, 4)

// Pieces one span between two keys can be cut in.
private const MaxPieces = 65536_f64

// One layer of a stack, and how it applies over the lower ones.
private struct LayerBlend
{
    object:   u32
    percent:  f64       // Share of the layer when `curve` has no key.
    curve:    Curve     // The share over time, in percent.
    base:     bool      // Whether the layer replaces the values at rest.
    replaces: bool      // Whether the layer overrides the lower ones instead of adding to them.
}

// The curves one layer gives to an animated property.
private struct Track
{
    layer:    maybe *const LayerBlend     // Set on every track of a motion.
    curves:   Array!{Curve}     // One per component, without key where `constant` holds.
    constant: [3] f64
    additive: bool     // Whether scales, or Euler angles, blend as numbers instead of composing.
}

// An animated property of one object: its value at rest, and its tracks from the lower layer up.
private struct Motion
{
    rest:   Vector3
    tracks: Array!{Track}
}

// A motion that a baked property depends on.
private struct Source
{
    motion: *const Motion
    use:    CurveUse = .Number
}

private struct ModelMotion
{
    model:       u32     // Index in `SceneBuilder.models`.
    translation: Motion
    rotation:    Motion
    scale:       Motion
}

// What the clips of a scene may still hold.
private struct BakeBudget
{
    values:  u64     // Numbers.
    repeats: u64     // Keys the repetitions of curves add.
}

// An animated property of a node, a material, a light or a camera, sampled.
private struct BakedChannel
{
    target:  u32
    path:    AnimationPath
    sampler: AnimationSampler
}

// Keys from which the curves of a clip are read, then baked, on several threads.
private const MinSharedKeys = 4096_u64

// An animated property of a visibility, a material, a light or a camera.
private struct PropertyMotion
{
    name:     string = ""
    isVector: bool
    motion:   Motion
}

// The animated properties of one object, which convert together to the values of a scene.
private struct ObjectMotion
{
    object:     u32
    properties: Array!{PropertyMotion}
}

// Keyframes baked from curves, and what they took from the numbers clips may hold.
private struct Baked
{
    sampler: AnimationSampler
    cost:    u64
}

// Properties of a material that a material object can animate.
private const MaterialPaths: [..] const AnimationPath = [
    .BaseColor, .Metallic, .Roughness, .NormalScale, .Emissive, .SpecularColor,
    .Ior, .Transmission, .Clearcoat, .ClearcoatRoughness]

private const LightPaths: [..] const AnimationPath = [.LightColor, .LightIntensity, .LightRange, .InnerConeAngle, .OuterConeAngle]

private const CameraPaths: [..] const AnimationPath = [.VerticalFov, .CameraAspect, .NearPlane, .FarPlane, .XMagnify, .YMagnify, .XShift, .YShift]

private const VisibilityProperty = "Visibility"

// Converts one animation stack to a clip.
#[Swag.NoCopy]
private struct ClipBuilder
{
    builder:  *const SceneBuilder
    graph:    *const ObjectGraph
    budget:   *BakeBudget
    keyCount: u64     // Keys of all the curves read.
    curves:   HashTable!{u32, Curve}     // Curves read ahead, by object.
    layers:   Array!{LayerBlend}
    models:   Array!{ModelMotion}
    modelOf:  HashTable!{u32, u32}     // Index in `models` of each animated model.
    weights:  Array!{Motion}
    weightOf: HashTable!{u32, u32}     // Index in `weights` of each animated blend shape channel.
    objects:  Array!{ObjectMotion}
    objectOf: HashTable!{u32, u32}     // Index in `objects` of each object with another animated property.
    start:    s64
    stop:     s64
    clip:     Animation
}

// Converts every animation stack of the document. A stack that moves nothing gives no clip.
func buildAnimations(builder: *const SceneBuilder)->Array!{Animation} fail
{
    var result: #returntype
    var budget = BakeBudget{maxBakedValues(), maxRepeatedKeys()}
    for ref object, index in builder.graph.objects where object.kind == .Stack
    {
        try checkImportCancellation("FBX")
        var clip = ClipBuilder{builder: builder, graph: builder.graph, budget: ref budget}
        try clip.readStack(cast(u32, index))
        let context = ref clip
        try clip.bakeAll(clip.models.count, func|context|(motion, budget, channels) fail { try context.bakeModel(motion, budget, channels) })
        try clip.bakeAll(builder.morphs.count, func|context|(morph, budget, channels) fail { try context.bakeWeights(morph, budget, channels) })
        try clip.bakeObjects()
        if not clip.clip.channels.isEmpty()
        {
            result.add(#move clip.clip)
        }
    }

    return result
}

private impl BakeBudget
{
    // Takes `count` numbers.
    mtd charge(count: u64) fail
    {
        if count > .values
        {
            fail limitError("FBX animations exceed the limit of % baked values", maxBakedValues())
        }

        .values -= count
    }
}

private impl LayerBlend
{
    // Returns the share of the layer at `time`, from 0 to 1.
    mtd const weightAt(time: s64)->f32
    {
        let percent = .curve.keys.isEmpty() ? .percent : .curve.evaluate(time)
        return cast(f32, Math.clamp(percent / 100, 0, 1))
    }
}

private impl Motion
{
    mtd const isAnimated()->bool => not .tracks.isEmpty()

    // Returns the components of `track` at `time`.
    func valueOf(track: *const Track, time: s64)->Vector3
    {
        var values: [3] f32
        for ref value, index in values
        {
            let animated = index < track.curves.count and not track.curves[index].keys.isEmpty()
            deref value = cast(f32, animated ? track.curves[index].evaluate(time) : track.constant[index])
        }

        return {values[0], values[1], values[2]}
    }

    // Returns a translation or weight at `time`.
    mtd const vectorAt(time: s64)->Vector3
    {
        var result = .rest
        for ref track in .tracks
        {
            let value  = valueOf(track, time)
            let layer  = unwrap track.layer
            let weight = layer.weightAt(time)
            result = layer.base ? value :
                     layer.replaces ? Vector3.lerp(result, value, weight) :
                     result + value * weight
        }

        return result
    }

    mtd const scaleAt(time: s64)->Vector3
    {
        // Scales compose by products, so a share of one is a power of it.
        func share(scale: Vector3, weight: f32)->Vector3
        {
            func component(value, weight: f32)->f32
                => weight >= 1 ? value : value < 0 ? -Math.pow(-value, weight) : Math.pow(value, weight)
            return {component(scale.x, weight), component(scale.y, weight), component(scale.z, weight)}
        }

        var result = .rest
        for ref track in .tracks
        {
            let value  = valueOf(track, time)
            let layer  = unwrap track.layer
            let weight = layer.weightAt(time)
            if layer.base
            {
                result = value
            }
            else if track.additive
            {
                result = layer.replaces ? Vector3.lerp(result, value, weight) : result + value * weight
            }
            else
            {
                result = (layer.replaces ? share(result, 1 - weight) : result) * share(value, weight)
            }
        }

        return result
    }

    mtd const rotationAt(time: s64, order: s64)->Quaternion
    {
        var angles = .rest
        var result = eulerRotation(angles, order)
        for ref track in .tracks
        {
            let value  = valueOf(track, time)
            let layer  = unwrap track.layer
            let weight = layer.weightAt(time)
            if layer.base or track.additive
            {
                angles = layer.base ? value :
                         layer.replaces ? Vector3.lerp(angles, value, weight) :
                         angles + value * weight
                result = eulerRotation(angles, order)
                continue
            }

            let turn = eulerRotation(value, order)
            result = layer.replaces ? Quaternion.slerp(result, turn, weight) :
                     result.multiply(Quaternion.slerp(Quaternion.Identity, turn, weight))
        }

        return result.normalized()
    }
}

private impl ClipBuilder
{
    // Gathers the curves of every layer of `stack`.
    mtd readStack(stack: u32) fail
    {
        let graph = .graph
        .clip.name = graph.nameOf(stack)
        // The base is the first layer of the stack, even when it is muted.
        var isBase = true
        for layer in graph.childrenOf(stack) where graph.objects[layer.object].kind == .Layer
        {
            if not graph.integerProperty(layer.object, "Mute", 0)
            {
                try .addLayer(layer.object, isBase)
            }

            isBase = false
        }

        .readCurvesAhead()

        // Tracks point at their layer, so the list is complete before the first one.
        for ref layer in .layers
        {
            for node in graph.childrenOf(layer.object) where graph.objects[node.object].kind == .CurveNode
            {
                for target in graph.parentsOf(node.object) where target.property.count
                {
                    try .addTrack(node.object, target, {layer: layer})
                }
            }
        }

        // The stack states the span to play. Without one, play from the first key to the last.
        let span = graph.spanOf(stack)
        .start = Math.clamp(span.start, -MaxKeyTime, MaxKeyTime)
        .stop  = Math.clamp(span.stop, -MaxKeyTime, MaxKeyTime)
        if .stop <= .start
        {
            .start = Swag.S64.Max
            .stop  = Swag.S64.Min
            for ref motion in .models
            {
                .growSpan(ref motion.translation)
                .growSpan(ref motion.rotation)
                .growSpan(ref motion.scale)
            }

            for ref motion in .weights
            {
                .growSpan(motion)
            }

            for ref entry in .objects
            {
                for ref property in entry.properties
                {
                    .growSpan(ref property.motion)
                }
            }
        }
    }

    // Reads the curves of the layers together. One that fails is left for `readCurve`, which reports
    // the first error in the order of the tracks.
    mtd readCurvesAhead()
    {
        let graph = .graph
        var objects:  Array!{u32}
        var isSeen:   HashTable!{u32, bool}
        var keyCount: u64
        for ref layer in .layers
        {
            for node in graph.childrenOf(layer.object) where graph.objects[node.object].kind == .CurveNode
            {
                for link in graph.childrenOf(node.object) where graph.objects[link.object].kind == .Curve and not isSeen.contains(link.object)
                {
                    isSeen.add(link.object, true)
                    objects.add(link.object)
                    keyCount += graph.document.numberCount(graph.member(link.object, "KeyTime"))
                }
            }
        }

        if keyCount < MinSharedKeys or keyCount > .budget.values or Swag.workerCount() < 2
        {
            return
        }

        var curves: Array!{Curve}
        var isRead: Array!{bool}
        curves.resize(objects.count)
        isRead.resize(objects.count)
        let pieces = Math.min(objects.count, cast(u64, Swag.workerCount()) * 4)
        runPieces(pieces, func|graph, ref objects, ref curves, ref isRead, pieces|(piece)
        {
            for index in objects.count * piece / pieces until objects.count * (piece + 1) / pieces
            {
                var curve = catch Curve.read(graph, objects[index])
                {
                    return
                }
                curves[index] = #move curve
                isRead[index] = true
            }
        })

        for object, index in objects where isRead[index]
        {
            .curves.add(object, #move curves[index])
        }
    }

    // Reads `layer` as the next layer of the stack, with the curve of its share when it has one.
    mtd addLayer(layer: u32, isBase: bool) fail
    {
        let graph = .graph
        let blend = graph.integerProperty(layer, "BlendMode", 0)
        with var result: LayerBlend
        {
            .object   = layer
            .percent  = graph.realProperty(layer, "Weight", 100)
            .base     = isBase
            .replaces = blend != 0
        }

        // Mode 1 hides the lower layers whatever the share says.
        if blend == 1
        {
            result.percent = 100
            .layers.add(#move result)
            return
        }

        for node in graph.childrenOf(layer) where node.property == "Weight" and graph.objects[node.object].kind == .CurveNode
        {
            result.percent = graph.realProperty(node.object, "d|Weight", result.percent)
            result.curve   = try .readCurve(node.object, "d|Weight")
            break
        }

        .layers.add(#move result)
    }

    // Reads the curve that feeds `component` of curve node `node`, without key when there is none.
    mtd readCurve(node: u32, component: string)->Curve fail
    {
        let graph = .graph
        var result: #returntype
        for link in graph.childrenOf(node) where link.property == component and graph.objects[link.object].kind == .Curve
        {
            // A curve that drives several components is read again for the next one.
            if let ahead = .curves.tryFind(link.object)
            {
                result = #move ahead.value
                .curves.remove(link.object)
            }
            else
            {
                result = try Curve.read(graph, link.object)
            }

            break
        }

        try .budget.charge(result.keys.count + 1)
        .keyCount += result.keys.count
        return result
    }

    mtd growSpan(motion: *const Motion)
    {
        for ref track in motion.tracks
        {
            for ref curve in track.curves where not curve.keys.isEmpty()
            {
                .start = Math.min(.start, curve.keys.front().time)
                .stop  = Math.max(.stop, curve.keys.back().time)
            }
        }
    }

    // Reads curve node `node` as the next track of the property `target` names.
    mtd addTrack(node: u32, target: Link, track: #move Track) fail
    {
        let graph                         = .graph
        let layer                         = track.layer!.object
        var motion:     maybe *Motion
        var number:     [1] string        = [""]
        var components: [..] const string = ["d|X", "d|Y", "d|Z"]
        switch target.property
        {
        case "Lcl Translation", "Lcl Rotation", "Lcl Scaling":
            if graph.objects[target.object].kind != .Model
            {
                return
            }

            let model = .motionOf(target.object)
            switch target.property
            {
            case "Lcl Translation":
                motion = ref model.translation

            case "Lcl Rotation":
                motion         = ref model.rotation
                track.additive = graph.integerProperty(layer, "RotationAccumulationMode", 0) == 1

            default:
                motion         = ref model.scale
                track.additive = graph.integerProperty(layer, "ScaleAccumulationMode", 0) == 1
            }

        case "DeformPercent":
            if graph.objects[target.object].kind != .Deformer
            {
                return
            }

            components = ["d|DeformPercent"]
            let known = .weightOf.tryFind(target.object)
            if not known
            {
                .weightOf.add(target.object, cast(u32, .weights.count))
                .weights.add({rest: {cast(f32, ShapeTarget.restPercent(graph, target.object)), 0, 0}})
            }

            motion = ref .weights[.weightOf[target.object]]

        default:
            let kind = graph.objects[target.object].kind
            if kind != .Material and
               kind != .Attribute and
               (kind != .Model or target.property != VisibilityProperty)
            {
                return
            }

            // A color has a curve per component, and the curve of a number has the name the
            // application chose.
            let property = .propertyOf(target, node)
            if not property.isVector
            {
                number[0]  = .numberOf(node)
                components = number
                if not number[0].count
                {
                    return
                }
            }

            motion = ref property.motion
        }

        let animated         = unwrap motion
        let rest:    [3] f32 = [animated.rest.x, animated.rest.y, animated.rest.z]
        var hasKeys: bool
        for name, index in components
        {
            // The curve node holds the value of a component without a curve.
            var curve = try .readCurve(node, name)
            track.constant[index] = graph.stillValue(node, name, rest[index])
            hasKeys = hasKeys or not curve.keys.isEmpty()
            track.curves.add(#move curve)
        }

        if hasKeys
        {
            animated.tracks.add(#move track)
        }
    }

    // Returns the motion of the property `target` names, created at rest the first time. The curves
    // of `node` tell a color from a number.
    mtd propertyOf(target: Link, node: u32)->*PropertyMotion
    {
        if not .objectOf.contains(target.object)
        {
            .objectOf.add(target.object, cast(u32, .objects.count))
            .objects.add({object: target.object})
        }

        let entry = ref .objects[.objectOf[target.object]]
        for ref known in entry.properties where known.name == target.property
        {
            return known
        }

        var isVector: bool
        for link in .graph.childrenOf(node)
        {
            isVector = isVector or link.property == "d|X" or link.property == "d|Y" or link.property == "d|Z"
        }

        let reader = PropertyReader{.graph, target.object}
        let usual  = usualValue(target.property)
        let rest   = isVector ? reader.color(target.property, {usual, usual, usual}) : Vector3{cast(f32, reader.real(target.property, usual)), 0, 0}
        entry.properties.add({target.property, isVector, {rest: rest}})
        return ref entry.properties[entry.properties.count - 1]
    }

    // Returns the value of a property that neither the object nor its template states.
    func usualValue(property: string)->f32
    {
        switch property
        {
        case "CastLight", "Color", "OrthoZoom", "Visibility", "BumpFactor",
             "DiffuseFactor", "EmissiveFactor", "SpecularFactor":
            return 1

        case "Intensity":   return 100
        case "OuterAngle", "Cone angle": return 45
        case "FieldOfView": return 40
        case "FocalLength": return 35
        case "FilmWidth":   return 0.816
        case "FilmHeight":  return 0.612
        default: return 0
        }
    }

    // Returns the name of the first curve of `node`, empty without a curve.
    mtd const numberOf(node: u32)->string
    {
        for link in .graph.childrenOf(node) where .graph.objects[link.object].kind == .Curve
        {
            return link.property
        }

        return ""
    }

    // Returns the motion of model object `object`, created at rest the first time.
    mtd motionOf(object: u32)->*ModelMotion
    {
        let model = .builder.modelOf[object]
        if not .modelOf.contains(model)
        {
            let transform = ref .builder.models[model].transform
            .modelOf.add(model, cast(u32, .models.count))
            .models.add({model: model,
                         translation: {rest: transform.translation},
                         rotation: {rest: transform.rotation},
                         scale: {rest: transform.scale}})
        }

        return ref .models[.modelOf[model]]
    }

    // Runs `bake` for each of `count` items and adds the channels it gives to the clip, in order.
    //
    // Items of a clip with many keys are baked together. Each one then gets an equal share of the
    // budget, and one that fails is baked again alone, which gives the error a single thread meets.
    mtd bakeAll(count: u64, bake: func||(u64, *BakeBudget, *Array!{BakedChannel}) fail) fail
    {
        let isShared = .keyCount >= MinSharedKeys and Swag.workerCount() > 1

        // Each thread has its next item ready. More would only divide the budget further.
        let ahead = Math.max(cast(u64, Swag.workerCount()) * 2, 32)
        var first: u64
        while first < count
        {
            try checkImportCancellation("FBX")
            let items = isShared ? Math.min(count - first, ahead) : 1_u64
            var channels: Array!{Array!{BakedChannel}}
            var isBaked:  Array!{bool}
            var budgets:  Array!{BakeBudget}
            channels.resize(items)
            isBaked.resize(items)
            budgets.resize(items)
            let share = BakeBudget{.budget.values / items, .budget.repeats / items}
            if items > 1
            {
                runPieces(items, func|ref bake, first, share, ref channels, ref isBaked, ref budgets|(item)
                {
                    budgets[item] = share
                    catch bake(first + item, ref budgets[item], ref channels[item])
                    {
                        return
                    }
                    isBaked[item] = true
                })
            }

            for item in items
            {
                if isBaked[item]
                {
                    .budget.values  -= share.values - budgets[item].values
                    .budget.repeats -= share.repeats - budgets[item].repeats
                }
                else
                {
                    channels[item].clear()
                    try bake(first + item, .budget, ref channels[item])
                }

                .addChannels(ref channels[item])
            }

            first += items
        }
    }

    // Moves baked channels to the clip.
    mtd addChannels(channels: *Array!{BakedChannel})
    {
        for ref channel in channels
        {
            .clip.channels.add({channel.target, channel.path, cast(u32, .clip.samplers.count)})
            .clip.samplers.add(#move channel.sampler)
        }
    }

    // Bakes the animated parts of model motion `index` to node channels.
    mtd const bakeModel(index: u64, budget: *BakeBudget, channels: *Array!{BakedChannel}) fail
    {
        let unscaled = Motion{rest: {1, 1, 1}}
        let motion   = ref .models[index]
        let entry    = ref .builder.models[motion.model]
        let node     = entry.node

        // A model that does not inherit the scale of its parent as usual follows it to correct it.
        var parentScale: *const Motion = ref unscaled
        var restScale = Vector3{1, 1, 1}
        if entry.parent != Missing and entry.transform.inherit != .Standard
        {
            restScale = .builder.models[entry.parent].transform.scale
            if let parent = .modelOf.tryFind(entry.parent)
            {
                parentScale = ref .models[parent.value].scale
            }
        }

        func poseAt(entry: *const ModelEntry, motion: *const ModelMotion, parentScale: Vector3, time: s64)->Transform3
        {
            return entry.transform.local(motion.translation.vectorAt(time),
                                         motion.rotation.rotationAt(time, entry.transform.order),
                                         motion.scale.scaleAt(time),
                                         parentScale)
        }

        // Turning or scaling around a pivot moves the node too.
        let rest = entry.transform.rest(restScale)
        var sources: Array!{Source}
        sources.add({ref motion.translation})
        if entry.transform.hasPivots()
        {
            sources.add({ref motion.rotation, CurveUse.Angle})
            sources.add({ref motion.scale})
        }

        try .bake(budget, channels, node, .Translation, sources, [rest.position.x, rest.position.y, rest.position.z], func|entry, motion|(time, values)
        {
            let position = poseAt(entry, motion, {1, 1, 1}, time).position
            values.add([position.x, position.y, position.z])
        })

        sources.clear()
        sources.add({ref motion.rotation, CurveUse.Angle})
        try .bake(budget, channels, node, .Rotation, sources, [rest.rotation.x, rest.rotation.y, rest.rotation.z, rest.rotation.w], func|entry, motion|(time, values)
        {
            let turn = entry.transform.localRotation(motion.rotation.rotationAt(time, entry.transform.order))
            values.add([turn.x, turn.y, turn.z, turn.w])
        })

        sources.clear()
        sources.add({ref motion.scale})
        sources.add({parentScale})
        let isFollowing = parentScale.isAnimated()
        if isFollowing or restScale.x != restScale.y or restScale.y != restScale.z
        {
            sources.add({ref motion.rotation, CurveUse.Angle})
        }

        try .bake(budget, channels, node, .Scale, sources, [rest.scale.x, rest.scale.y, rest.scale.z], func|entry, motion, parentScale, restScale, isFollowing|(time, values)
        {
            // Only a model that does not inherit the usual way needs the whole pose.
            let isAlone = entry.transform.inherit == .Standard
            let size    = isAlone ? motion.scale.scaleAt(time) : poseAt(entry, motion, isFollowing ? parentScale.scaleAt(time) : restScale, time).scale
            values.add([size.x, size.y, size.z])
        })
    }

    // Bakes the weights of morph placement `index` when its blend shapes are animated.
    mtd const bakeWeights(index: u64, budget: *BakeBudget, channels: *Array!{BakedChannel}) fail
    {
        let placement = ref .builder.morphs[index]
        var sources: Array!{Source}
        var rest:    Array!{f32}
        var motions: Array!{u32}     // Index in `weights` of each target, or `Missing` for one at rest.
        for target in placement.targets
        {
            rest.add(target.weightAt(ShapeTarget.restPercent(.graph, target.channel)))
            let animated = .weightOf.tryFind(target.channel)
            motions.add(animated ? animated.value : Missing)
            if animated
            {
                // The weights of shapes in between bend where the percentage passes one of them.
                let isBent = target.start != Swag.F64.NegInf or target.stop != Swag.F64.Inf
                sources.add({ref .weights[animated.value], isBent ? CurveUse.Weight : .Number})
            }
        }

        let all     = ref .weights
        let still   = ref rest
        let chosen  = ref motions
        let targets = ref placement.targets
        try .bake(budget, channels, placement.node, .Weights, sources, rest.toSlice(), func|all, still, chosen, targets|(time, values)
        {
            for motion, index in deref chosen
            {
                values.add(motion == Missing ? still[index] : targets[index].weightAt(all[motion].vectorAt(time).x))
            }
        })
    }

    // Bakes the visibility of nodes, and the values of the materials, lights and cameras.
    mtd bakeObjects() fail
    {
        for ref entry in .objects
        {
            try checkImportCancellation("FBX")
            var sources:  Array!{Source}
            var channels: Array!{BakedChannel}
            for ref property in entry.properties where property.motion.isAnimated()
            {
                sources.add({ref property.motion})
            }

            if sources.isEmpty()
            {
                continue
            }

            switch .graph.objects[entry.object].kind
            {
            case .Model:     try .bakeVisibility(entry, sources, ref channels)
            case .Material:  try .bakeMaterial(entry, ref sources, ref channels)
            case .Attribute: try .bakeAttribute(entry, ref sources, ref channels)
            default:         break
            }

            .addChannels(ref channels)
        }
    }

    mtd bakeVisibility(entry: *const ObjectMotion, sources: Array!{Source}, channels: *Array!{BakedChannel}) fail
    {
        let model = ref .builder.models[.builder.modelOf[entry.object]]
        if model.isHidden
        {
            return
        }

        let motion = sources[0].motion
        var baked  = try .sample(.budget, sources, 1, func|motion|(time, values) { values.add(motion.vectorAt(time).x != 0 ? 1 : 0) })
        baked.sampler.interpolation = .Step
        let rest = .builder.scene.nodes[model.node].visible ? 1_f32 : 0
        addChannel(.budget, channels, model.node, .Visibility, #move baked, [rest])
    }

    // Bakes the values that material object `entry` gives to every scene material made from it.
    mtd bakeMaterial(entry: *const ObjectMotion, sources: *Array!{Source}, channels: *Array!{BakedChannel}) fail
    {
        let library = ref .builder.materials
        let known   = library.lookup.tryFind(entry.object)
        if not known
        {
            return
        }

        // Factors multiply, and a roughness is not in proportion to its highlight.
        let isBent = sources.count > 1 or Utf8.startsWith(entry.properties[0].name, "Shininess")
        for ref source in sources where isBent
        {
            source.use = .Weight
        }

        let source = ref library.entries[known.value]
        let scene  = .builder.scene
        for textured in [false, true]
        {
            var targets: Array!{u32}
            for variant in source.variants where variant.textured == textured
            {
                targets.add(variant.index)
            }

            if targets.isEmpty()
            {
                continue
            }

            var material = scene.materials[targets[0]]
            let work     = ref material
            let graph    = .graph
            let baked    = try .sample(.budget, deref sources, numberCount(MaterialPaths), func|entry, library, source, work, graph, textured|(time, values)
            {
                var animated: Array!{AnimatedValue}
                library.setNumbers(source, readerAt(graph, entry, time, ref animated), work, textured)
                for path in MaterialPaths
                {
                    values.add(materialNumbers(work, path, .BaseColor)[0 until path.components()])
                }
            })

            for target in targets
            {
                // A surface that clears during the clip blends from the start.
                let material = ref scene.materials[target]
                for index in baked.sampler.times.count where baked.sampler.values[index * baked.sampler.components + 3] < 1
                {
                    material.alphaMode = .Blend
                    break
                }

                var first: u32
                for path in MaterialPaths
                {
                    let count = path.components()
                    addPart(.budget, channels, target, path, ref baked.sampler, first, materialNumbers(material, path, .BaseColor)[0 until count])
                    first += count
                }
            }
        }
    }

    // Bakes the values that light or camera object `entry` gives to every light or camera made
    // from it.
    mtd bakeAttribute(entry: *const ObjectMotion, sources: *Array!{Source}, channels: *Array!{BakedChannel}) fail
    {
        let builder = .builder
        let known   = builder.placed.tryFind(entry.object)
        if not known
        {
            return
        }

        // A field of view is not in proportion to the length of the lens.
        let graph   = .graph
        let isLight = graph.classOf(entry.object) == "Light"
        for ref source in sources where not isLight
        {
            source.use = .Weight
        }

        let paths = isLight ? LightPaths : CameraPaths
        let baked = try .sample(.budget, deref sources, numberCount(paths), func|builder, entry, graph, isLight, paths|(time, values)
        {
            var animated: Array!{AnimatedValue}
            var light:    Light
            var camera:   Camera
            let reader = readerAt(graph, entry, time, ref animated)
            if isLight
            {
                light = builder.lightOf(reader)
            }
            else
            {
                camera = builder.cameraOf(reader)
            }

            for path in paths
            {
                let numbers = isLight ? lightNumbers(ref light, path) : cameraNumbers(ref camera, path)
                values.add(numbers[0 until path.components()])
            }
        })

        for target in known.value
        {
            var first: u32
            for path in paths
            {
                let count = path.components()
                let rest  = isLight ? lightNumbers(ref builder.scene.lights[target], path) :
                            cameraNumbers(ref builder.scene.cameras[target], path)

                // The size of an area light belongs to the model that places it.
                let factor = path == .LightIntensity ? builder.scene.lights[target].luminancePerCandela() : 1
                addPart(.budget, channels, target, path, ref baked.sampler, first, rest[0 until count], factor)
                first += count
            }
        }
    }

    // Returns how many numbers the properties `paths` take together.
    func numberCount(paths: [..] const AnimationPath)->u32
    {
        var result: u32
        for path in paths
        {
            result += path.components()
        }

        return result
    }

    // Returns a reader of the object of `entry` as it is at `time`, whose curves write `values`.
    func readerAt(graph: *const ObjectGraph, entry: *const ObjectMotion, time: s64, values: *Array!{AnimatedValue})->PropertyReader
    {
        for ref property in entry.properties where property.motion.isAnimated()
        {
            values.add({property.name, property.motion.vectorAt(time), property.isVector})
        }

        return {graph, entry.object, values.toSlice()}
    }

    // Samples `components` numbers where the curves of `sources` need it. Motions without a curve
    // give no keyframe.
    mtd const sample(budget: *BakeBudget, sources: Array!{Source}, components: u32, evaluate: func||(s64, *Array!{f32}))->Baked fail
    {
        // Merge the keys of every curve inside the clip. The curves of a property mostly share their
        // times, so the same ones are listed once.
        func addTimes(curve: *const Curve, keys: *Array!{s64}, start, stop: s64, budget: *BakeBudget) fail
        {
            let first = keys.count
            try curve.addTimes(keys, start, stop, ref budget.repeats)
            let count = keys.count - first
            if count <= first and keys.toSlice()[first to ] == keys.toSlice()[first - count until first]
            {
                keys.resize(first)
            }
        }

        var keys:       Array!{s64}
        var trackCount: u64
        keys.add(.start)
        for source in sources
        {
            trackCount += source.motion.tracks.count
            for ref track in source.motion.tracks
            {
                for ref curve in track.curves
                {
                    try addTimes(curve, ref keys, .start, .stop, budget)
                }

                let layer = unwrap track.layer
                if not layer.base
                {
                    try addTimes(ref layer.curve, ref keys, .start, .stop, budget)
                }
            }
        }

        var result: #returntype
        if not trackCount
        {
            return result
        }

        keys.add(.stop)
        for index in 1 until keys.count where keys[index] < keys[index - 1]
        {
            keys.sort()
            break
        }

        let sampler = ref result.sampler
        sampler.components = components
        for key, index in keys
        {
            if index and key == keys[index - 1]
            {
                continue
            }

            // Cut the span before this key where a curve bends or turns.
            let previous = index ? keys[index - 1] : key
            var pieces   = 1_f64
            for source in sources
            {
                for ref track in source.motion.tracks where index != 0
                {
                    for ref curve in track.curves where not curve.keys.isEmpty()
                    {
                        pieces = Math.max(pieces, curve.piecesBetween(previous, key, source.use))
                    }

                    let layer = unwrap track.layer
                    if not layer.base and not layer.curve.keys.isEmpty()
                    {
                        pieces = Math.max(pieces, layer.curve.piecesBetween(previous, key, .Weight))
                    }
                }
            }

            let count = cast(s64, Math.min(pieces, MaxPieces))
            let size  = cast(u64, count) * (components + trackCount)
            try budget.charge(size)
            result.cost += size
            for piece in 1 to count
            {
                // Times closer than an `f32` tells apart still have to increase.
                let time  = previous + (key - previous) / count * piece + (key - previous) % count * piece / count
                var stamp = cast(f32, seconds(.start, time))
                if not sampler.times.isEmpty() and stamp <= sampler.times.back()
                {
                    let last = sampler.times.back()
                    stamp = last > 0 ? cast #bit(f32, cast #bit(u32, last) + 1) : Swag.F32.MinNormal
                }

                sampler.times.add(stamp)
                evaluate(time, ref sampler.values)
            }
        }

        return result
    }

    // Samples a node property, and adds it to `channels` unless the property stays at `rest`.
    mtd const bake(budget: *BakeBudget, channels: *Array!{BakedChannel}, node: u32, path: AnimationPath, sources: Array!{Source}, rest: [..] const f32, evaluate: func||(s64, *Array!{f32})) fail
    {
        addChannel(budget, channels, node, path, try .sample(budget, sources, cast(u32, rest.count), evaluate), rest)
    }

    // Adds the numbers of `sampler` from `first` on, as many as `rest` holds, multiplied by `factor`,
    // as a channel.
    func addPart(budget: *BakeBudget, channels: *Array!{BakedChannel}, target: u32, path: AnimationPath, sampler: *const AnimationSampler, first: u32, rest: [..] const f32, factor = 1_f32)
    {
        if sampler.times.isEmpty()
        {
            return
        }

        var part = Baked{{times: sampler.times, components: cast(u32, rest.count)}}
        part.sampler.values.reserve(sampler.times.count * rest.count)
        for index in sampler.times.count
        {
            for value in sampler.values.toSlice()[index * sampler.components + first until (index * sampler.components + first + rest.count)]
            {
                part.sampler.values.add(value * factor)
            }
        }

        addChannel(budget, channels, target, path, #move part, rest)
    }

    // Adds `baked` to `channels` as property `path` of object `target`, unless it stays at `rest`.
    func addChannel(budget: *BakeBudget, channels: *Array!{BakedChannel}, target: u32, path: AnimationPath, baked: #move Baked, rest: [..] const f32)
    {
        let sampler = ref baked.sampler

        // A property that never changes needs one key, or none at rest.
        var isConstant = true
        var isRest     = true
        for value, index in sampler.values
        {
            isConstant = isConstant and value == sampler.values[index % rest.count]
            isRest     = isRest and value == rest[index % rest.count]
        }

        if isRest
        {
            budget.values += baked.cost
            return
        }

        if isConstant
        {
            budget.values += baked.cost
            sampler.times.resize(1)
            sampler.values.resize(rest.count)
        }

        channels.add({target, path, #move deref sampler})
    }
}
