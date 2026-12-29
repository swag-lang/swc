#global #[Swag.StrictSafety]
#global namespace Collada

using Core, Core.Math, Usd

// How a curve goes from one key to the next.
enum CurveMode
{
    Step
    Linear
    Bezier
}

// The keys of a `sampler` element. A key holds `width` numbers, each with two control points when the
// curve bends.
struct Curve
{
    times:  Array!{f32}     // Strictly increasing.
    values: Array!{f32}
    modes:  Array!{CurveMode}     // How the curve leaves each key.
    width:  u64
    arrive: Array!{Vector2}     // Time and value of the control point before each number, for a curve that bends.
    leave:  Array!{Vector2}     // The same after each number.
}

impl Curve
{
    // Reads the `sampler` element, which gives no key when it has no values.
    func read(document: *const Document, element: u32)->Curve fail
    {
        var result: #returntype
        var inputs: [5] Source     // Times, values, modes, control points before then after the keys.
        const Names: [?] string = ["INPUT", "OUTPUT", "INTERPOLATION", "IN_TANGENT", "OUT_TANGENT"]
        for input in document.children(element, "input")
        {
            let origin = document.target(input, "source", "source")
            for name, index in Names where origin != NoElement and document.attribute(input, "semantic") == name
            {
                inputs[index] = try Source.read(document, origin, asNames: name == "INTERPOLATION")
            }
        }

        let times  = ref inputs[0]
        let values = ref inputs[1]
        result.width = values.width
        let count = Math.min(times.count, values.count)
        for index in count
        {
            // Of keys at the same time, the first one stays.
            let time = times.at(index, 0)
            if not result.times.isEmpty() and time <= result.times.back()
            {
                continue
            }

            result.times.add(time)
            var mode      = CurveMode.Linear
            var isHermite = false
            if index < inputs[2].names.count
            {
                switch inputs[2].names[index]
                {
                case "STEP":
                    mode = .Step

                case "BEZIER":
                    mode = .Bezier

                case "HERMITE":
                    mode      = .Bezier
                    isHermite = true

                default:
                    break
                }
            }

            result.modes.add(mode)
            let next     = index + 1 < count ? times.at(index + 1, 0) : time
            let previous = index ? times.at(index - 1, 0) : time
            for part in result.width
            {
                let value = values.at(index, part)
                result.values.add(value)
                if inputs[3].count == 0 and inputs[4].count == 0
                {
                    continue
                }

                // Without control points, a segment is straight.
                let before = controlOf(ref inputs[3], index, part, result.width, {(previous - time) / 3, 0})
                let after  = controlOf(ref inputs[4], index, part, result.width, {(next - time) / 3, 0})
                let origin = Vector2{time, value}
                if isHermite
                {
                    // Tangents of a Hermite curve, both along the time.
                    result.arrive.add(origin - before.point / 3)
                    result.leave.add(origin + after.point / 3)
                    continue
                }

                result.arrive.add(before.isGiven ? before.point : origin + before.point)
                result.leave.add(after.isGiven ? after.point : origin + after.point)
            }
        }

        return result
    }

    // Returns the control point that `source` gives to number `part` of key `index`, or `fallback`.
    private func controlOf(source: *const Source, index, part, width: u64, fallback: Vector2)->struct {point: Vector2, isGiven: bool}
    {
        if index >= source.count
        {
            return {fallback, false}
        }

        // A time and a value for each number, or one time for all of them.
        if source.width == width * 2
        {
            return {{source.at(index, part * 2), source.at(index, part * 2 + 1)}, true}
        }

        if source.width == width + 1
        {
            return {{source.at(index, 0), source.at(index, part + 1)}, true}
        }

        return {fallback, false}
    }

    // Returns the last key at or before `time`, or the first one.
    mtd const keyAt(time: f32)->u64
    {
        var low  = 0_u64
        var high = .times.count
        while high - low > 1
        {
            let middle = (low + high) / 2
            if .times[middle] <= time
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Writes the value at `time` of the segment that starts at or before `from` to `result`, whose
    // count is the width. `isMatrix` tells that the numbers are those of one transform.
    mtd const evaluate(from, time: f32, isMatrix: bool, result: [..] f32)
    {
        let key   = .keyAt(from)
        let first = key * .width
        let start = .times[key]
        for ref value, part in result
        {
            deref value = .values[first + part]
        }

        if from < start or key + 1 == .times.count or .modes[key] == .Step
        {
            return
        }

        let end    = .times[key + 1]
        let factor = Math.saturate((time - start) / (end - start))
        if factor == 0
        {
            return
        }

        let next = first + .width
        if isMatrix and factor < 1
        {
            blendMatrices(.values[first until next], .values[next until next + .width], factor, result)
            return
        }

        let isBent = .modes[key] == .Bezier and .leave.count == .values.count
        for ref value, part in result
        {
            let a = .values[first + part]
            let b = .values[next + part]
            if not isBent
            {
                deref value = a + (b - a) * factor
                continue
            }

            let leave  = .leave[first + part]
            let arrive = .arrive[next + part]
            let place  = placeAt(factor, (leave.x - start) / (end - start), (arrive.x - start) / (end - start))
            let rest   = 1 - place
            deref value = rest * rest * rest * a +
                          3 * rest * rest * place * leave.y +
                          3 * rest * place * place * arrive.y +
                          place * place * place * b
        }
    }
}

// Returns the parameter where a Bezier curve from 0 to 1 with the control points `first` and `second`
// reaches `target`.
private func placeAt(target, first, second: f32)->f32
{
    const Steps = 24
    let a    = Math.saturate(first)
    let b    = Math.saturate(second)
    var low  = 0_f32
    var high = 1_f32
    for _ in Steps
    {
        let middle = (low + high) / 2
        let rest   = 1 - middle
        let value  = 3 * rest * rest * middle * a + 3 * rest * middle * middle * b + middle * middle * middle
        if value < target
        {
            low = middle
        }
        else
        {
            high = middle
        }
    }

    return (low + high) / 2
}

// Blends two transforms of 16 numbers, which turn rather than shrink from one to the other.
private func blendMatrices(from, target: [..] const f32, factor: f32, result: [..] f32)
{
    func placementOf(values: [..] const f32)->Placement
    {
        var affine: Affine
        for row in 4
        {
            for column in 3
            {
                affine.m[row, column] = values[column * 4 + row]
            }
        }

        return affine.decomposed().placement
    }

    let start = placementOf(from)
    let end   = placementOf(target)
    var blend: Placement
    blend.rotation = start.rotation.slerp(end.rotation, factor)
    for axis in 3
    {
        blend.translation[axis] = start.translation[axis] + (end.translation[axis] - start.translation[axis]) * factor
        blend.scale[axis]       = start.scale[axis] + (end.scale[axis] - start.scale[axis]) * factor
    }

    let affine = Affine.ofPlacement(blend)
    for row in 4
    {
        for column in 3
        {
            result[column * 4 + row] = cast(f32, affine.m[row, column])
        }

        result[12 + row] = row == 3 ? 1 : 0
    }
}
