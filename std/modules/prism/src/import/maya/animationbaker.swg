#global namespace Maya

using Core, Core.Math, Core.Errors

private const MaxAnimationValues      = 64 * 1024 * 1024_u64
private const MaxSegmentPieces        = 4096_u32
private const MaxTransformStepDegrees = 45_f64
private const SplinePieces            = 8_u32
private const MaxConversionDepth      = 16

private struct CurveSource
{
    curve:  u32 = Missing
    factor: f64 = 1
}

private struct NodeCurves
{
    sources: [cast(u32, MotionSlot.Count)] CurveSource
}

private struct SampledTransform
{
    translation: Vector3
    rotation:    Quaternion
    scale:       Vector3
}

// A sheared or compensated node plays through two nodes, one above the other.
private const MaxStages = 2

// The inverse scale of a joint follows its three own values and six other transform curves.
private const BakedCurveCount = TransformCurveCount + 3

private struct StagePoses
{
    items: [MaxStages] SampledTransform
    count: u32 = 1
}

// Builds the Maya timeline from the curves driving emitted nodes and views.
struct AnimationBaker
{
    store:    *const AnimationStore
    document: *Document
    scene:    *Scene
    zUp:      bool
    maxNodes: u64

    private
    {
        curves:          Array!{PreparedCurve}
        nodes:           HashTable!{u32, NodeCurves}
        converted:       HashTable!{u32, Plug}
        weightCurves:    HashTable!{string, CurveSource}     // By the plug driving a blend shape weight.
        parents:         Array!{u32}     // Parent of each scene node, built by the first wrap.
        clip:            Animation
        start:           f64 = Swag.F64.Max
        stop:            f64 = -Swag.F64.Max
        remainingValues: u64 = MaxAnimationValues
    }
}

impl AnimationBaker
{
    mtd build(output: [..] const u32) fail
    {
        try .gather(output)
        if .nodes.isEmpty() and .weightCurves.isEmpty()
        {
            return
        }

        if not Math.isFinite(cast(f32, .stop - .start))
        {
            fail InvalidFormatError{"Maya animation duration exceeds the finite range"}
        }

        .clip.name = "Maya Timeline"
        for target, source in output where target != Missing
        {
            if let morph = .document.skinStore.morph(.document.sourceNode(cast(u32, source)))
            {
                try .bakeWeights(morph, target)
            }

            let item = .nodes.tryFind(.document.sourceNode(cast(u32, source)))
            if not item
            {
                continue
            }

            try checkImportCancellation("Maya animation")
            try .bakeNode(cast(u32, source), target, ref item.value)
        }

        if not .clip.channels.isEmpty()
        {
            .scene.animations.add(#move .clip)
        }
    }

    private mtd gather(output: [..] const u32) fail
    {
        let document    = .document
        let store       = .store
        let connections = ref document.materialGraph.connections
        .curves.resize(store.items.count)
        var read: Array!{bool}
        read.resize(store.items.count)
        for ref connection in connections
        {
            let destination = store.find(connection.destination.node)
            let input       = connection.destination.attribute
            if destination != Missing and
               store.items[destination].kind == .Conversion and
               (input == "i" or input == "input")
            {
                discard .converted.add(destination, connection.source)
            }
        }

        for ref connection in connections
        {
            let slot = slotOf(connection.destination.attribute)
            if slot == .Count
            {
                continue
            }

            let node = document.findNode(connection.destination.node)
            if node == Missing or (output[node] == Missing and not document.dag.aliases.contains(node))
            {
                continue
            }

            let source = .sourceOf(connection.source)
            if source.curve == Missing
            {
                continue
            }

            if not read[source.curve]
            {
                let original = ref store.items[source.curve]
                let scale    = original.kind == .Distance ? 0.01 / document.meters :
                               original.kind == .Angle ? Math.toDegrees(1_f64) / document.degrees : 1
                .curves[source.curve] = try original.prepare(store.secondsPerUnit, scale)
                read[source.curve]    = true
            }

            if not .curves[source.curve].keys.isEmpty()
            {
                .nodes.findOrAdd(node).value.sources[cast(u32, slot)] = source
            }
        }

        // An animated scale moves the joints that compensate it, with or without curves of their own.
        for target, source in output where target != Missing
        {
            let placement = ref .document.nodes[.document.sourceNode(cast(u32, source))].placement
            if placement.scaleSource == Missing or not placement.compensates or not placement.canCompensate()
            {
                continue
            }

            let feed = .nodes.tryFind(placement.scaleSource)
            if feed and hasSources(feed.value.sources[cast(u32, MotionSlot.ScaleX) until TransformCurveCount])
            {
                discard .nodes.findOrAdd(.document.sourceNode(cast(u32, source)))
            }
        }

        for target, source in output where target != Missing
        {
            let morph = document.skinStore.morph(document.sourceNode(cast(u32, source)))
            if not morph
            {
                continue
            }

            for ref channel in morph.channels where channel.driver.node.count
            {
                let feed = .sourceOf(channel.driver)
                if feed.curve == Missing
                {
                    continue
                }

                if not read[feed.curve]
                {
                    .curves[feed.curve] = try store.items[feed.curve].prepare(store.secondsPerUnit, 1)
                    read[feed.curve]    = true
                }

                if not .curves[feed.curve].keys.isEmpty()
                {
                    discard .weightCurves.add(channel.driver.node, feed)
                }
            }
        }

        for _, item in .nodes
        {
            for source in item.sources where source.curve != Missing
            {
                .extend(source.curve)
            }
        }

        for _, source in .weightCurves
        {
            .extend(source.curve)
        }
    }

    private mtd extend(curve: u32)
    {
        let keys = ref .curves[curve].keys
        .start = Math.min(.start, keys.front().time)
        .stop  = Math.max(.stop, keys.back().time)
    }

    // Plays the blend shape weights of one mesh node. A time is also set where a weight passes an
    // in-between, so that the linear samples follow the two shapes around it.
    private mtd bakeWeights(morph: *const MorphBinding, target: u32) fail
    {
        var sources: Array!{CurveSource}
        var feeds:   Array!{u32}     // Index in `sources` of each channel, or `Missing` for one at rest.
        for ref channel in morph.channels
        {
            var feed = Missing
            if let found = .weightCurves.tryFind(channel.driver.node)
            {
                feed = cast(u32, sources.count)
                sources.add(found.value)
            }

            feeds.add(feed)
        }

        if sources.isEmpty()
        {
            return
        }

        var times = try .schedule(sources.toSlice(), 0, false)
        let count = times.count
        for ref channel, index in morph.channels where feeds[index] != Missing
        {
            // A shape without in-between is linear over the whole weight range.
            if channel.shape.lower == 0 and channel.shape.upper == channel.shape.full
            {
                continue
            }

            let source = sources[feeds[index]]
            let bends  = [channel.shape.lower, channel.shape.full, channel.shape.upper]
            for at in 1 until count
            {
                let before = .curves[source.curve].sample(times[at - 1]) * source.factor
                let after  = .curves[source.curve].sample(times[at]) * source.factor
                for bend in bends where (bend - before) * (bend - after) < 0
                {
                    times.add(times[at - 1] + (times[at] - times[at - 1]) * (bend - before) / (after - before))
                }
            }
        }

        times.sort()
        var sampler = AnimationSampler{components: cast(u32, morph.channels.count)}
        for time, index in times
        {
            if index % 4096 == 0
            {
                try checkImportCancellation("Maya animation")
            }

            if sampler.values.count + morph.channels.count > .remainingValues
            {
                fail limitError("Maya animation exceeds the limit of % baked values", MaxAnimationValues)
            }

            if not .addTime(ref sampler, time)
            {
                continue
            }

            for ref channel, at in morph.channels
            {
                if feeds[at] == Missing
                {
                    sampler.values.add(morph.weights[at])
                    continue
                }

                let source = sources[feeds[at]]
                sampler.values.add(channel.shape.at(.curves[source.curve].sample(time) * source.factor))
            }
        }

        try .addChannel(target, .Weights, #move sampler)
    }

    private mtd const sourceOf(plug: Plug)->CurveSource
    {
        var current = plug
        var factor  = 1_f64
        for _ in MaxConversionDepth
        {
            if current.attribute != "o" and current.attribute != "output"
            {
                return {}
            }

            let node = .store.find(current.node)
            if node == Missing
            {
                return {}
            }

            let item = ref .store.items[node]
            if item.kind != .Conversion
            {
                return {node, factor}
            }

            factor *= item.factor
            if not Math.isFinite(factor)
            {
                return {}
            }

            current = .converted.getOrDefault(node, {})
        }

        return {}
    }

    private mtd bakeNode(index, target: u32, motion: *const NodeCurves) fail
    {
        let source = ref .document.nodes[index]
        var transform: [BakedCurveCount] CurveSource
        for slot in TransformCurveCount
        {
            transform[slot] = motion.sources[slot]
        }

        let placement = ref source.placement
        if placement.scaleSource != Missing and placement.compensates and placement.canCompensate()
        {
            if let feed = .nodes.tryFind(placement.scaleSource)
            {
                for axis in 3
                {
                    transform[TransformCurveCount + axis] = feed.value.sources[cast(u32, MotionSlot.ScaleX) + axis]
                }
            }
        }

        if hasSources(transform)
        {
            let root = source.parent == Missing or not placement.inherits
            try .bakeTransform(placement, target, transform, .zUp and root)
        }

        let visibility = motion.sources[cast(u32, MotionSlot.Visibility)]
        if visibility.curve != Missing
        {
            let times   = try .schedule([visibility], 0, true)
            var sampler = AnimationSampler{components: 1, interpolation: .Step}
            for time in times where .addTime(ref sampler, time)
            {
                sampler.values.add(.curves[visibility.curve].sample(time, stepOnly: true) * visibility.factor != 0 ? 1 : 0)
            }

            try .addChannel(target, .Visibility, #move sampler)
        }

        let node = ref .scene.nodes[target]
        if node.camera != NoCamera
        {
            let view   = ref .document.views[source.view]
            let camera = ref .scene.cameras[node.camera]
            if camera.kind == .Perspective
            {
                try .bakeScalar(motion.sources[cast(u32, MotionSlot.FocalLength)], node.camera, .VerticalFov, 1, view)
            }

            try .bakeScalar(motion.sources[cast(u32, MotionSlot.NearPlane)], node.camera, .NearPlane, .document.meters)
            try .bakeScalar(motion.sources[cast(u32, MotionSlot.FarPlane)], node.camera, .FarPlane, .document.meters)
        }

        if node.light != NoLight
        {
            try .bakeScalar(motion.sources[cast(u32, MotionSlot.LightIntensity)], node.light, .LightIntensity, 1)
        }
    }

    // Plays the local transform of a node. A shear between the scale and the rotation, or the
    // inverse of an uneven parent scale after the rotation, does not fit one translation, rotation
    // and scale: a second node above the first holds the rest. The offset parent matrix never
    // moves, and stays above them as a matrix.
    private mtd bakeTransform(placement: *const Placement, target: u32, sources: [..] const CurveSource, zUp: bool) fail
    {
        let meters  = .document.meters
        let degrees = .document.degrees
        let times   = try .schedule(sources, degrees, false)
        let offset  = placement.hasOffset and placement.inherits
        let up      = zUp ? Quaternion.fromAxisAngle(Vector3.UnitX, -Math.ConstF32.Pi / 2) : Quaternion.Identity
        let turn    = offset ? Quaternion.Identity : up
        let split   = splitShear(placement.shear)

        var uneven = false
        for time in times
        {
            let inverse = try .vectorAt(placement.inverseScale, sources[TransformCurveCount until BakedCurveCount], time)
            let factors = placement.compensation(inverse)
            uneven = uneven or factors.x != factors.y or factors.x != factors.z
        }

        let rest = try stagePoses(placement, placement.inverseScale, ref split, uneven, meters, degrees, turn)
        var stages: [MaxStages] u32
        stages[0] = target
        for stage in 1 until rest.count
        {
            stages[stage] = try .wrap(stages[stage - 1], {})
        }

        for stage in rest.count
        {
            let node = ref .scene.nodes[stages[stage]]
            node.hasMatrix   = false
            node.translation = rest.items[stage].translation
            node.rotation    = rest.items[stage].rotation
            node.scale       = rest.items[stage].scale
        }

        if offset
        {
            var matrix = try placement.offsetMatrix(meters)
            if zUp
            {
                matrix = matrix.multiplied(up.toMatrix4x4())
            }

            discard try .wrap(stages[rest.count - 1], {hasMatrix: true, matrix: matrix})
        }

        var position, rotation, scale: [MaxStages] AnimationSampler
        var previous: [MaxStages] Quaternion
        var positionChanged, rotationChanged, scaleChanged: [MaxStages] bool
        for stage in MaxStages
        {
            position[stage].components = 3
            rotation[stage].components = 4
            scale[stage].components    = 3
            previous[stage]            = rest.items[stage].rotation
        }

        for time, index in times
        {
            if index % 4096 == 0
            {
                try checkImportCancellation("Maya animation")
            }

            if not .addTime(ref position[0], time)
            {
                continue
            }

            var pose = deref placement
            pose.translation = try .vectorAt(pose.translation, sources[until 3], time)
            pose.rotation    = try .vectorAt(pose.rotation, sources[3 until 6], time)
            pose.scale       = try .vectorAt(pose.scale, sources[6 until 9], time)
            let inverse = try .vectorAt(pose.inverseScale, sources[TransformCurveCount until BakedCurveCount], time)
            let local   = try stagePoses(ref pose, inverse, ref split, uneven, meters, degrees, turn)
            let stamp   = position[0].times.back()
            for stage in local.count
            {
                let item = ref local.items[stage]
                let spin = item.rotation
                let sign = previous[stage].dot(spin) < 0 ? -1_f32 : 1_f32
                if stage != 0
                {
                    position[stage].times.add(stamp)
                }

                rotation[stage].times.add(stamp)
                scale[stage].times.add(stamp)
                position[stage].values.add([item.translation.x, item.translation.y, item.translation.z])
                rotation[stage].values.add([spin.x * sign, spin.y * sign, spin.z * sign, spin.w * sign])
                scale[stage].values.add([item.scale.x, item.scale.y, item.scale.z])
                previous[stage] = {spin.x * sign, spin.y * sign, spin.z * sign, spin.w * sign}

                positionChanged[stage] = positionChanged[stage] or item.translation != rest.items[stage].translation
                rotationChanged[stage] = rotationChanged[stage] or spin != rest.items[stage].rotation
                scaleChanged[stage]    = scaleChanged[stage] or item.scale != rest.items[stage].scale
            }
        }

        for stage in rest.count
        {
            if positionChanged[stage]
            {
                try .addChannel(stages[stage], .Translation, #move position[stage])
            }

            if rotationChanged[stage]
            {
                try .addChannel(stages[stage], .Rotation, #move rotation[stage])
            }

            if scaleChanged[stage]
            {
                try .addChannel(stages[stage], .Scale, #move scale[stage])
            }
        }
    }

    // Puts `outer` in the place of the node `inner`, which becomes its child.
    private mtd wrap(inner: u32, outer: #move Node)->u32 fail
    {
        let scene = .scene
        if scene.nodes.count >= Math.min(.maxNodes, Swag.U32.Max)
        {
            fail limitError("Maya scene exceeds the limit of % nodes", .maxNodes)
        }

        if .parents.isEmpty()
        {
            .parents.resize(scene.nodes.count)
            .parents.fill(Missing)
            for ref node, index in scene.nodes
            {
                for child in node.children
                {
                    .parents[child] = cast(u32, index)
                }
            }
        }

        let index    = cast(u32, scene.nodes.count)
        let parent   = .parents[inner]
        var siblings = parent == Missing ? ref scene.roots : ref scene.nodes[parent].children
        for ref sibling in siblings
        {
            if deref sibling == inner
            {
                deref sibling = index
            }
        }

        outer.children.add(inner)
        scene.nodes.add(#move outer)
        .parents.add(parent)
        .parents[inner] = index
        return index
    }

    private mtd const vectorAt(rest: Vector3, sources: [..] const CurveSource, time: f64)->Vector3 fail
    {
        var values = [rest.x, rest.y, rest.z]
        for source, index in sources where source.curve != Missing
        {
            let raw       = .curves[source.curve].sample(time) * source.factor
            let converted = cast(f32, raw)
            if not Math.isFinite(converted)
            {
                fail InvalidFormatError{"Maya animation transform exceeds the finite range"}
            }

            values[index] = converted
        }

        return {values[0], values[1], values[2]}
    }

    private mtd bakeScalar(source: CurveSource, target: u32, path: AnimationPath, factor: f64, view: maybe *const ViewNode = null) fail
    {
        if source.curve == Missing
        {
            return
        }

        let times   = try .schedule([source], 0, false)
        var sampler = AnimationSampler{components: 1}
        for time in times where .addTime(ref sampler, time)
        {
            let raw   = .curves[source.curve].sample(time) * source.factor * factor
            let value = view ? view.focalFov(cast(f32, raw)) : cast(f32, raw)
            if not Math.isFinite(value)
            {
                fail InvalidFormatError{"Maya animated property exceeds the finite range"}
            }

            sampler.values.add(Math.max(value, path == .NearPlane or path == .FarPlane ? 1e-5_f32 : 0_f32))
        }

        try .addChannel(target, path, #move sampler)
    }

    // Adds original keys, samples spline spans and long Euler turns, and brackets held jumps.
    private mtd const schedule(sources: [..] const CurveSource, degrees: f32, stepped: bool)->Array!{f64} fail
    {
        var times: #returntype
        times.add(.start)
        times.add(.stop)
        let limit = .remainingValues / (sources.count == BakedCurveCount ? 10 : 1) + 2
        for source, slot in sources where source.curve != Missing
        {
            let curve = ref .curves[source.curve]
            let keys  = ref curve.keys
            for key, index in keys
            {
                if index % 4096 == 0
                {
                    try checkImportCancellation("Maya animation")
                }

                times.add(key.time)
                if index + 1 == keys.count or stepped
                {
                    if times.count > limit
                    {
                        fail limitError("Maya animation exceeds the limit of % baked values", MaxAnimationValues)
                    }

                    continue
                }

                let next = keys[index + 1]
                let span = next.time - key.time
                let mode = curve.outType(index)
                if mode == TangentStep or mode == TangentStepNext
                {
                    let epsilon = Math.min(span / 1000, 1e-5)
                    times.add(mode == TangentStep ? next.time - epsilon : key.time + epsilon)
                }
                else
                {
                    // The inverse of a scale is not linear in time, even between linear keys.
                    var pieces = curve.curvedSegment(index) or slot >= TransformCurveCount ? SplinePieces : 1
                    if degrees != 0 and slot >= 3 and slot < 6
                    {
                        let angle = Math.abs((next.value - key.value) * cast(f64, degrees) * source.factor)
                        let turns = Math.min(Math.ceil(angle / MaxTransformStepDegrees), MaxSegmentPieces)
                        pieces = Math.max(pieces, cast(u32, turns))
                    }

                    if times.count + pieces > limit
                    {
                        fail limitError("Maya animation exceeds the limit of % baked values", MaxAnimationValues)
                    }

                    for part in 1 until pieces
                    {
                        times.add(key.time + span * cast(f64, part) / pieces)
                    }
                }
            }
        }

        times.sort()
        return times
    }

    private mtd const addTime(sampler: *AnimationSampler, time: f64)->bool
    {
        let relative = cast(f32, time - .start)
        if not Math.isFinite(relative) or
           (not sampler.times.isEmpty() and relative <= sampler.times.back())
        {
            return false
        }

        sampler.times.add(relative)
        return true
    }

    private mtd addChannel(target: u32, path: AnimationPath, sampler: #move AnimationSampler) fail
    {
        if sampler.times.isEmpty()
        {
            return
        }

        if sampler.values.count > .remainingValues
        {
            fail limitError("Maya animation exceeds the limit of % baked values", MaxAnimationValues)
        }

        .remainingValues -= sampler.values.count
        .clip.channels.add({target, path, cast(u32, .clip.samplers.count)})
        .clip.samplers.add(#move sampler)
    }
}

private func hasSources(sources: [..] const CurveSource)->bool
{
    for source in sources where source.curve != Missing
    {
        return true
    }

    return false
}

// The translation, rotation and scale of the one or two nodes that place a point like `placement`,
// the first one applying first. `up` turns the last one.
private func stagePoses(placement: *const Placement, inverseScale: Vector3, split: *const struct {first: Quaternion, scale: Vector3, second: Quaternion},
                        uneven: bool, meters, degrees: f32, up: Quaternion)->StagePoses fail
{
    let turn    = placement.rotationOf(degrees)
    let factors = placement.compensation(inverseScale)
    let pivot   = placement.scalePivot * meters
    let start   = Vector3{-pivot.x * placement.scale.x, -pivot.y * placement.scale.y, -pivot.z * placement.scale.z}
    let middle  = (placement.scalePivot + placement.scalePivotMove - placement.rotatePivot) * meters
    let end     = (placement.rotatePivot + placement.rotatePivotMove + placement.translation) * meters
    var result: StagePoses
    if not placement.shear.isZero()
    {
        result.count    = 2
        result.items[0] = {split.first.rotate(start), split.first, placement.scale}
        result.items[1] = {turn.rotate(middle) + end, turn.multiply(split.second).normalized(), split.scale}
    }
    else if uneven
    {
        result.count    = 2
        result.items[0] = {turn.rotate(start + middle), turn, placement.scale}
        result.items[1] = {end, Quaternion.Identity, factors}
    }
    else
    {
        result.items[0] = {turn.rotate(start + middle) * factors.x + end, turn, placement.scale * factors.x}
    }

    let last = ref result.items[result.count - 1]
    last.translation = up.rotate(last.translation)
    last.rotation    = up.multiply(last.rotation).normalized()
    for stage in result.count
    {
        let item = ref result.items[stage]
        if not item.translation.isFinite() or not item.scale.isFinite()
        {
            fail InvalidFormatError{"Maya animation transform exceeds the finite range"}
        }
    }

    return result
}

private func slotOf(attribute: string)->MotionSlot
{
    switch attribute
    {
    case "tx", "translateX":     return .TranslateX
    case "ty", "translateY":     return .TranslateY
    case "tz", "translateZ":     return .TranslateZ
    case "rx", "rotateX":        return .RotateX
    case "ry", "rotateY":        return .RotateY
    case "rz", "rotateZ":        return .RotateZ
    case "sx", "scaleX":         return .ScaleX
    case "sy", "scaleY":         return .ScaleY
    case "sz", "scaleZ":         return .ScaleZ
    case "v", "visibility":      return .Visibility
    case "fl", "focalLength":    return .FocalLength
    case "ncp", "nearClipPlane": return .NearPlane
    case "fcp", "farClipPlane":  return .FarPlane
    case "in", "intensity":      return .LightIntensity
    default: return .Count
    }
}
