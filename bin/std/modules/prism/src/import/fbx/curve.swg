#global namespace Fbx

using Core, Core.Math

// Units of time in one second.
const TicksPerSecond = 46186158000_f64

// Times further than this from zero, about a year and a half, are refused.
const MaxKeyTime = 1_s64 << 61

private const MaxCurveKeys = 4 * 1024 * 1024_u64

private enum KeyFlags: u32
{
    Constant         = 0x0000_0002
    Cubic            = 0x0000_0008
    ConstantNext     = 0x0000_0100     // On a constant key: the segment holds the value of its end.
    Tcb              = 0x0000_0200     // On a cubic key: the file states a tension, a continuity and a bias.
    User             = 0x0000_0400     // On a cubic key: the file states the slopes.
    FlatNearEqual    = 0x0000_1000     // On an automatic key: flat beside a key of equal value.
    TimeIndependent  = 0x0000_2000     // On an automatic key: along the neighbors, whatever their distances.
    NoOvershoot      = 0x0000_4000     // On an automatic key: the slope stays within the neighbors.
    WeightedRight    = 0x0100_0000
    WeightedNextLeft = 0x0200_0000
}

// Keys closer than this in value count as equal for `FlatNearEqual`.
private const NearEqual = 0.001_f64

private enum Segment
{
    Linear
    Hold         // The value at the start of the segment, up to its end.
    HoldNext     // The value at the end of the segment, right after its start.
    Cubic
}

// A key, and the segment from it to the next one.
private struct CurveKey
{
    time:        s64     // In ticks.
    value:       f64
    segment:     Segment
    flags:       u32
    rightSlope:  f64     // Slope per second leaving the key. As stored, a bias on an automatic key.
    leftSlope:   f64     // Slope per second reaching the key.
    bias:        f64     // On a `Tcb` key: how much the tangents lean on the segment before.
    rightWeight: f64     // Share of the segment covered by the tangent leaving the key.
    nextWeight:  f64     // Share of the segment covered by the tangent reaching the next key.
}

// One animated number.
struct Curve
{
    keys: Array!{CurveKey}
}

impl Curve
{
    func read(graph: *const ObjectGraph, object: u32)->Curve fail
    {
        let document = graph.document
        let times    = try document.integers(graph.member(object, "KeyTime"), MaxCurveKeys)
        let values   = try document.reals(graph.member(object, "KeyValueFloat"), MaxCurveKeys)
        let flags    = try document.integers(graph.member(object, "KeyAttrFlags"), MaxCurveKeys)
        var data     = try document.reals(graph.member(object, "KeyAttrDataFloat"), MaxCurveKeys * 4)
        let repeats  = try document.integers(graph.member(object, "KeyAttrRefCount"), MaxCurveKeys)
        if values.count != times.count
        {
            fail invalidError("FBX curve % has % values for % keys", graph.idOf(object), values.count, times.count)
        }

        if repeats.count != flags.count or data.count < flags.count * 4
        {
            fail invalidError("FBX curve % has incomplete key attributes", graph.idOf(object))
        }

        restoreFloats(ref data)

        // Consecutive keys with the same attributes share one record.
        var result: #returntype
        var record    = 0_u64
        var remaining = repeats.isEmpty() ? 0 : repeats[0]
        result.keys.reserve(times.count)
        for time, index in times
        {
            while remaining <= 0 and record + 1 < flags.count
            {
                record    += 1
                remaining = repeats[record]
            }

            remaining -= 1
            if (index and time <= result.keys.back().time) or
               time < -MaxKeyTime or
               time > MaxKeyTime or
               not Math.isFinite(values[index])
            {
                fail invalidError("FBX curve % has keys out of order or not finite", graph.idOf(object))
            }

            var key = CurveKey{time: time, value: values[index], rightWeight: 1.0 / 3, nextWeight: 1.0 / 3}
            if record < flags.count
            {
                key.flags      = cast(u32, flags[record] & 0xFFFF_FFFF)
                key.rightSlope = finite(data[record * 4])
                key.leftSlope  = finite(data[record * 4 + 1])     // Moved to the next key below.
                key.bias       = finite(data[record * 4 + 2])
                let weights    = cast #bit(u32, cast(f32, data[record * 4 + 2]))
                let isWeighted = not key.has(.Cubic) or not key.has(.Tcb)     // Else this is the bias.
                if isWeighted and key.has(.WeightedRight)
                {
                    key.rightWeight = Math.min(cast(f64, weights & 0xFFFF) / 10000, 1)
                }

                if isWeighted and key.has(.WeightedNextLeft)
                {
                    key.nextWeight = Math.min(cast(f64, weights >> 16) / 10000, 1)
                }
            }

            if key.has(.Constant)
            {
                key.segment = key.has(.ConstantNext) ? .HoldNext : .Hold
            }
            else if key.has(.Cubic)
            {
                key.segment = .Cubic
            }

            result.keys.add(key)
        }

        result.solveSlopes()
        return result
    }

    // Gives each key the slope reaching it, which the file stores on the key before, and computes
    // the slopes of the keys that leave them to the application.
    private mtd solveSlopes()
    {
        var reaching       = 0_f64
        var reachingWeight = 1.0_f64 / 3
        for index in .keys.count
        {
            let key    = ref .keys[index]
            let stored = key.leftSlope
            key.leftSlope = reaching
            reaching      = stored
            if key.has(.Cubic) and key.has(.Tcb)
            {
                .solveTcb(index, tension: key.rightSlope, continuity: stored)
                reaching = 0
            }
            else if key.has(.Cubic) and not key.has(.User)
            {
                // The two sides of an automatic key store its bias with opposite signs.
                key.leftSlope  = .automaticSlope(index, -key.leftSlope, reachingWeight)
                key.rightSlope = .automaticSlope(index, key.rightSlope, reachingWeight)
            }

            reachingWeight = key.nextWeight
        }
    }

    // Returns the slope of the segment that starts at key `index`, zero outside the curve.
    private mtd const segmentSlope(index: u64)->f64
    {
        if index + 1 >= .keys.count
        {
            return 0
        }

        return (.keys[index + 1].value - .keys[index].value) / seconds(.keys[index].time, .keys[index + 1].time)
    }

    // Computes both slopes of key `index` as a Kochanek-Bartels spline does. The only segment beside
    // an end key counts in full instead of half.
    private mtd solveTcb(index: u64, tension, continuity: f64)
    {
        let key    = ref .keys[index]
        let before = index ? .segmentSlope(index - 1) : 0
        let after  = .segmentSlope(index)
        let isEdge = index == 0 or index + 1 == .keys.count
        let factor = (isEdge ? 1.0 : 0.5) * (1 - tension)
        let lead   = factor * (1 + key.bias)
        let trail  = factor * (1 - key.bias)
        key.leftSlope  = finite(lead * (1 - continuity) * before + trail * (1 + continuity) * after)
        key.rightSlope = finite(lead * (1 + continuity) * before + trail * (1 - continuity) * after)
    }

    // Returns the slope of the automatic key `index` for one of its sides.
    //
    // `bias` is a percentage that pulls the slope toward that of the segment after the key, or
    // before it when negative. `leftWeight` is the share of the segment before the key that its
    // tangent covers.
    private mtd const automaticSlope(index: u64, bias, leftWeight: f64)->f64
    {
        let key    = ref .keys[index]
        let isEdge = index == 0 or index + 1 == .keys.count
        if .keys.count < 2 or (isEdge and key.has(.NoOvershoot))
        {
            return 0
        }

        if key.has(.FlatNearEqual) and
           ((index and Math.abs(.keys[index - 1].value - key.value) <= NearEqual) or
            (index + 1 < .keys.count and Math.abs(.keys[index + 1].value - key.value) <= NearEqual))
        {
            return 0
        }

        // Beyond 500 percent, a bias also steepens the slope by an amount of its own.
        let isBiased = not key.has(.TimeIndependent)
        let excess   = isBiased ? Math.max(Math.abs(bias) / 100 - 5, 0) : 0
        let extra    = 40 * excess * excess
        if isEdge
        {
            return finite(.segmentSlope(index ? index - 1 : 0) + (bias > 0 ? extra : -extra))
        }

        let before = ref .keys[index - 1]
        let after  = ref .keys[index + 1]
        let left   = .segmentSlope(index - 1)
        let right  = .segmentSlope(index)
        var slope  = (after.value - before.value) / seconds(before.time, after.time)
        if isBiased
        {
            // Halfway to the slope of a parabola through the three keys.
            let position = seconds(before.time, key.time) / seconds(before.time, after.time)
            slope = (slope + left * (1 - position) + right * position) / 2

            let target = bias > 0 ? right : left
            let toward = Math.abs(target - slope) > 1.0e-5 ? target - slope : bias
            slope += (target - slope) * Math.abs(bias) / 100 + (toward > 0 ? extra : -extra)
        }

        if not key.has(.NoOvershoot)
        {
            return finite(slope)
        }

        // The handle of a tangent stays within the values of its segment.
        let direction = slope >= 0 ? 1.0_f64 : -1
        let leftMost  = leftWeight > 0 ? Math.max(direction * left / leftWeight, 0) : 0
        let rightMost = key.rightWeight > 0 ? Math.max(direction * right / key.rightWeight, 0) : 0
        return finite(direction * Math.min(direction * slope, Math.min(leftMost, rightMost)))
    }

    // Returns the index of the last key at or before `time`, zero before the first one.
    private mtd const keyAt(time: s64)->u64
    {
        var low  = 0_u64
        var high = .keys.count
        while high - low > 1
        {
            let middle = (low + high) / 2
            if .keys[middle].time <= time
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

    // Returns the value at `time`, held before the first key and after the last one.
    mtd const evaluate(time: s64)->f64
    {
        let index = .keyAt(time)
        let key   = ref .keys[index]
        if time <= key.time or index + 1 == .keys.count
        {
            return key.value
        }

        let next     = ref .keys[index + 1]
        let duration = seconds(key.time, next.time)
        let factor   = seconds(key.time, time) / duration
        switch #complete key.segment
        {
        case .Hold:     return key.value
        case .HoldNext: return next.value
        case .Linear:   return key.value + (next.value - key.value) * factor
        case .Cubic:    break
        }

        // The segment is a Bezier curve whose handles advance in time by the tangent weights.
        let handle1 = key.rightWeight
        let handle2 = 1 - key.nextWeight
        var low     = 0_f64
        var high    = 1_f64
        var at      = factor
        for 48
        {
            let error = bezier(0, handle1, handle2, 1, at) - factor
            if Math.abs(error) < 1.0e-9
            {
                break
            }

            if error > 0
            {
                high = at
            }
            else
            {
                low = at
            }

            at = (low + high) / 2
        }

        return bezier(key.value,
                      key.value + key.rightSlope * key.rightWeight * duration,
                      next.value - next.leftSlope * key.nextWeight * duration,
                      next.value,
                      at)
    }

    // Returns how many straight pieces stand for the curve between two times no key separates.
    // An angle also needs short turns, as a rotation is blended along its shortest arc.
    mtd const piecesBetween(start, end: s64, angle: bool)->f64
    {
        const PiecesPerSecond = 30_f64
        const DegreesPerPiece = 10_f64
        let index = .keyAt(start)
        let key   = ref .keys[index]
        if index + 1 == .keys.count or
           end <= key.time or
           key.segment == .Hold or
           key.segment == .HoldNext
        {
            return 1
        }

        let turn = angle ? Math.abs(.evaluate(end) - .evaluate(start)) / DegreesPerPiece : 0
        let bend = key.segment == .Cubic ? seconds(start, end) * PiecesPerSecond : 0
        return Math.max(1, Math.ceil(Math.max(turn, bend) - 0.01))
    }

    // Adds the times from `start` to `stop` where the curve changes direction or value to `times`.
    mtd const addTimes(times: *Array!{s64}, start, stop: s64)
    {
        for ref key, index in .keys where key.time >= start and key.time <= stop
        {
            // A jump needs the values on both of its sides.
            if index and .keys[index - 1].segment == .Hold and key.time > start
            {
                times.add(key.time - 1)
            }

            times.add(key.time)
            if key.segment == .HoldNext and key.time < stop
            {
                times.add(key.time + 1)
            }
        }
    }
}

private impl CurveKey
{
    mtd const has(flag: KeyFlags)->bool => (.flags & cast(u32, flag)) != 0
}

// Recent ASCII writers print the bits of the key attributes as integers instead of their values.
private func restoreFloats(data: *Array!{f64})
{
    const LeastBits = 1048576     // The bits of any slope or pair of weights in use are larger.
    var isBits: bool
    for value in deref data
    {
        if value != Math.trunc(value) or Math.abs(value) > 4294967295
        {
            return
        }

        isBits = isBits or Math.abs(value) >= LeastBits
    }

    if isBits
    {
        for ref value in deref data
        {
            deref value = cast #bit(f32, cast(u32, cast(s64, deref value) & 0xFFFF_FFFF))
        }
    }
}

private func finite(value: f64)->f64 => Math.isFinite(value) ? value : 0

func seconds(start, end: s64)->f64 => (cast(f64, end) - cast(f64, start)) / TicksPerSecond

private func bezier(a, b, c, d, at: f64)->f64
{
    let rest = 1 - at
    return rest * rest * rest * a + 3 * rest * rest * at * b + 3 * rest * at * at * c + at * at * at * d
}
