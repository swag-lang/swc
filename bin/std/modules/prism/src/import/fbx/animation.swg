#global namespace Fbx

using Core, Core.Math

// Numbers in all the baked keyframes of a scene.
private const MaxBakedValues = 64 * 1024 * 1024_u64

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

// Converts one animation stack to a clip.
#[Swag.NoCopy]
private struct ClipBuilder
{
    builder:   *const SceneBuilder
    graph:     *const ObjectGraph
    remaining: *u64     // Numbers the clips of the scene may still hold.
    repeats:   *u64     // Keys the repetitions of curves may still add to the scene.
    layers:    Array!{LayerBlend}
    models:    Array!{ModelMotion}
    modelOf:   HashTable!{u32, u32}     // Index in `models` of each animated model.
    weights:   Array!{Motion}
    weightOf:  HashTable!{u32, u32}     // Index in `weights` of each animated blend shape channel.
    start:     s64
    stop:      s64
    clip:      Animation
}

// Converts every animation stack of the document. A stack that moves nothing gives no clip.
func buildAnimations(builder: *const SceneBuilder)->Array!{Animation} fail
{
    var result: #returntype
    var remaining = MaxBakedValues
    var repeats   = MaxRepeatedKeys
    for ref object, index in builder.graph.objects where object.kind == .Stack
    {
        try checkImportCancellation("FBX")
        var clip = ClipBuilder{builder: builder, graph: builder.graph, remaining: ref remaining, repeats: ref repeats}
        try clip.readStack(cast(u32, index))
        try clip.bakeModels()
        try clip.bakeWeights()
        if not clip.clip.channels.isEmpty()
        {
            result.add(#move clip.clip)
        }
    }

    return result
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
        for layer in graph.childrenOf(stack) where graph.objects[layer.object].kind == .Layer
        {
            if graph.integerProperty(layer.object, "Mute", 0)
            {
                continue
            }

            try .addLayer(layer.object)
        }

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
        }
    }

    // Reads `layer` as the next layer of the stack, with the curve of its share when it has one.
    mtd addLayer(layer: u32) fail
    {
        let graph = .graph
        let blend = graph.integerProperty(layer, "BlendMode", 0)
        with var result: LayerBlend
        {
            .object   = layer
            .percent  = graph.realProperty(layer, "Weight", 100)
            .base     = me.layers.isEmpty()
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
            result = try Curve.read(graph, link.object)
            break
        }

        try .charge(result.keys.count + 1)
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

    // Takes `count` numbers from what the clips of the scene may still hold.
    mtd charge(count: u64) fail
    {
        if count > deref .remaining
        {
            fail limitError("FBX animations exceed the limit of % baked values", MaxBakedValues)
        }

        deref .remaining -= count
    }

    // Reads curve node `node` as the next track of the property `target` names.
    mtd addTrack(node: u32, target: Link, track: #move Track) fail
    {
        let graph = .graph
        let layer = track.layer!.object
        var motion:     maybe *Motion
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
            return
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

    // Bakes the animated parts of every model to node channels.
    mtd bakeModels() fail
    {
        let unscaled = Motion{rest: {1, 1, 1}}
        for ref motion in .models
        {
            try checkImportCancellation("FBX")
            let entry = ref .builder.models[motion.model]
            let node  = entry.node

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

            try .bake(node, .Translation, sources, [rest.position.x, rest.position.y, rest.position.z], func|entry, motion|(time, values)
            {
                let position = poseAt(entry, motion, {1, 1, 1}, time).position
                values.add([position.x, position.y, position.z])
            })

            sources.clear()
            sources.add({ref motion.rotation, CurveUse.Angle})
            try .bake(node, .Rotation, sources, [rest.rotation.x, rest.rotation.y, rest.rotation.z, rest.rotation.w], func|entry, motion|(time, values)
            {
                let turn = poseAt(entry, motion, {1, 1, 1}, time).rotation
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

            try .bake(node, .Scale, sources, [rest.scale.x, rest.scale.y, rest.scale.z], func|entry, motion, parentScale, restScale, isFollowing|(time, values)
            {
                let size = poseAt(entry, motion, isFollowing ? parentScale.scaleAt(time) : restScale, time).scale
                values.add([size.x, size.y, size.z])
            })
        }
    }

    // Bakes the weights of every mesh whose blend shapes are animated.
    mtd bakeWeights() fail
    {
        for ref placement in .builder.morphs
        {
            try checkImportCancellation("FBX")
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
            try .bake(placement.node, .Weights, sources, rest.toSlice(), func|all, still, chosen, targets|(time, values)
            {
                for motion, index in deref chosen
                {
                    values.add(motion == Missing ? still[index] : targets[index].weightAt(all[motion].vectorAt(time).x))
                }
            })
        }
    }

    // Samples a node property where its curves need it, and adds the channel unless the property
    // stays at `rest`.
    mtd bake(node: u32, path: AnimationPath, sources: Array!{Source}, rest: [..] const f32, evaluate: func||(s64, *Array!{f32})) fail
    {
        // Merge the keys of every curve inside the clip.
        var keys:       Array!{s64}
        var trackCount: u64
        for source in sources
        {
            trackCount += source.motion.tracks.count
            for ref track in source.motion.tracks
            {
                for ref curve in track.curves
                {
                    try curve.addTimes(ref keys, .start, .stop, .repeats)
                }

                let layer = unwrap track.layer
                if not layer.base
                {
                    try layer.curve.addTimes(ref keys, .start, .stop, .repeats)
                }
            }
        }

        if not trackCount
        {
            return
        }

        keys.add(.start)
        keys.add(.stop)
        keys.sort()

        with var sampler: AnimationSampler
        {
            .components = cast(u32, rest.count)
        }

        var used = 0_u64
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
            let size  = cast(u64, count) * (rest.count + trackCount)
            try .charge(size)
            used += size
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
            deref .remaining += used
            return
        }

        if isConstant
        {
            deref .remaining += used
            sampler.times.resize(1)
            sampler.values.resize(rest.count)
        }

        .clip.channels.add({node, path, cast(u32, .clip.samplers.count)})
        .clip.samplers.add(#move sampler)
    }
}
