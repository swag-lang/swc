#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math

// The composed timeline is one extra clip, "NLA Timeline", added when an animated object uses NLA
// strips. It evaluates every object, bone and shape channel as Blender does on the scene timeline,
// from the first strip or key to the last one. Its time zero is the earliest of them.

private const UserInfluenceStrip = 1_u64 << 5
private const UserTimeStrip      = 1_u64 << 6
private const CyclicTimeStrip    = 1_u64 << 7
private const ReverseStrip       = 1_u64 << 11
private const MutedStrip         = 1_u64 << 12

private const ReplaceBlend  = 0_u64
private const AddBlend      = 1_u64
private const SubtractBlend = 2_u64
private const MultiplyBlend = 3_u64
private const CombineBlend  = 4_u64

private const HoldForwardExtend = 1_u64
private const NothingExtend     = 2_u64

private const SeamOffset     = 1.0 / 1024     // Frames on each side of a discontinuity.
const MinTimelineSamples = 1_u64 << 19
func maxTimelineSamples()->u64 => hostLimit(MinTimelineSamples, 1024)

// The value a channel takes before any strip writes it, and the way strips combine on it.
private enum MixKind
{
    Additive
    Multiplicative
    Quaternion
}

struct NlaStrip
{
    start, end, actionStart, actionEnd: f64
    repeats, scale: f64 = 1
    blendIn, blendOut, influence: f64
    stripTime: f64
    blend, extend, flags: u64
    curves:         Array!{FCurve}
    influenceCurve: FCurve
    timeCurve:      FCurve
}

struct NlaLayer
{
    strips: Array!{NlaStrip}
}

// The layers of one animated data-block, from the bottom one. The active action is the last.
// Without strips, the only layer holds the curves of that action as they are.
struct NlaStack
{
    layers:    Array!{NlaLayer}
    hasStrips: bool
}

// Reads the NLA tracks and the active action of an animated data-block.
struct NlaReader
{
    #[Swag.View]
    document: *const Document
}

impl NlaReader
{
    mtd const stack(source: Record, scene: *Scene, budget: *u64)->NlaStack fail
        where ends scene.ignoredExtensions
    {
        var result: NlaStack
        let pointer = try .document.pointerIf(source, "adt")
        if not pointer
        {
            return result
        }

        let data  = try .document.record(try .document.requireBlock(pointer, source.owner), "AnimData")
        let flags = try .document.numberIf(data, "flag")
        let tweaking = (flags & (1 << 2)) != 0
        let solo     = (flags & (1 << 0)) != 0
        // Evaluation turned off leaves the active action alone.
        var tracks = flags & (1 << 1) ? 0_u64 : try .document.first(data, "nla_tracks")
        var count  = 0_u64
        while tracks
        {
            let track     = try .document.record(try .document.requireBlock(tracks, data.owner), "NlaTrack")
            let trackFlag = try .document.numberIf(track, "flag")
            // Tweak mode disables the tracks above the edited strip; compose them all.
            let enabled = solo ? (trackFlag & (1 << 3)) != 0 : not (trackFlag & (1 << 2))
            var layer: NlaLayer
            var address = try .document.first(track, "strips")
            while address
            {
                let strip = try .document.record(try .document.requireBlock(address, track.owner), "NlaStrip")
                if enabled
                {
                    layer.strips.add(try .strip(strip, scene, budget))
                }

                address = try .document.pointerIf(strip, "next")
                count   += 1
                if count > .document.blocks.count
                {
                    fail invalidError("Blender NLA strips contain a cycle")
                }
            }

            if not layer.strips.isEmpty()
            {
                result.layers.add(#move layer)
                result.hasStrips = true
            }

            tracks = try .document.pointerIf(track, "next")
            count  += 1
            if count > .document.blocks.count
            {
                fail invalidError("Blender NLA tracks contain a cycle")
            }

            try checkImportCancellation("Blender")
        }

        // A solo track is evaluated alone, without the active action.
        if solo and result.hasStrips
        {
            return result
        }

        var action = try .document.pointerIf(data, "action")
        var slot   = try .document.numberIf(data, "slot_handle")
        if tweaking
        {
            action = try .document.pointerIf(data, "tmpact")
            slot   = try .document.numberIf(data, "tmp_slot_handle")
        }

        if action
        {
            var layer: NlaLayer
            if let active = try .activeStrip(data, action, slot, scene, budget) where active.valid
            {
                layer.strips.add(active.strip)
                result.layers.add(#move layer)
            }
        }

        return result
    }

    // Blender evaluates the active action as a last strip over the range of its keys.
    private mtd const activeStrip(data: Record, address, slot: u64, scene: *Scene, budget: *u64)->struct {strip: NlaStrip, valid: bool} fail
    {
        var strip: NlaStrip
        strip.blend     = try .document.numberIf(data, "act_blendmode")
        strip.extend    = try .document.numberIf(data, "act_extendmode")
        strip.influence = try .document.floatIf(data, "act_influence", 1)
        strip.flags     = UserInfluenceStrip
        let block = try .document.requireBlock(address, data.owner)
        if block.code == #run blockCode("ID")
        {
            scene.noteIgnored("Blender linked libraries")
            return {strip, false}
        }

        let action = try .document.record(block, "bAction")
        try .readCurves(ref strip, action, slot, scene, budget)
        var lowest  = Swag.F64.Inf
        var highest = -Swag.F64.Inf
        for ref curve in strip.curves
        {
            lowest  = Math.min(lowest, curve.keys[0].point.frame)
            highest = Math.max(highest, curve.keys.back().point.frame)
        }

        // An authored manual frame range replaces the range of the keys.
        if (try .document.numberIf(action, "flag")) & (1 << 12)
        {
            lowest  = try .document.floatIf(action, "frame_start", 0)
            highest = try .document.floatIf(action, "frame_end", 0)
        }

        if strip.curves.isEmpty()
        {
            return {strip, false}
        }

        strip.start       = lowest
        strip.end         = highest > lowest ? highest : lowest + 1
        strip.actionStart = strip.start
        strip.actionEnd   = strip.end
        return {strip, true}
    }

    private mtd const strip(record: Record, scene: *Scene, budget: *u64)->NlaStrip fail
    {
        var result: NlaStrip
        result.start       = try .document.floatIf(record, "start", 0)
        result.end         = try .document.floatIf(record, "end", 0)
        result.actionStart = try .document.floatIf(record, "actstart", 0)
        result.actionEnd   = try .document.floatIf(record, "actend", 0)
        result.repeats     = try .document.floatIf(record, "repeat", 1)
        result.scale       = Math.abs(try .document.floatIf(record, "scale", 1))
        result.blendIn     = Math.abs(try .document.floatIf(record, "blendin", 0))
        result.blendOut    = Math.abs(try .document.floatIf(record, "blendout", 0))
        result.influence   = try .document.floatIf(record, "influence", 1)
        result.stripTime   = try .document.floatIf(record, "strip_time", 0)
        result.blend       = try .document.numberIf(record, "blendmode")
        result.extend      = try .document.numberIf(record, "extendmode")
        result.flags       = try .document.numberIf(record, "flag")
        if result.scale == 0
        {
            result.scale = 1
        }

        // Transitions and meta strips are not composed; muted strips keep their place.
        let type = try .document.numberIf(record, "type")
        if type != 0
        {
            scene.noteIgnored("Blender NLA transition and meta strips")
            result.flags |= MutedStrip
            return result
        }

        if try .document.first(record, "modifiers")
        {
            scene.noteIgnored("Blender NLA strip modifiers")
        }

        var address = try .document.first(record, "fcurves")
        var count   = 0_u64
        while address
        {
            let curveRecord = try .document.record(try .document.requireBlock(address, record.owner), "FCurve")
            var curve = try .readCurve(curveRecord, scene, budget)
            if not curve.keys.isEmpty()
            {
                if curve.path == "influence"
                {
                    result.influenceCurve = #move curve
                }
                else if curve.path == "strip_time"
                {
                    result.timeCurve = #move curve
                }
            }

            address = try .document.pointerIf(curveRecord, "next")
            count   += 1
            if count > .document.blocks.count
            {
                fail invalidError("Blender NLA strip curves contain a cycle")
            }
        }

        let action = try .document.pointerIf(record, "act")
        if action
        {
            let block = try .document.requireBlock(action, record.owner)
            if block.code == #run blockCode("ID")
            {
                scene.noteIgnored("Blender linked libraries")
                return result
            }

            try .readCurves(ref result, try .document.record(block, "bAction"),
                            try .document.numberIf(record, "action_slot_handle"), scene, budget)
        }

        return result
    }

    private mtd const readCurves(strip: *NlaStrip, action: Record, slot: u64, scene: *Scene, budget: *u64) fail
    {
        let reader = ActionReader{document: .document}
        for record in try reader.curves(action, slot, scene)
        {
            var curve = try .readCurve(record, scene, budget)
            if not curve.keys.isEmpty()
            {
                strip.curves.add(#move curve)
            }
        }
    }

    private mtd const readCurve(record: Record, scene: *Scene, budget: *u64)->FCurve fail
    {
        let count = try .document.numberIf(record, "totvert")
        if count > deref budget
        {
            fail limitError("Blender animation exceeds the stored keyframe limit")
        }

        deref budget -= count
        var result = try FCurve.read(.document, record)
        if result.hasUnsupportedFeature
        {
            scene.noteIgnored("Blender F-Curve modifiers")
        }

        return result
    }
}

impl NlaStrip
{
    // The action frame read at a timeline frame inside the strip.
    private mtd const actionFrame(timeline, sampled: f64)->f64
    {
        var length = .actionEnd - .actionStart
        if Math.abs(length) < 1e-5
        {
            length = 1
        }

        if .flags & UserTimeStrip
        {
            let time = .timeCurve.keys.isEmpty() ? .stripTime : .timeCurve.sample(timeline)
            if not (.flags & CyclicTimeStrip)
            {
                return time
            }

            let offset = time - .actionStart
            return .actionStart + offset - Math.floor(offset / length) * length
        }

        let ends = Math.abs(sampled - .end) < 1e-5 and Math.abs(.repeats - Math.floor(.repeats)) < 1e-5
        let turns = (sampled - .start) / (length * .scale)
        let run   = (turns - Math.trunc(turns)) * length
        if .flags & ReverseStrip
        {
            return ends ? .actionStart : .actionEnd - run
        }

        return ends ? .actionEnd : .actionStart + run
    }

    private mtd const influenceAt(timeline, sampled: f64)->f64
    {
        if .flags & UserInfluenceStrip
        {
            return .influenceCurve.keys.isEmpty() ? .influence : .influenceCurve.sample(timeline)
        }

        if .blendIn > 1e-5 and sampled <= .start + .blendIn
        {
            return Math.abs(sampled - .start) / .blendIn
        }

        if .blendOut > 1e-5 and sampled >= .end - .blendOut
        {
            return Math.abs(.end - sampled) / .blendOut
        }

        return 1
    }
}

impl NlaLayer
{
    // The strip that writes at this frame and the strip frame it is read at, following its
    // extrapolation before and after it.
    private mtd const active(frame: f64)->struct {index: u64, sampled: f64, valid: bool}
    {
        var index  = .strips.count - 1
        var before = false
        var within = false
        for ref strip, position in .strips
        {
            if frame >= strip.start and frame <= strip.end
            {
                index  = position
                within = true
                break
            }

            if frame < strip.start
            {
                before = not position
                index  = position ? position - 1 : 0
                break
            }
        }

        let strip = ref .strips[index]
        if (strip.extend == NothingExtend and not within) or
           (strip.extend == HoldForwardExtend and before) or
           (strip.flags & MutedStrip)
        {
            return {0, 0, false}
        }

        return {index, before ? strip.start : within ? frame : strip.end, true}
    }
}

// The curves of one property path over the whole stack.
private struct ChannelGroup
{
    path:  String
    used:  [4] bool
    count: u64     // Components written by the group.
}

private func mixKind(path: string)->MixKind
{
    if Utf8.endsWith(path, "rotation_quaternion")
    {
        return .Quaternion
    }

    return Utf8.endsWith(path, "scale") ? .Multiplicative : .Additive
}

private func defaultValue(path: string, component: u64)->f64
{
    if mixKind(path) == .Multiplicative
    {
        return 1
    }

    if (Utf8.endsWith(path, "rotation_quaternion") and component == 0) or
       (Utf8.endsWith(path, "rotation_axis_angle") and component == 2)
    {
        return 1
    }

    return 0
}

private func normalized(values: [4] f64)->[4] f64
{
    let length = Math.sqrt(values[0] * values[0] + values[1] * values[1] + values[2] * values[2] + values[3] * values[3])
    if length == 0
    {
        return [1, 0, 0, 0]
    }

    return [values[0] / length, values[1] / length, values[2] / length, values[3] / length]
}

// The quaternion combine of Blender: the lower rotation times the upper one raised to the influence.
private func combinedRotation(lower, upper: [4] f64, influence: f64)->[4] f64
{
    let a = normalized(lower)
    var b = normalized(upper)
    let angle = Math.acos(Math.clamp(b[0], -1, 1))
    let sine  = Math.sin(angle)
    if sine > 1e-9
    {
        let scale = Math.sin(angle * influence) / sine
        b = [Math.cos(angle * influence), b[1] * scale, b[2] * scale, b[3] * scale]
    }
    else
    {
        b = [1, 0, 0, 0]
    }

    return [a[0] * b[0] - a[1] * b[1] - a[2] * b[2] - a[3] * b[3],
            a[0] * b[1] + a[1] * b[0] + a[2] * b[3] - a[3] * b[2],
            a[0] * b[2] - a[1] * b[3] + a[2] * b[0] + a[3] * b[1],
            a[0] * b[3] + a[1] * b[2] - a[2] * b[1] + a[3] * b[0]]
}

impl NlaStack
{
    // Widens [first, last] to the frames at which a strip starts or stops writing.
    mtd const addRange(first, last: *f64)
    {
        for ref layer in .layers
        {
            for ref strip in layer.strips
            {
                deref first = Math.min(deref first, strip.start)
                deref last  = Math.max(deref last, strip.end)
            }
        }
    }

    // Samples the composed channels between two frames into curves with linear keys.
    mtd const compose(start, stop: f64, scene: *Scene, budget: *u64)->Array!{FCurve} fail
        where ends scene.ignoredExtensions
    {
        var result: #returntype
        var groups: Array!{ChannelGroup}
        var groupOf: HashTable!{String, u64}
        for ref layer in .layers
        {
            for ref strip in layer.strips
            {
                for ref curve in strip.curves where curve.component < 4
                {
                    var index = groups.count
                    if let entry = groupOf.tryFind(curve.path)
                    {
                        index = entry.value
                    }
                    else
                    {
                        groupOf.add(curve.path, index)
                        groups.add({path: curve.path})
                    }

                    groups[index].used[curve.component] = true
                }
            }
        }

        var frames: Array!{f64}
        if not try .sampleFrames(ref frames, start, stop)
        {
            scene.noteIgnored("Blender NLA timeline longer than the sample limit")
            return result
        }

        for ref group in groups
        {
            // Blender writes all four components of a rotation quaternion together.
            if mixKind(group.path) == .Quaternion
            {
                group.used = [true, true, true, true]
            }

            var outputs: Array!{FCurve}
            outputs.resize(4)
            for frame, index in frames
            {
                let values = .evaluate(group.path, frame)
                for component in 4 where group.used[component]
                {
                    let value = values[component]
                    if not Math.isFinite(value)
                    {
                        fail invalidError("Blender animation value is outside the finite float range")
                    }

                    outputs[component].addReduced(frame, value)
                }

                if index % 4096 == 0
                {
                    try checkImportCancellation("Blender")
                }
            }

            for component in 4 where group.used[component]
            {
                if outputs[component].keys.count > deref budget
                {
                    fail limitError("Blender animation exceeds the stored keyframe limit")
                }

                deref budget -= outputs[component].keys.count
                outputs[component].path      = group.path
                outputs[component].component = component
                result.add(#move outputs[component])
            }
        }

        return result
    }

    // Half frames, plus both sides of every strip edge, fade, seam and key. Returns false when
    // the timeline is too long to sample.
    private mtd const sampleFrames(frames: *Array!{f64}, start, stop: f64)->bool fail
    {
        let halves = (stop - start) * 2
        if not Math.isFinite(halves) or halves >= cast(f64, maxTimelineSamples())
        {
            return false
        }

        for index in cast(u64, halves) + 1
        {
            frames.add(start + cast(f64, index) * 0.5)
        }

        frames.add(stop)
        func edge(frames: *Array!{f64}, frame, start, stop: f64)
        {
            for side in [frame - SeamOffset, frame, frame + SeamOffset] where side > start and side < stop
            {
                frames.add(side)
            }
        }

        for ref layer in .layers
        {
            for ref strip in layer.strips
            {
                edge(frames, strip.start, start, stop)
                edge(frames, strip.end, start, stop)
                edge(frames, strip.start + strip.blendIn, start, stop)
                edge(frames, strip.end - strip.blendOut, start, stop)
                var length = strip.actionEnd - strip.actionStart
                length = Math.abs(length) < 1e-5 ? 1 : length
                let period = length * strip.scale
                if period <= 0
                {
                    continue
                }

                var repetition = 0_u64
                while strip.start + cast(f64, repetition) * period < strip.end
                {
                    let origin = strip.start + cast(f64, repetition) * period
                    edge(frames, origin, start, stop)
                    for ref curve in strip.curves
                    {
                        for ref key in curve.keys
                        {
                            let local = strip.flags & ReverseStrip ? strip.actionEnd - key.point.frame
                                        : key.point.frame - strip.actionStart
                            if local >= 0 and local <= length and origin + local * strip.scale <= strip.end
                            {
                                edge(frames, origin + local * strip.scale, start, stop)
                            }
                        }
                    }

                    repetition += 1
                    if frames.count > maxTimelineSamples() or repetition > maxTimelineSamples()
                    {
                        return false
                    }

                    try checkImportCancellation("Blender")
                }
            }
        }

        frames.sort()
        return frames.count <= maxTimelineSamples() * 2
    }

    private mtd const evaluate(path: string, frame: f64)->[4] f64
    {
        let kind = mixKind(path)
        var values: [4] f64 = [defaultValue(path, 0), defaultValue(path, 1), defaultValue(path, 2), defaultValue(path, 3)]
        for ref layer in .layers
        {
            let choice = layer.active(frame)
            if not choice.valid
            {
                continue
            }

            let strip     = ref layer.strips[choice.index]
            let influence = strip.influenceAt(frame, choice.sampled)
            if influence <= 0
            {
                continue
            }

            let time = strip.actionFrame(frame, choice.sampled)
            var upper: [4] f64 = [defaultValue(path, 0), defaultValue(path, 1), defaultValue(path, 2), defaultValue(path, 3)]
            var written: [4] bool
            var writes = false
            for ref curve in strip.curves where curve.component < 4 and curve.path == path
            {
                upper[curve.component]   = curve.sample(time)
                written[curve.component] = true
                writes                   = true
            }

            if not writes
            {
                continue
            }

            if strip.blend == CombineBlend and kind == .Quaternion
            {
                values = combinedRotation(values, upper, influence)
                continue
            }

            for component in 4 where written[component]
            {
                let lower = values[component]
                let value = upper[component]
                switch strip.blend
                {
                case AddBlend:      values[component] = lower + value * influence
                case SubtractBlend: values[component] = lower - value * influence
                case MultiplyBlend: values[component] = influence * (lower * value) + (1 - influence) * lower

                case CombineBlend:
                    if kind == .Multiplicative
                    {
                        values[component] = lower * Math.pow(value, influence)
                    }
                    else
                    {
                        values[component] = lower + (value - defaultValue(path, component)) * influence
                    }

                default: values[component] = lower * (1 - influence) + value * influence
                }
            }
        }

        return values
    }
}

impl FCurve
{
    // Adds a linear key, dropping the previous one when it lies on the line to this one.
    mtd addReduced(frame, value: f64)
        where ends .keys
    {
        let point = CurvePoint{frame, value}
        if .keys.count >= 2
        {
            let previous = .keys[.keys.count - 2].point
            let middle   = .keys.back().point
            let slope    = (value - previous.value) / (frame - previous.frame)
            let expected = previous.value + slope * (middle.frame - previous.frame)
            if Math.abs(expected - middle.value) <= 1e-7 * (1 + Math.abs(middle.value))
            {
                .keys[.keys.count - 1] = {point: point, before: point, after: point}
                return
            }
        }

        if .keys.count and frame <= .keys.back().point.frame
        {
            return
        }

        .keys.add({point: point, before: point, after: point})
    }
}
