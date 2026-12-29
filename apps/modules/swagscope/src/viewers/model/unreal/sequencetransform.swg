#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

// Sequencer stores TRS axes separately. The saved relative transform supplies the absent axes.
func sequenceTransform(package: *const Package, section: ObjectExport, range: SequenceRange, seconds: f64,
                       component: *const Component)->Array!{Prism.AnimationSampler} fail
{
    var channels: [9] SequenceCurve
    var reader = try package.objectData(section)
    try package.beginObjectProperties(ref reader)
    var property: Property
    var coversPlayback = false
    while try package.readProperty(ref reader, ref property)
    {
        var field = Archive{bytes: property.data}
        let name = package.name(property.nameIndex)
        switch name
        {
        case "SectionRange":
            let sectionRange = try sequenceRange(ref field)
            coversPlayback = sectionRange.start <= range.start and sectionRange.end >= range.end

        case "bIsActive", "BlendType", "Easing":
            try validateSequenceSection(package, property)

        case "bUseQuaternionInterpolation":
            if property.truth
            {
                fail UnsupportedFormatError{"The transform section uses Unreal quaternion interpolation."}
            }

        case "TransformMask", "ManualWeight":
            fail UnsupportedFormatError{"The transform section uses an explicit mask or weight."}

        case "Translation", "Rotation", "Scale":
            if property.arrayIndex >= 3
            {
                fail InvalidFormatError{"Invalid Sequencer transform axis."}
            }
            let axis = (name == "Translation" ? 0_u32 : (name == "Rotation" ? 3_u32 : 6_u32)) + property.arrayIndex
            channels[axis] = try readSequenceCurve(ref field, range, seconds, wide: true, allowDefault: true)

        default: break
        }
    }

    if not coversPlayback
    {
        fail UnsupportedFormatError{"The transform section does not cover the sequence playback range."}
    }

    // Work in Unreal axis order until the completed sample can be transformed into Prism space.
    let position = component.translation * 100
    let rotation = component.rotation
    let scale = component.scale
    var translation = try bakeSequenceTransform(channels[until 3], {position.x, position.z, position.y}, .Translation, range, seconds)
    var orientation = try bakeSequenceTransform(channels[3 until 6], {rotation.z, rotation.x, rotation.y}, .Rotation, range, seconds)
    var size = try bakeSequenceTransform(channels[6 until 9], {scale.x, scale.z, scale.y}, .Scale, range, seconds)
    var result: Array!{Prism.AnimationSampler}
    result.add(#move translation)
    result.add(#move orientation)
    result.add(#move size)
    return #move result
}

func bakeSequenceTransform(channels: [..] const SequenceCurve, rest: Vector3, path: Prism.AnimationPath,
                                   range: SequenceRange, seconds: f64)->Prism.AnimationSampler fail
{
    var result = Prism.AnimationSampler{components: path.components()}
    var sourceTimes: Array!{f32}
    var haveMode = false
    var defaults = [rest.x, rest.y, rest.z]
    for ref curve, axis in channels
    {
        if curve.hasDefault
        {
            defaults[axis] = curve.defaultValue
        }

        if curve.sampler.times.isEmpty()
        {
            continue
        }

        if haveMode and curve.sampler.interpolation != result.interpolation
        {
            fail UnsupportedFormatError{"Sequencer transform axes mix step and continuous keys."}
        }

        haveMode = true
        result.interpolation = curve.sampler.interpolation
        sourceTimes.add(curve.sampler.times.toSlice())
    }

    if sourceTimes.isEmpty() and defaults[0] == rest.x and defaults[1] == rest.y and defaults[2] == rest.z
    {
        return result
    }

    let duration = cast(f32, (cast(f64, range.end) - cast(f64, range.start)) * seconds)
    sourceTimes.add([0_f32, duration])
    sourceTimes.sort(func(a, b) => a < b ? -1 : (a > b ? 1 : 0))

    var previous = sequenceAxes(channels, defaults, 0)
    var previousTime = 0_f32
    try addTransformKey(ref result, path, previousTime, previous)
    for time in sourceTimes where time > previousTime
    {
        try checkCancellation()
        let current = sequenceAxes(channels, defaults, time)
        // Linear HPR in Unreal follows a different path from slerp. Short segments preserve
        // authored turns (even past 180 degrees) and keep the path close between source keys.
        var steps = 1_u32
        if path == .Rotation and result.interpolation == .Linear
        {
            let delta = current - previous
            let angle = Math.abs(delta.x) + Math.abs(delta.y) + Math.abs(delta.z)
            if not Math.isFinite(angle) or angle > 131072
            {
                fail UnsupportedFormatError{"The Unreal rotation changes too far within one key interval."}
            }
            steps = Math.max(1_u32, cast(u32, Math.ceil(angle / 4)))
        }

        if result.times.count + steps > 65536
        {
            fail OverflowError{"The resampled Unreal transform exceeds the keyframe budget."}
        }

        for index in steps
        {
            let weight = cast(f32, index + 1) / cast(f32, steps)
            let sampleTime = index + 1 == steps ? time : Math.lerp(previousTime, time, weight)
            if sampleTime > result.times.back()
            {
                let value = index + 1 == steps ? current : previous + (current - previous) * weight
                try addTransformKey(ref result, path, sampleTime, value)
            }
        }

        previous = current
        previousTime = time
    }

    return #move result
}

private func sequenceAxes(curves: [..] const SequenceCurve, defaults: [3] f32, time: f32)->Vector3
{
    var value = defaults
    for ref curve, axis in curves where not curve.sampler.times.isEmpty()
    {
        let times = ref curve.sampler.times
        let values = ref curve.sampler.values
        var lower = 0_u64
        var upper = times.count - 1
        while lower < upper
        {
            let middle = lower + (upper - lower + 1) / 2
            if times[middle] <= time
            {
                lower = middle
            }
            else
            {
                upper = middle - 1
            }
        }

        value[axis] = values[lower]
        if curve.sampler.interpolation == .Linear and time > times[lower] and lower + 1 < times.count
        {
            let weight = (time - times[lower]) / (times[lower + 1] - times[lower])
            value[axis] = Math.lerp(values[lower], values[lower + 1], weight)
        }
    }

    return {value[0], value[1], value[2]}
}

private func addTransformKey(sampler: *Prism.AnimationSampler, path: Prism.AnimationPath, time: f32, value: Vector3) fail
{
    if not value.isFinite()
    {
        fail InvalidFormatError{"An Unreal transform sample is nonfinite."}
    }

    sampler.times.add(time)
    if path == .Rotation
    {
        let rotation = unrealRotation({value.y, value.z, value.x})
        sampler.values.add([rotation.x, rotation.y, rotation.z, rotation.w])
    }
    else
    {
        let factor = path == .Translation ? 0.01_f32 : 1_f32
        sampler.values.add([value.x * factor, value.z * factor, value.y * factor])
    }
}
