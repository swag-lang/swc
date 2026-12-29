#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// Where a time falls among the keyframes of a sampler.
struct KeySpan
{
    key:    u64     // Keyframe at or before the time; the first one before it.
    next:   u64     // Keyframe after `key`, or `key` itself at either end.
    factor: f32     // Position of the time between the two, from 0 to 1.
    delta:  f32     // Seconds between the two keyframes, zero at either end.
}

// Returns the span of `times` that holds `time`. Before the first keyframe and after the last,
// the span is that keyframe alone, so the value holds, as glTF asks.
func findSpan(times: [..] const f32, time: f32)->KeySpan
{
    let count = times.count
    if count == 1 or time <= times[0]
    {
        return {0, 0, 0, 0}
    }

    if time >= times[count - 1]
    {
        return {count - 1, count - 1, 0, 0}
    }

    // The last keyframe at or before the time.
    var low  = 0_u64
    var high = count - 1
    while high - low > 1
    {
        let middle = (low + high) / 2
        if times[middle] <= time
        {
            low = middle
        }
        else
        {
            high = middle
        }
    }

    let delta = times[high] - times[low]
    return {low, high, delta > 0 ? (time - times[low]) / delta : 1, delta}
}

// Writes the value of `sampler` at `time` into `result`, `sampler.components` numbers.
//
// `Linear` blends the two keyframes component by component; rotations use
// [[sampleRotation]] instead. `CubicSpline` evaluates the Hermite spline of glTF with the
// tangents scaled by the time between the keyframes.
func sampleValues(sampler: *const AnimationSampler, time: f32, result: [..] f32)
{
    let components = cast(u64, sampler.components)
    let values     = sampler.values.toSlice()
    let span       = findSpan(sampler.times.toSlice(), time)
    switch sampler.interpolation
    {
    case .Step:
        let key = span.key * components
        for component in components
        {
            result[component] = values[key + component]
        }

    case .Linear:
        let t     = span.factor
        let start = span.key * components
        let end   = span.next * components
        for component in components
        {
            let first  = values[start + component]
            let second = values[end + component]
            result[component] = first + (second - first) * t
        }

    case .CubicSpline:

        // Each keyframe stores the in-tangent, the value, then the out-tangent.
        let t            = span.factor
        let t2           = t * t
        let t3           = t2 * t
        let start        = span.key * components * 3
        let end          = span.next * components * 3
        let h00          = 2 * t3 - 3 * t2 + 1
        let h10          = (t3 - 2 * t2 + t) * span.delta
        let h01          = -2 * t3 + 3 * t2
        let h11          = (t3 - t2) * span.delta
        let valueStart   = start + components
        let tangentStart = start + components * 2
        let valueEnd     = end + components
        for component in components
        {
            let value      = values[valueStart + component]
            let outTangent = values[tangentStart + component]
            let nextIn     = values[end + component]
            let nextValue  = values[valueEnd + component]
            result[component] = h00 * value + h10 * outTangent + h01 * nextValue + h11 * nextIn
        }
    }
}

// Returns the value of `sampler`, a sampler of one component, at the last keyframe `time` reached,
// whatever its interpolation: a visibility jumps from one keyframe to the next.
func sampleHeld(sampler: *const AnimationSampler, time: f32)->f32
{
    let key = findSpan(sampler.times.toSlice(), time).key
    return sampler.values[sampler.interpolation == .CubicSpline ? key * 3 + 1 : key]
}

// Returns the rotation of `sampler`, a sampler of four components, at `time`, as a unit
// quaternion.
//
// `Linear` interpolates spherically along the shorter arc, as glTF asks for rotations. `Step`
// holds a keyframe, and `CubicSpline` evaluates the spline on the four components, then
// normalizes the result.
func sampleRotation(sampler: *const AnimationSampler, time: f32)->Quaternion
{
    if sampler.interpolation != .Linear
    {
        var values: [4] f32
        sampleValues(sampler, time, values)
        return Quaternion{values[0], values[1], values[2], values[3]}.normalized()
    }

    let values = sampler.values.toSlice()
    let span   = findSpan(sampler.times.toSlice(), time)
    let a      = span.key * 4
    let b      = span.next * 4
    let start  = Quaternion{values[a], values[a + 1], values[a + 2], values[a + 3]}
    if span.key == span.next
    {
        return start.normalized()
    }

    let end = Quaternion{values[b], values[b + 1], values[b + 2], values[b + 3]}
    return Quaternion.slerp(start, end, span.factor).normalized()
}

// Returns the transform that scales by `scale`, rotates by the unit `rotation`, then translates
// by `translation`, for row vectors: [[Core.Math.Matrix4x4.createTRS]] without its products.
func composeTransform(translation: Vector3, rotation: Quaternion, scale: Vector3)->Matrix4x4
{
    var result = rotation.toMatrix4x4()
    let factors: [3] f32 = [scale.x, scale.y, scale.z]
    for row in 3
    {
        result.m[row, 0] *= factors[row]
        result.m[row, 1] *= factors[row]
        result.m[row, 2] *= factors[row]
    }

    result.m[3, 0] = translation.x
    result.m[3, 1] = translation.y
    result.m[3, 2] = translation.z
    return result
}
