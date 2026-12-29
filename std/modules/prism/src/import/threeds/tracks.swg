#global #[Swag.StrictSafety]
#global namespace ThreeDs

using Core, Core.Math

impl Track
{
    mtd const isAnimated()->bool => .keys.count > 1

    // Returns the key at or before `frame`, the first one before them all, and how far `frame` is
    // toward the next key, the ease of both included.
    private mtd const place(frame: f64)->struct {key: u64, share: f32}
    {
        var time  = frame
        let first = cast(f64, .keys.front().frame)
        let last  = cast(f64, .keys.back().frame)
        if .repeats and time > last and last > first
        {
            time = time - Math.floor((time - first) / (last - first)) * (last - first)
        }

        var low  = 0_u64
        var high = .keys.count
        while high - low > 1
        {
            let middle = (low + high) / 2
            if cast(f64, .keys[middle].frame) <= time
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        if low + 1 == .keys.count or time <= .keys[low].frame
        {
            return {low, 0}
        }

        let start = cast(f64, .keys[low].frame)
        let share = cast(f32, (time - start) / (.keys[low + 1].frame - start))
        return {low, eased(share, .keys[low].easeFrom, .keys[low + 1].easeTo)}
    }

    // Returns the first `width` numbers at `frame`, along a Kochanek-Bartels spline. `rest` stands for
    // a track without keys.
    mtd const valueAt(frame: f64, rest: Vector3)->Vector3
    {
        if .keys.isEmpty()
        {
            return rest
        }

        let place = .place(frame)
        let from  = .vectorOf(place.key)
        if place.share == 0
        {
            return from
        }

        let next  = .vectorOf(place.key + 1)
        let leave = .tangentAt(place.key, isLeaving: true)
        let reach = .tangentAt(place.key + 1, isLeaving: false)
        let t     = place.share
        let t2    = t * t
        let t3    = t2 * t
        return from * (2 * t3 - 3 * t2 + 1) + next * (3 * t2 - 2 * t3) + leave * (t3 - 2 * t2 + t) + reach * (t3 - t2)
    }

    private mtd const vectorOf(key: u64)->Vector3 => {.keys[key].value[0], .keys[key].value[1], .keys[key].value[2]}

    // Returns the tangent of key `index`, over the segment after it when `isLeaving`, else over the one
    // before.
    private mtd const tangentAt(index: u64, isLeaving: bool)->Vector3
    {
        let key         = ref .keys[index]
        let value       = .vectorOf(index)
        let hasPrevious = index > 0
        let hasNext     = index + 1 < .keys.count
        let before      = hasPrevious ? value - .vectorOf(index - 1) : .vectorOf(index + 1) - value
        let after       = hasNext ? .vectorOf(index + 1) - value : before
        let side        = isLeaving ? 1 + key.continuity : 1 - key.continuity
        let other       = isLeaving ? 1 - key.continuity : 1 + key.continuity
        let result      = (before * (other * (1 + key.bias)) + after * (side * (1 - key.bias))) * ((1 - key.tension) / 2)
        if not hasPrevious or not hasNext
        {
            return result
        }

        // Keys that are not evenly spread share the speed of the mean segment.
        let earlier = cast(f32, cast(f64, key.frame) - .keys[index - 1].frame)
        let later   = cast(f32, cast(f64, .keys[index + 1].frame) - key.frame)
        return result * (2 * (isLeaving ? later : earlier) / (earlier + later))
    }

    // Returns the rotation at `frame`. Each key turns from the one before, evenly from one to the next.
    mtd const rotationAt(frame: f64, turns: *const Array!{Quaternion})->Quaternion
    {
        if .keys.isEmpty()
        {
            return Quaternion.Identity
        }

        let place = .place(frame)
        let from  = turns[place.key]
        return place.share == 0 ? from : .turnOf(place.key + 1, place.share).multiply(from).normalized()
    }

    // Returns the rotation of each key.
    mtd const turns()->Array!{Quaternion}
    {
        var result: #returntype
        for index in .keys.count
        {
            let turn = .turnOf(index, 1)
            result.add(index ? turn.multiply(result.back()).normalized() : turn)
        }

        return result
    }

    // Returns the turn that key `index` adds, times `share`.
    private mtd const turnOf(index: u64, share: f32)->Quaternion
    {
        let axis = .vectorOf(index).normalizedOrZero()
        return axis.isZero() ? Quaternion.Identity : Quaternion.fromAxisAngle(axis, RotationSign * .keys[index].value[3] * share)
    }

    // Adds to `frames` those where the track needs a value, from `from` up to `last`.
    mtd const listFrames(frames: *Array!{f64}, from, last: f64)
        where ends frames
    {
        if .keys.count < 2
        {
            return
        }

        // Splines and turns are followed frame by frame, or in a bounded number of steps.
        const MaxSteps = 4096_f64
        // The keys before `from` only shape the value there.
        let first = Math.max(cast(f64, .keys.front().frame), from)
        let stop  = .repeats ? Math.max(last, .keys.back().frame) : cast(f64, .keys.back().frame)
        frames.add(first)
        if stop < first
        {
            return
        }

        let step = Math.max(Math.ceil((stop - first) / MaxSteps), 1_f64)
        for key in .keys where key.frame > first
        {
            frames.add(key.frame)
        }

        for index in cast(u64, (stop - first) / step) + 1
        {
            frames.add(first + step * cast(f64, index))
        }
    }
}

// Angles turn clockwise around their axis when it points to the viewer.
private const RotationSign = -1_f32

// Returns `share` slowed down near the ends of a segment by the ease of its keys.
private func eased(share, from, until_: f32)->f32
{
    var start = Math.max(from, 0)
    var stop  = Math.max(until_, 0)
    let sum   = start + stop
    if sum == 0
    {
        return share
    }

    if sum > 1
    {
        start /= sum
        stop  /= sum
    }

    // The speed grows over `start`, holds, then falls over `stop`.
    let speed = 1 / (2 - start - stop)
    if share < start
    {
        return speed / start * share * share
    }

    if share < 1 - stop
    {
        return speed * (2 * share - start)
    }

    let rest = 1 - share
    return stop == 0 ? 1 : 1 - speed / stop * rest * rest
}
