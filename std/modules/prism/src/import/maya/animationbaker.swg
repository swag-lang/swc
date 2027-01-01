#global namespace Maya

using Core, Core.Math, Core.Errors

private const MinAnimationValues = 64 * 1024 * 1024_u64
private func maxAnimationValues()->u64 => hostLimit(MinAnimationValues, 4)

private const MaxSegmentPieces        = 4096_u32
private const MaxTransformStepDegrees = 45_f64
private const SplinePieces            = 8_u32
private const MaxConversionDepth      = 16
private const ComposedPieces          = 16_u32     // Samples of each span of a composed curve.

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
        nodeInputs:      HashTable!{u32, Array!{Connection}}     // Connections into each animation node.
        driving:         HashTable!{u64, Plug}                   // Source of each animated attribute of a node.
        read:            Array!{bool}                            // Curves prepared, composed ones included.
        weightCurves:    HashTable!{string, CurveSource}         // By the plug driving a blend shape weight.
        parents:         Array!{u32}                             // Parent of each scene node, built by the first wrap.
        clip:            Animation
        start:           f64 = Swag.F64.Max
        stop:            f64 = -Swag.F64.Max
        remainingValues: u64 = MinAnimationValues     // Set by [[build]] for the machine.
    }
}

impl AnimationBaker
{
    mtd build(output: [..] const u32) fail
    {
        .remainingValues = maxAnimationValues()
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

    // Indexes the connections that the evaluation of a curve follows.
    private mtd indexConnections()
    {
        let store = .store
        for ref connection in .document.materialGraph.connections
        {
            let destination = store.find(connection.destination.node)
            if destination != Missing
            {
                let input = connection.destination.attribute
                if store.items[destination].kind == .Conversion and (input == "i" or input == "input")
                {
                    discard .converted.add(destination, connection.source)
                }

                .nodeInputs.findOrAdd(destination).value.add(deref connection)
                continue
            }

            let slot = slotOf(connection.destination.attribute)
            if slot != .Count
            {
                let node = .document.findNode(connection.destination.node)
                if node != Missing
                {
                    discard .driving.add(drivingKey(node, slot), connection.source)
                }
            }
        }
    }

    private mtd const noteDriven(node: u32, slot: MotionSlot, source: Plug)
    {
        let note = Format.toString("Maya % of % driven by %.% needs baking",
                                   slotName(slot),
                                   .document.nodes[node].name,
                                   source.node,
                                   source.attribute)
        .scene.noteIgnored(note.toString())
    }

    private mtd gather(output: [..] const u32) fail
    {
        let document    = .document
        let store       = .store
        let connections = ref document.materialGraph.connections
        .curves.resize(store.items.count)
        .read.resize(store.items.count)
        .indexConnections()
        for ref connection in connections
        {
            let input    = connection.destination.attribute
            let compound = input == "t" or input == "r" or input == "s"
            let first    = compound ? compoundSlot(input, 0) : slotOf(input)
            if first == .Count
            {
                continue
            }

            let node = document.findNode(connection.destination.node)
            if node == Missing or (output[node] == Missing and not document.dag.aliases.contains(node))
            {
                continue
            }

            // Short names such as `cr` also mean something on shapes that are not views.
            if not appliesTo(first, document, node)
            {
                continue
            }

            // A vector blend connects all three components with one plug.
            let feeder = store.find(connection.source.node)
            if compound and (feeder == Missing or store.items[feeder].kind != .BlendVector)
            {
                .noteDriven(node, first, connection.source)
                continue
            }

            for axis in compound ? 3_u32 : 1_u32
            {
                let slot = compound ? compoundSlot(input, axis) : first
                var plug = connection.source
                if compound
                {
                    plug.attribute = axis == 0 ? "ox" : axis == 1 ? "oy" : "oz"
                }

                let source = try .resolve(plug, 0)
                if source.curve == Missing
                {
                    // An unanimated blend keeps the rest value of the node.
                    if feeder == Missing or store.items[feeder].kind != .Blend
                    {
                        .noteDriven(node, slot, plug)
                    }

                    continue
                }

                if not .curves[source.curve].keys.isEmpty()
                {
                    .nodes.findOrAdd(node).value.sources[cast(u32, slot)] = source
                }
            }
        }

        // An animated scale moves the joints that compensate it, with or without curves of their own.
        for target, source in output where target != Missing
        {
            let placement = ref .document.nodes[.document.sourceNode(cast(u32, source))].placement
            if placement.scaleSource == Missing or
               not placement.compensates or
               not placement.canCompensate()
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
                let feed = try .resolve(channel.driver, 0)
                if feed.curve == Missing
                {
                    continue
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
                fail limitError("Maya animation exceeds the limit of % baked values", maxAnimationValues())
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

    // Returns the curve that gives the value of `plug`, composing driven keys and blends.
    private mtd resolve(plug: Plug, depth: u32)->CurveSource fail
    {
        var current = plug
        var factor  = 1_f64
        for _ in MaxConversionDepth
        {
            let node = .store.find(current.node)
            if node == Missing or depth > MaxConversionDepth
            {
                return {}
            }

            let item = ref .store.items[node]
            let out  = current.attribute
            let axis = out == "ox" or out == "outputX" ? "x" :
                       out == "oy" or out == "outputY" ? "y" :
                       out == "oz" or out == "outputZ" ? "z" : ""
            if item.kind == .BlendVector
            {
                if axis == ""
                {
                    return {}
                }

                let note = Format.toString("Maya layered rotation or scale of %, base layer only", current.node)
                .scene.noteIgnored(note.toString())
                current = .inputOf(node, axis == "x" ? "iax" : axis == "y" ? "iay" : "iaz", axis == "x" ? "inputAX" : axis == "y" ? "inputAY" : "inputAZ")
                continue
            }

            if out != "o" and out != "output"
            {
                return {}
            }

            switch item.kind
            {
            case .Conversion:
                factor *= item.factor
                if not Math.isFinite(factor)
                {
                    return {}
                }

                current = .converted.getOrDefault(node, {})

            case .Angle, .Distance, .Number:
                try .prepare(node, .store.secondsPerUnit)
                if .inputOf(node, "i", "input").node.count != 0
                {
                    .scene.noteIgnored("Maya time warps, curves keep their own time")
                }

                return {node, factor}

            case .DrivenAngle, .DrivenDistance, .DrivenNumber:
                return {try .composeDriven(node, depth), factor}

            case .Blend:
                return {try .composeBlend(node, depth), factor}

            default:
                return {}
            }
        }

        return {}
    }

    private mtd prepare(node: u32, secondsPerUnit: f64) fail
    {
        if .read[node]
        {
            return
        }

        let original = ref .store.items[node]
        let distance = original.kind == .Distance or original.kind == .DrivenDistance
        let angle    = original.kind == .Angle or original.kind == .DrivenAngle
        let scale    = distance ? 0.01 / .document.meters : angle ? Math.toDegrees(1_f64) / .document.degrees : 1
        .curves[node] = try original.prepare(secondsPerUnit, scale)
        .read[node]   = true
    }

    private mtd const inputOf(node: u32, shortName, longName: string)->Plug
    {
        if let inputs = .nodeInputs.tryFind(node)
        {
            for ref connection in inputs.value
            {
                let attribute = connection.destination.attribute
                if attribute == shortName or attribute == longName
                {
                    return connection.source
                }
            }
        }

        return {}
    }

    // A driven key plays its curve at the value its driver reaches at each time.
    private mtd composeDriven(node: u32, depth: u32)->u32 fail
    {
        var driver = .inputOf(node, "i", "input")
        var factor = 1_f64
        for _ in MaxConversionDepth
        {
            let conversion = .store.find(driver.node)
            if conversion == Missing or .store.items[conversion].kind != .Conversion
            {
                break
            }

            factor *= .store.items[conversion].factor
            driver = .converted.getOrDefault(conversion, {})
        }

        // A driver is a curve, or an animated attribute of a node in Maya's internal units.
        var feed = CurveSource{}
        if .store.find(driver.node) != Missing
        {
            feed = try .resolve(driver, depth + 1)
        }
        else
        {
            let target = .document.findNode(driver.node)
            let slot   = slotOf(driver.attribute)
            if target != Missing and slot != .Count
            {
                if let source = .driving.tryFind(drivingKey(target, slot))
                {
                    feed = try .resolve(source.value, depth + 1)
                    if slot <= .TranslateZ
                    {
                        factor *= .document.meters / 0.01
                    }
                    else if slot <= .RotateZ
                    {
                        factor *= .document.degrees * (Math.ConstF64.Pi / 180)
                    }
                }
            }
        }

        if feed.curve == Missing or .curves[feed.curve].keys.isEmpty()
        {
            let note = Format.toString("Maya driven keys of % without an animated driver", driver.node)
            .scene.noteIgnored(note.toString())
            return Missing
        }

        try .prepare(node, 1)
        if .curves[node].keys.isEmpty()
        {
            return Missing
        }

        factor *= feed.factor
        var times: Array!{f64}
        let input = ref .curves[feed.curve]
        try .events(ref times, feed.curve, input.keys.front().time, input.keys.back().time)

        // Also sample where the driver passes a key of the curve, just before and at it.
        for at in 1 until times.count
        {
            let from = times[at - 1]
            let span = times[at] - from
            let a    = .curves[feed.curve].sample(from) * factor
            let b    = .curves[feed.curve].sample(from + span) * factor
            for ref key in .curves[node].keys where (key.time - a) * (key.time - b) < 0
            {
                let cross = from + span * (key.time - a) / (b - a)
                times.add(cross - Math.min(span / 1000, 1e-5))
                times.add(cross)
                try .checkComposed(times.count)
            }
        }

        times.sort()
        var values: Array!{f64}
        values.reserve(times.count)
        for time in times
        {
            values.add(.curves[node].sample(.curves[feed.curve].sample(time) * factor))
        }

        return try .addComposed(ref times, ref values)
    }

    // A blend node outputs `inputA * weightA + inputB * weightB`.
    private mtd composeBlend(node: u32, depth: u32)->u32 fail
    {
        var feeds: [2] CurveSource
        var weights = .store.items[node].weights
        for side in 2
        {
            let input = .inputOf(node, side == 0 ? "ia" : "ib", side == 0 ? "inputA" : "inputB")
            if input.node.count != 0
            {
                feeds[side] = try .resolve(input, depth + 1)
                if feeds[side].curve == Missing
                {
                    .scene.noteIgnored("Maya animation layer inputs that need baking")
                }
            }

            // Layer weights come from the layer node, whose attributes are not decoded.
            if .inputOf(node, side == 0 ? "wa" : "wb", side == 0 ? "weightA" : "weightB").node.count != 0
            {
                weights[side] = 1
                .scene.noteIgnored("Maya animation layer weights and override mode, layers added at full weight")
            }
        }

        var times: Array!{f64}
        var lo = Swag.F64.Max
        var hi = -Swag.F64.Max
        for feed in feeds where feed.curve != Missing and not .curves[feed.curve].keys.isEmpty()
        {
            lo = Math.min(lo, .curves[feed.curve].keys.front().time)
            hi = Math.max(hi, .curves[feed.curve].keys.back().time)
        }

        for feed in feeds where feed.curve != Missing and not .curves[feed.curve].keys.isEmpty()
        {
            try .events(ref times, feed.curve, lo, hi)
        }

        if times.isEmpty()
        {
            return Missing
        }

        times.sort()
        var values: Array!{f64}
        values.reserve(times.count)
        for time in times
        {
            var sum = 0_f64
            for side in 2
            {
                let feed  = feeds[side]
                let value = feed.curve != Missing and not .curves[feed.curve].keys.isEmpty()
                            ? .curves[feed.curve].sample(time) * feed.factor
                            : .store.items[node].inputs[side]
                sum += value * weights[side]
            }

            values.add(sum)
        }

        return try .addComposed(ref times, ref values)
    }

    // Stores sorted samples as a linear curve and returns its index.
    private mtd addComposed(times: *const Array!{f64}, values: *const Array!{f64})->u32 fail
    {
        var curve = PreparedCurve{tangent: TangentLinear, tangentScale: 1}
        for time, index in times
        {
            if not Math.isFinite(time) or not Math.isFinite(values[index])
            {
                fail InvalidFormatError{"Maya animation composition exceeds the finite range"}
            }

            if curve.keys.isEmpty() or curve.keys.back().time < time
            {
                curve.keys.add({time: time, value: values[index], present: true})
            }
        }

        // Composed samples count against the same budget, so that chains of blends stay bounded.
        if curve.keys.count > .remainingValues
        {
            fail limitError("Maya animation exceeds the limit of % baked values", maxAnimationValues())
        }

        .remainingValues -= curve.keys.count
        let result = cast(u32, .curves.count)
        .curves.add(#move curve)
        .read.add(true)
        return result
    }

    private mtd const checkComposed(count: u64) fail
    {
        if count > .remainingValues / 4
        {
            fail limitError("Maya animation exceeds the limit of % baked values", maxAnimationValues())
        }
    }

    // Adds the keys of a curve, samples of its spans, and their repeats between `lo` and `hi`.
    private mtd const events(times: *Array!{f64}, curve: u32, lo, hi: f64) fail
    {
        let source = ref .curves[curve]
        let keys   = ref source.keys
        let mark   = times.count
        for key, index in keys
        {
            times.add(key.time)
            if index + 1 == keys.count
            {
                continue
            }

            let next = keys[index + 1]
            let span = next.time - key.time
            let mode = source.outType(index)
            if mode == TangentStep or mode == TangentStepNext
            {
                let epsilon = Math.min(span / 1000, 1e-5)
                times.add(mode == TangentStep ? next.time - epsilon : key.time + epsilon)
                continue
            }

            for part in 1 until ComposedPieces
            {
                times.add(key.time + span * cast(f64, part) / ComposedPieces)
            }

            try .checkComposed(times.count)
        }

        try .repeatCycles(times, mark, curve, lo, hi)
    }

    // A cycling or oscillating infinity repeats the events of a curve beyond its keys.
    private mtd const repeatCycles(times: *Array!{f64}, mark: u64, curve: u32, lo, hi: f64) fail
    {
        let source = ref .curves[curve]
        let first  = source.keys.front().time
        let last   = source.keys.back().time
        let span   = last - first
        if span <= 0 or (not isCyclic(source.before) and not isCyclic(source.after))
        {
            return
        }

        let end = times.count
        for side in 2
        {
            let mode = side == 0 ? source.before : source.after
            if not isCyclic(mode)
            {
                continue
            }

            let room = side == 0 ? first - lo : hi - last
            if room <= 0
            {
                continue
            }

            let cycles = Math.ceil(room / span)
            if cycles * cast(f64, end - mark + 1) > cast(f64, .remainingValues / 4)
            {
                fail limitError("Maya animation exceeds the limit of % baked values", maxAnimationValues())
            }

            for cycle in 1 to cast(u64, cycles)
            {
                let turn   = side == 0 ? -cast(f64, cycle) : cast(f64, cycle)
                let mirror = mode == 5 and cycle % 2 == 1
                for at in mark until end
                {
                    let time  = times[at]
                    let moved = (mirror ? first + last - time : time) + turn * span
                    if moved >= lo and moved <= hi
                    {
                        times.add(moved)
                    }
                }

                // A plain cycle jumps back where it starts over.
                if mode == 3
                {
                    let seam = first + (side == 0 ? turn + 1 : turn) * span
                    if seam > lo and seam <= hi
                    {
                        times.add(seam - Math.min(span / 1000, 1e-5))
                    }
                }
            }
        }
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
                try .bakeFilm(view, motion.sources[cast(u32, MotionSlot.FocalLength)], motion.sources[cast(u32, MotionSlot.ApertureVertical)], node.camera)
            }
            else
            {
                try .bakeOrtho(view, motion.sources[cast(u32, MotionSlot.OrthoWidth)], node.camera)
            }

            if motion.sources[cast(u32, MotionSlot.ApertureHorizontal)].curve != Missing
            {
                .scene.noteIgnored("Maya animated horizontal film aperture")
            }

            for axis in 2
            {
                try .bakeShift(view, motion.sources[cast(u32, MotionSlot.FilmOffsetX) + axis], node.camera, axis)
            }

            try .bakeScalar(motion.sources[cast(u32, MotionSlot.NearPlane)], node.camera, .NearPlane, .document.meters)
            try .bakeScalar(motion.sources[cast(u32, MotionSlot.FarPlane)], node.camera, .FarPlane, .document.meters)
        }

        if node.light != NoLight
        {
            try .bakeLight(ref .document.views[source.view], motion, node.light)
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

    // Animated lens and film back give one field of view.
    private mtd bakeFilm(view: *const ViewNode, focal, aperture: CurveSource, target: u32) fail
    {
        if focal.curve == Missing and aperture.curve == Missing
        {
            return
        }

        var sampler = AnimationSampler{components: 1}
        let times   = try .schedule([focal, aperture], 0, false)
        for time in times where .addTime(ref sampler, time)
        {
            var lens, film: f64
            if focal.curve != Missing
            {
                lens = .curves[focal.curve].sample(time) * focal.factor
            }

            if aperture.curve != Missing
            {
                film = .curves[aperture.curve].sample(time) * aperture.factor
            }

            let value = view.fovOfFilm(focal.curve != Missing ? ref lens : null, aperture.curve != Missing ? ref film : null)
            sampler.values.add(try finiteValue(value))
        }

        try .addChannel(target, .VerticalFov, #move sampler)
    }

    private mtd bakeOrtho(view: *const ViewNode, width: CurveSource, target: u32) fail
    {
        if width.curve == Missing
        {
            return
        }

        let meters = .document.meters
        let aspect = view.orthoAspect()
        for path in [AnimationPath.XMagnify, AnimationPath.YMagnify]
        {
            var sampler = AnimationSampler{components: 1}
            let times   = try .schedule([width], 0, false)
            for time in times where .addTime(ref sampler, time)
            {
                let raw   = cast(f32, .curves[width.curve].sample(time) * width.factor)
                let value = view.orthoMagnify(raw, meters) / (path == .YMagnify ? aspect : 1)
                sampler.values.add(Math.max(try finiteValue(value), 1e-5_f32))
            }

            try .addChannel(target, path, #move sampler)
        }
    }

    private mtd bakeLight(view: *const ViewNode, motion: *const NodeCurves, target: u32) fail
    {
        let intensity = motion.sources[cast(u32, MotionSlot.LightIntensity)]
        let exposure  = motion.sources[cast(u32, MotionSlot.LightExposure)]
        if intensity.curve != Missing or exposure.curve != Missing
        {
            var sampler = AnimationSampler{components: 1}
            let times   = try .schedule([intensity, exposure], 0, false)
            for time in times where .addTime(ref sampler, time)
            {
                let level = try .valueAt(intensity, time, view.restIntensity())
                let stops = try .valueAt(exposure, time, view.restExposure())
                sampler.values.add(try finiteValue(Math.max(level, 0_f32) * Math.pow(2_f32, stops)))
            }

            try .addChannel(target, .LightIntensity, #move sampler)
        }

        let red   = motion.sources[cast(u32, MotionSlot.LightColorR)]
        let green = motion.sources[cast(u32, MotionSlot.LightColorG)]
        let blue  = motion.sources[cast(u32, MotionSlot.LightColorB)]
        if red.curve != Missing or green.curve != Missing or blue.curve != Missing
        {
            let rest    = view.restColor()
            var sampler = AnimationSampler{components: 3}
            let times   = try .schedule([red, green, blue], 0, false)
            for time in times where .addTime(ref sampler, time)
            {
                sampler.values.add([try .valueAt(red, time, rest.x), try .valueAt(green, time, rest.y), try .valueAt(blue, time, rest.z)])
            }

            try .addChannel(target, .LightColor, #move sampler)
        }

        let cone     = motion.sources[cast(u32, MotionSlot.ConeAngle)]
        let penumbra = motion.sources[cast(u32, MotionSlot.PenumbraAngle)]
        if view.kind != .Spot or (cone.curve == Missing and penumbra.curve == Missing)
        {
            return
        }

        let degrees = .document.degrees
        for path in [AnimationPath.InnerConeAngle, AnimationPath.OuterConeAngle]
        {
            var sampler = AnimationSampler{components: 1}
            let times   = try .schedule([cone, penumbra], 0, false)
            for time in times where .addTime(ref sampler, time)
            {
                let angles = coneAngles(try .valueAt(cone, time, view.restCone()), try .valueAt(penumbra, time, view.restPenumbra()), degrees)
                let angle  = path == .InnerConeAngle ? angles.inner : angles.outer
                sampler.values.add(Math.toRadians(angle))
            }

            try .addChannel(target, path, #move sampler)
        }
    }

    private mtd const valueAt(source: CurveSource, time: f64, rest: f32)->f32 fail
    {
        if source.curve == Missing
        {
            return rest
        }

        return try finiteValue(cast(f32, .curves[source.curve].sample(time) * source.factor))
    }

    private mtd bakeShift(view: *const ViewNode, offset: CurveSource, target: u32, axis: u32) fail
    {
        if offset.curve == Missing
        {
            return
        }

        var sampler = AnimationSampler{components: 1}
        let times   = try .schedule([offset], 0, false)
        for time in times where .addTime(ref sampler, time)
        {
            sampler.values.add(view.filmShift(try .valueAt(offset, time, 0), axis))
        }

        try .addChannel(target, axis == 0 ? .XShift : .YShift, #move sampler)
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
            let mark  = times.count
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
                        fail limitError("Maya animation exceeds the limit of % baked values", maxAnimationValues())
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
                        fail limitError("Maya animation exceeds the limit of % baked values", maxAnimationValues())
                    }

                    for part in 1 until pieces
                    {
                        times.add(key.time + span * cast(f64, part) / pieces)
                    }
                }
            }

            try .repeatCycles(ref times, mark, source.curve, .start, .stop)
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
            fail limitError("Maya animation exceeds the limit of % baked values", maxAnimationValues())
        }

        .remainingValues -= sampler.values.count
        .clip.channels.add({target, path, cast(u32, .clip.samplers.count)})
        .clip.samplers.add(#move sampler)
    }
}

// The slot of one component of the `t`, `r` or `s` attribute.
private func compoundSlot(input: string, axis: u32)->MotionSlot
{
    switch input
    {
    case "t": return axis == 0 ? .TranslateX : axis == 1 ? .TranslateY : .TranslateZ
    case "r": return axis == 0 ? .RotateX : axis == 1 ? .RotateY : .RotateZ
    default:  return axis == 0 ? .ScaleX : axis == 1 ? .ScaleY : .ScaleZ
    }
}

private func isCyclic(infinity: u32)->bool => infinity == 3 or infinity == 4 or infinity == 5

private func drivingKey(node: u32, slot: MotionSlot)->u64 => cast(u64, node) * cast(u64, MotionSlot.Count) + cast(u64, slot)

private func slotName(slot: MotionSlot)->string
{
    switch slot
    {
    case .TranslateX:         return "translateX"
    case .TranslateY:         return "translateY"
    case .TranslateZ:         return "translateZ"
    case .RotateX:            return "rotateX"
    case .RotateY:            return "rotateY"
    case .RotateZ:            return "rotateZ"
    case .ScaleX:             return "scaleX"
    case .ScaleY:             return "scaleY"
    case .ScaleZ:             return "scaleZ"
    case .Visibility:         return "visibility"
    case .FocalLength:        return "focalLength"
    case .NearPlane:          return "nearClipPlane"
    case .FarPlane:           return "farClipPlane"
    case .LightIntensity:     return "intensity"
    case .LightExposure:      return "exposure"
    case .LightColorR:        return "colorR"
    case .LightColorG:        return "colorG"
    case .LightColorB:        return "colorB"
    case .ConeAngle:          return "coneAngle"
    case .PenumbraAngle:      return "penumbraAngle"
    case .ApertureHorizontal: return "horizontalFilmAperture"
    case .ApertureVertical:   return "verticalFilmAperture"
    case .OrthoWidth:         return "orthographicWidth"
    case .FilmOffsetX:        return "horizontalFilmOffset"
    case .FilmOffsetY:        return "verticalFilmOffset"
    default:                  return "attribute"
    }
}

// Whether a node has the property of a slot: views have camera or light ones.
private func appliesTo(slot: MotionSlot, document: *const Document, node: u32)->bool
{
    if slot <= .Visibility
    {
        return true
    }

    let view = document.nodes[node].view
    if view == Missing
    {
        return false
    }

    let isCamera = document.views[view].kind == .Camera
    switch slot
    {
    case .FocalLength, .NearPlane, .FarPlane, .ApertureHorizontal,
         .ApertureVertical, .OrthoWidth, .FilmOffsetX, .FilmOffsetY:
        return isCamera

    default: return not isCamera
    }
}

private func finiteValue(value: f32)->f32 fail
{
    if not Math.isFinite(value)
    {
        fail InvalidFormatError{"Maya animated property exceeds the finite range"}
    }

    return value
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
private func stagePoses(placement: *const Placement, inverseScale: Vector3, split: *const struct {first: Quaternion, scale: Vector3, second: Quaternion}, uneven: bool, meters, degrees: f32, up: Quaternion)->StagePoses fail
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
    case "tx", "translateX":              return .TranslateX
    case "ty", "translateY":              return .TranslateY
    case "tz", "translateZ":              return .TranslateZ
    case "rx", "rotateX":                 return .RotateX
    case "ry", "rotateY":                 return .RotateY
    case "rz", "rotateZ":                 return .RotateZ
    case "sx", "scaleX":                  return .ScaleX
    case "sy", "scaleY":                  return .ScaleY
    case "sz", "scaleZ":                  return .ScaleZ
    case "v", "visibility":               return .Visibility
    case "fl", "focalLength":             return .FocalLength
    case "ncp", "nearClipPlane":          return .NearPlane
    case "fcp", "farClipPlane":           return .FarPlane
    case "in", "intensity":               return .LightIntensity
    case "ai_exposure", "aiExposure":     return .LightExposure
    case "cr", "colorR":                  return .LightColorR
    case "cg", "colorG":                  return .LightColorG
    case "cb", "colorB":                  return .LightColorB
    case "ca", "coneAngle":               return .ConeAngle
    case "pa", "penumbraAngle":           return .PenumbraAngle
    case "hfa", "horizontalFilmAperture": return .ApertureHorizontal
    case "vfa", "verticalFilmAperture":   return .ApertureVertical
    case "ow", "orthographicWidth":       return .OrthoWidth
    case "hfo", "horizontalFilmOffset":   return .FilmOffsetX
    case "vfo", "verticalFilmOffset":     return .FilmOffsetY
    default: return .Count
    }
}
