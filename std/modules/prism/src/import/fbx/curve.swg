#global #[Swag.StrictSafety]
#global namespace Fbx

using Core, Core.Math

// Units of time in one second.
const TicksPerSecond = 46186158000_f64

// Times further than this from zero, about a year and a half, are refused.
const MaxKeyTime = 1_s64 << 61

private const MinCurveKeys = 4 * 1024 * 1024_u64
private func maxCurveKeys()->u64 => hostLimit(MinCurveKeys, 64)

// Keys the repetitions of the curves of a scene may add.
const MinRepeatedKeys = 4 * 1024 * 1024_u64
func maxRepeatedKeys()->u64 => hostLimit(MinRepeatedKeys, 64)

#[Swag.EnumFlags]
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

// Layout of the keys of a take that states none.
private const LastKeyVersion = 4005_s64

// Reads the list of values that holds the keys of a take.
private struct KeyReader
{
    #[Swag.View]
    graph:   *const ObjectGraph
    object:  u32
    element: u32
    index:   u32
}

private enum ExtrapolationMode
{
    Constant           // The value of the nearest key.
    Slope              // Straight on along the tangent of the nearest key.
    Repeat             // The curve again.
    RepeatRelative     // The curve again, from the value it reached.
    Mirror             // The curve backward, then forward.
}

// What a curve does on one side of its keys.
private struct Extrapolation
{
    mode:  ExtrapolationMode
    count: s64 = -1     // Repetitions before the value stops moving, endless when negative.
}

// One repetition of a curve beyond its keys. The time `t` of a key happens again at `shift + t`, or
// at `shift - t` when the repetition runs backward.
private struct Cycle
{
    shift:    s64
    backward: bool
    lift:     f64     // Added to the values.
}

// One animated number.
struct Curve
{
    keys:   Array!{CurveKey}
    before: Extrapolation
    after:  Extrapolation
}

// What moves with a curve, which decides how many straight pieces stand for it.
enum CurveUse
{
    Number
    Angle      // Needs short turns, as a rotation is blended along its shortest arc.
    Weight     // Multiplies another curve, which bends even where both are straight.
}

impl Curve
{
    func read(graph: *const ObjectGraph, object: u32)->Curve fail
    {
        let document = graph.document
        if document.isNamed()
        {
            return try readTake(graph, object)
        }

        let times   = try document.integers(graph.member(object, "KeyTime"), maxCurveKeys())
        let values  = try document.reals(graph.member(object, "KeyValueFloat"), maxCurveKeys())
        let flags   = try document.integers(graph.member(object, "KeyAttrFlags"), maxCurveKeys())
        var data    = try document.reals(graph.member(object, "KeyAttrDataFloat"), maxCurveKeys() * 4)
        let repeats = try document.integers(graph.member(object, "KeyAttrRefCount"), maxCurveKeys())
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
        result.before = readExtrapolation(document, graph.member(object, "Pre-Extrapolation"))
        result.after  = readExtrapolation(document, graph.member(object, "Post-Extrapolation"))
        return result
    }

    // Reads a curve of a take, which versions 6.x store as one list: the time and the value of each
    // key, then letters that say which numbers follow.
    private func readTake(graph: *const ObjectGraph, object: u32)->Curve fail
    {
        let document = graph.document
        let element  = graph.member(object, "Key")
        let version  = document.integer(graph.member(object, "KeyVer"), fallback: LastKeyVersion)
        var values   = KeyReader{graph: graph, object: object, element: element}
        var result: #returntype
        while not values.isAtEnd()
        {
            if result.keys.count >= maxCurveKeys()
            {
                fail limitError("FBX curve % exceeds the limit of % keys", graph.idOf(object), maxCurveKeys())
            }

            let time = document.integer(element, values.index, Swag.S64.Max)
            values.index += 1
            let value = document.real(element, values.index, Swag.F64.Inf)
            values.index += 1
            if (not result.keys.isEmpty() and time <= result.keys.back().time) or
               time < -MaxKeyTime or
               time > MaxKeyTime or
               not Math.isFinite(value)
            {
                fail invalidError("FBX curve % has keys out of order or not finite", graph.idOf(object))
            }

            var key = CurveKey{time: time, value: value, rightWeight: 1.0 / 3, nextWeight: 1.0 / 3}
            switch try values.letter()
            {
            case 'L':
                break

            case 'C':
                let isNext = version >= 4004 and try values.letter() == 'n'
                key.segment = isNext ? .HoldNext : .Hold

            case 'U':
                key.segment = .Cubic
                try values.readSlopes(ref key, version)

            default:
                fail invalidError("FBX curve % has a key of an unknown kind", graph.idOf(object))
            }

            result.keys.add(key)
        }

        result.solveSlopes()
        result.before = readExtrapolation(document, graph.member(object, "Pre-Extrapolation"))
        result.after  = readExtrapolation(document, graph.member(object, "Post-Extrapolation"))
        return result
    }

    // Reads the extrapolation `element` describes. An unknown type holds the value.
    private func readExtrapolation(document: *const Document, element: u32)->Extrapolation
    {
        var result = Extrapolation{count: document.integer(document.child(element, "Repetition"), fallback: -1)}
        switch document.letter(document.child(element, "Type"))
        {
        case 'K': result.mode = .Slope
        case 'R': result.mode = .Repeat
        case 'A': result.mode = .RepeatRelative
        case 'M': result.mode = .Mirror
        default:  result.mode = .Constant
        }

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
        if high < 2
        {
            return 0
        }

        // Curves are mostly sampled at regular times. Look first where a regular curve has the key,
        // and just before, as a time on a key can round below it.
        let first = .keys[0].time
        let guess = seconds(first, time) / seconds(first, .keys[high - 1].time) * cast(f64, high - 1)
        let slot  = cast(u64, Math.clamp(guess, 0, cast(f64, high - 2)))
        if .keys[slot].time <= time
        {
            low = slot
            for next in slot + 1 to slot + 2 where next < high and .keys[next].time > time
            {
                return next - 1
            }
        }
        else
        {
            high = slot
            if slot and .keys[slot - 1].time <= time
            {
                return slot - 1
            }
        }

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

    // Returns the value at `time`, between the keys or beyond them.
    mtd const evaluate(time: s64)->f64
    {
        let first = ref .keys[0]
        let last  = ref .keys[.keys.count - 1]
        if time >= first.time and time <= last.time
        {
            return .evaluateInside(time)
        }

        let edge = time < first.time ? first : last
        let side = time < first.time ? .before : .after
        if side.mode == .Slope
        {
            return edge.value + .edgeSlope(edge == first) * seconds(edge.time, time)
        }

        if not .isRepeated(side)
        {
            return edge.value
        }

        // Beyond the last repetition, the value stays where it ends.
        let cycle = .cycleAt(time)
        return .evaluateInside(Math.clamp(cycle.innerTime(time), first.time, last.time)) + cycle.lift
    }

    // Reports whether the curve happens again beyond its keys as `side` says.
    private mtd const isRepeated(side: Extrapolation)->bool
    {
        return side.count != 0 and
               side.mode != .Constant and
               side.mode != .Slope and
               .keys.back().time > .keys.front().time
    }

    // Returns the slope at which the curve leaves its first key, or reaches its last one.
    private mtd const edgeSlope(isFirst: bool)->f64
    {
        if .keys.count < 2
        {
            return 0
        }

        switch #complete .keys[isFirst ? 0 : .keys.count - 2].segment
        {
        case .Hold, .HoldNext: return 0
        case .Linear: return .segmentSlope(isFirst ? 0 : .keys.count - 2)
        case .Cubic:  return isFirst ? .keys.front().rightSlope : .keys.back().leftSlope
        }
    }

    // Returns the repetition that covers `time`, which is outside the keys. Beyond the last
    // repetition, it is that one.
    private mtd const cycleAt(time: s64)->Cycle
    {
        let first  = .keys.front().time
        let last   = .keys.back().time
        let isPast = time > last
        let side   = isPast ? .after : .before
        let index  = (isPast ? time - last : first - time) / (last - first)
        return .cycle(side.count < 0 ? index : Math.min(index, side.count - 1), isPast)
    }

    // Returns repetition `index`, counted from the keys, after them or before them.
    private mtd const cycle(index: s64, isPast: bool)->Cycle
    {
        let first    = .keys.front()
        let last     = .keys.back()
        let duration = last.time - first.time
        let side     = isPast ? .after : .before
        if side.mode == .Mirror and index % 2 == 0
        {
            return {isPast ? last.time + index * duration + last.time : first.time - index * duration + first.time, true}
        }

        let count = isPast ? index + 1 : -index - 1
        return {shift: count * duration,
                lift: side.mode == .RepeatRelative ? (last.value - first.value) * cast(f64, count) : 0}
    }

    private mtd const evaluateInside(time: s64)->f64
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
        for _ in 48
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

    // Returns how many straight pieces stand for the curve between two times that none of those
    // `addTimes` gives separates.
    mtd const piecesBetween(start, end: s64, use: CurveUse)->f64
    {
        const PiecesPerSecond = 30_f64
        const DegreesPerPiece = 10_f64
        if end - start <= 1
        {
            return 1
        }

        // The middle names the segment, as an end can belong to two of them.
        var middle   = start + (end - start) / 2
        var segment  = Segment.Linear
        let isBefore = middle < .keys.front().time
        let side     = isBefore ? .before : .after
        let isBeyond = isBefore or middle > .keys.back().time
        if not isBeyond or .isRepeated(side)
        {
            segment = .keys[.keyAt(isBeyond ? .cycleAt(middle).innerTime(middle) : middle)].segment
        }
        else if side.mode != .Slope
        {
            segment = .Hold
        }

        if segment == .Hold or segment == .HoldNext
        {
            return 1
        }

        let bends = segment == .Cubic or use == .Weight
        let bend  = bends ? seconds(start, end) * PiecesPerSecond : 0
        let turn  = use == .Angle ? Math.abs(.evaluate(end) - .evaluate(start)) / DegreesPerPiece : 0
        return Math.max(1, Math.ceil(Math.max(turn, bend) - 0.01))
    }

    // Adds the times from `start` to `stop` where the curve changes direction or value to `times`.
    // Those of its repetitions are taken from `budget`, as no key of the file pays for them.
    mtd const addTimes(times: *Array!{s64}, start, stop: s64, budget: *u64) fail
        where ends times
    {
        if .keys.isEmpty()
        {
            return
        }

        var inner: Array!{s64}
        for ref key, index in .keys
        {
            // A jump needs the values on both of its sides.
            if index and .keys[index - 1].segment == .Hold
            {
                inner.add(key.time - 1)
            }

            inner.add(key.time)
            if key.segment == .HoldNext and index + 1 < .keys.count
            {
                inner.add(key.time + 1)
            }
        }

        for time in inner where time >= start and time <= stop
        {
            times.add(time)
        }

        let first    = .keys.front().time
        let last     = .keys.back().time
        let duration = last - first
        for isPast in [false, true]
        {
            let side  = isPast ? .after : .before
            let reach = isPast ? stop - last : first - start
            if not .isRepeated(side) or reach <= 0
            {
                continue
            }

            // Repetitions meet where the last value jumps back to the first one.
            var cycleTimes: Array!{s64}
            cycleTimes.add(inner.toSlice())
            if side.mode == .Repeat
            {
                cycleTimes.add(isPast ? first + 1 : last - 1)
                cycleTimes.add(isPast ? first - 1 : last + 1)
            }

            let nearest  = Math.max(isPast ? start - last : first - stop, 0) / duration
            let farthest = side.count < 0 ? reach / duration : Math.min(reach / duration, side.count - 1)
            if nearest > farthest
            {
                continue
            }

            let count = cast(u64, farthest - nearest) + 1
            if count > deref budget / cycleTimes.count
            {
                fail limitError("FBX animations repeat their curves beyond the limit of % keys", maxRepeatedKeys())
            }

            deref budget -= count * cycleTimes.count
            for index in nearest to farthest
            {
                let cycle = .cycle(index, isPast)
                for time in cycleTimes
                {
                    let outer = cycle.outerTime(time)
                    if outer >= start and outer <= stop
                    {
                        times.add(outer)
                    }
                }
            }
        }
    }
}

private impl Cycle
{
    mtd const outerTime(time: s64)->s64 => .backward ? .shift - time : .shift + time
    mtd const innerTime(time: s64)->s64 => .backward ? .shift - time : time - .shift
}

private impl KeyReader
{
    mtd const isAtEnd()->bool => .graph.document.value(.element, .index) == null

    mtd letter()->u8 fail
    {
        if .isAtEnd()
        {
            fail invalidError("FBX curve % ends inside a key", .graph.idOf(.object))
        }

        defer .index += 1
        return .graph.document.letter(.element, .index)
    }

    mtd number()->f64 fail
    {
        if .isAtEnd()
        {
            fail invalidError("FBX curve % ends inside a key", .graph.idOf(.object))
        }

        defer .index += 1
        return .graph.document.real(.element, .index)
    }

    // Reads the slopes of a cubic key, then the share of the segment each tangent covers. Only the
    // kinds that state the slopes are documented by the files seen: the others count as automatic.
    mtd readSlopes(key: *CurveKey, version: s64) fail
    {
        const Automatic = cast(u32, KeyFlags.Cubic | KeyFlags.TimeIndependent | KeyFlags.NoOvershoot)
        let hasNewLayout = version > 4004
        var weights      = 1_u32
        key.flags = Automatic
        switch try .letter()
        {
        case 's', 'b':
            key.flags      = cast(u32, KeyFlags.Cubic | KeyFlags.User)
            key.rightSlope = try .number()
            key.leftSlope  = try .number()     // Moved to the next key by `solveSlopes`.
            weights        = version == 4003 ? 0 : 1

        case 'a':
            weights = hasNewLayout ? 1 : 0

        case 'p', 'q':
            .index  += 2
            weights = hasNewLayout ? 2 : 1

        case 't':
            .index  += 3
            weights = 0

        case 'd':
            .index += 1

        default:
            fail invalidError("FBX curve % has a tangent of an unknown kind", .graph.idOf(.object))
        }

        for _ in weights
        {
            switch try .letter()
            {
            case 'n', 'c':
                break

            case 'a':
                key.rightWeight = try .weight()
                key.nextWeight  = try .weight()

            case 'l':
                key.nextWeight = try .weight()

            case 'r':
                key.rightWeight = try .weight()

            default:
                fail invalidError("FBX curve % has a tangent weight of an unknown kind", .graph.idOf(.object))
            }
        }
    }

    mtd weight()->f64 fail => Math.clamp(try .number(), 0, 1)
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
