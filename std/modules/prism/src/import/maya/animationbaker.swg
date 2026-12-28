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

// Builds the Maya timeline from the curves driving emitted nodes and views.
struct AnimationBaker
{
    store:    *const AnimationStore
    document: *const Document
    scene:    *Scene
    zUp:      bool

    private
    {
        curves:          Array!{PreparedCurve}
        nodes:           HashTable!{u32, NodeCurves}
        converted:       HashTable!{u32, Plug}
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
        if .nodes.isEmpty()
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

        for _, item in .nodes
        {
            for source in item.sources where source.curve != Missing
            {
                let keys = ref .curves[source.curve].keys
                .start = Math.min(.start, keys.front().time)
                .stop  = Math.max(.stop, keys.back().time)
            }
        }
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
        let source    = ref .document.nodes[index]
        let transform = motion.sources[until TransformCurveCount]
        if hasSources(transform)
        {
            if source.placement.shear.isZero()
            {
                let root = source.parent == Missing or not source.placement.inherits
                try .bakeTransform(ref source.placement, target, transform, .zUp and root)
            }
            else
            {
                .scene.noteIgnored("Maya animation on sheared nodes")
            }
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

    private mtd bakeTransform(placement: *const Placement, target: u32, sources: [..] const CurveSource, zUp: bool) fail
    {
        let meters  = .document.meters
        let degrees = .document.degrees
        let times   = try .schedule(sources, degrees, false)
        let up      = zUp ? Quaternion.fromAxisAngle(Vector3.UnitX, -Math.ConstF32.Pi / 2) : Quaternion.Identity

        let rest = try placementTransform(placement, meters, degrees, up)
        let node = ref .scene.nodes[target]
        node.hasMatrix   = false
        node.translation = rest.translation
        node.rotation    = rest.rotation
        node.scale       = rest.scale

        var position = AnimationSampler{components: 3}
        var rotation = AnimationSampler{components: 4}
        var scale    = AnimationSampler{components: 3}
        var previous = rest.rotation
        var positionChanged, rotationChanged, scaleChanged: bool
        for time, index in times
        {
            if index % 4096 == 0
            {
                try checkImportCancellation("Maya animation")
            }

            if not .addTime(ref position, time)
            {
                continue
            }

            let stamp = position.times.back()
            rotation.times.add(stamp)
            scale.times.add(stamp)
            var pose = deref placement
            pose.translation = try .vectorAt(pose.translation, sources[until 3], time)
            pose.rotation    = try .vectorAt(pose.rotation, sources[3 until 6], time)
            pose.scale       = try .vectorAt(pose.scale, sources[6 until 9], time)
            let local = try placementTransform(ref pose, meters, degrees, up)
            let spin  = local.rotation
            let sign  = previous.dot(spin) < 0 ? -1_f32 : 1_f32
            position.values.add([local.translation.x, local.translation.y, local.translation.z])
            rotation.values.add([spin.x * sign, spin.y * sign, spin.z * sign, spin.w * sign])
            scale.values.add([local.scale.x, local.scale.y, local.scale.z])
            previous = {spin.x * sign, spin.y * sign, spin.z * sign, spin.w * sign}

            positionChanged = positionChanged or local.translation != rest.translation
            rotationChanged = rotationChanged or spin != rest.rotation
            scaleChanged    = scaleChanged or local.scale != rest.scale
        }

        if positionChanged
        {
            try .addChannel(target, .Translation, #move position)
        }

        if rotationChanged
        {
            try .addChannel(target, .Rotation, #move rotation)
        }

        if scaleChanged
        {
            try .addChannel(target, .Scale, #move scale)
        }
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
        let limit = .remainingValues / (sources.count == TransformCurveCount ? 10 : 1) + 2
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
                    var pieces = curve.curvedSegment(index) ? SplinePieces : 1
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

private func placementTransform(placement: *const Placement, meters, degrees: f32, up: Quaternion)
    ->SampledTransform fail
{
    let matrix = try placement.matrix(meters, degrees)
    let offset = Vector3{matrix.m[3, 0], matrix.m[3, 1], matrix.m[3, 2]}
    return {up.rotate(offset), up.multiply(placement.rotationOf(degrees)).normalized(), placement.scale}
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
