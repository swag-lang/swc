#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math

const HoldInterpolation = 0_u64
const LinearInterpolation = 1_u64
const BezierInterpolation = 2_u64

struct CurvePoint
{
    frame, value: f64
}

struct CurveKey
{
    point, before, after: CurvePoint
    interpolation: u64 = LinearInterpolation
    easing: u64
    back, amplitude, period: f64
}

// What a Cycles modifier does with the frames on one side of the keys.
const NoCycle     = 0_u64
const RepeatCycle = 1_u64
const OffsetCycle = 2_u64
const MirrorCycle = 3_u64

struct CurveCycles
{
    before, after:           u64     // A [[NoCycle]] mode or another of its family.
    countBefore, countAfter: u64     // Zero repeats without end.
}

struct FCurve
{
    path: String
    component: u64
    keys: Array!{CurveKey}
    hasUnsupportedFeature: bool
    cycles: CurveCycles
    private extrapolate: bool
}

impl FCurve
{
    func read(document: *const Document, record: Record)->FCurve fail
    {
        var result: FCurve
        let flags = try document.numberIf(record, "flag")
        // FCurves muted or disabled by Blender do not write their properties.
        if flags & ((1 << 4) | (1 << 10))
        {
            return result
        }

        let address = try document.pointer(record, try document.fieldAny(record, "rna_path_ptr", "rna_path"))
        if not address
        {
            return result
        }

        let path = try document.requireBlock(address, record.owner)
        result.path = document.reader.name(path.offset, path.size)
        result.component = try document.numberIf(record, "array_index")
        result.extrapolate = (try document.numberIf(record, "extend")) == 1
        try result.readModifiers(document, record)

        let count = try document.count(record, "totvert", "totvert")
        if not count or result.path.isEmpty()
        {
            return result
        }

        let bezier = try document.pointerIf(record, "bezt")
        let data = bezier ? bezier : try document.pointerIf(record, "fpt")
        if not data
        {
            return result
        }

        let block = try document.requireBlock(data, record.owner)
        let type = bezier ? "BezTriple" : "FPoint"
        let first = try document.record(block, type)
        discard try document.record(block, type, count - 1)
        let stride = document.schema.structures[first.structure].size
        let size = bezier ? 36_u64 : 8_u64
        let start = try document.fieldOffset(first, try document.field(first, "vec"), size)
        let mode = bezier ? try document.field(first, "ipo") : Field{}
        if bezier and mode.size != 1 and mode.size != 2
        {
            fail invalidError("Blender animation interpolation has an unexpected size")
        }

        var easing, back, amplitude, period: Field
        // Easing curves came with 2.71.
        let eased = bezier != 0 and document.schema.find(first.structure, "easing") != null
        if eased
        {
            easing    = try document.field(first, "easing")
            back      = try document.field(first, "back")
            amplitude = try document.field(first, "amplitude")
            period    = try document.field(first, "period")
            if easing.size != 1 or back.size != 4 or amplitude.size != 4 or period.size != 4
            {
                fail invalidError("Blender animation easing has an unexpected size")
            }
        }

        func point(reader: *const ByteReader, offset: u64)->CurvePoint fail
        {
            let frame = reader.floatAt(offset)
            let value = reader.floatAt(offset + 4)
            if not Math.isFinite(frame) or not Math.isFinite(value)
            {
                fail invalidError("Blender animation keyframe is not finite")
            }

            return {frame, value}
        }

        result.keys.reserve(count)
        for index in count
        {
            let offset = index * stride
            var key: CurveKey
            if bezier
            {
                key.before = try point(ref document.reader, start + offset)
                key.point  = try point(ref document.reader, start + offset + 12)
                key.after  = try point(ref document.reader, start + offset + 24)
                key.interpolation = document.reader.number(first.offset + offset + mode.offset, mode.size)
                if key.interpolation > SineInterpolation
                {
                    key.interpolation = LinearInterpolation
                    result.hasUnsupportedFeature = true
                }
                else if key.interpolation > BezierInterpolation and eased
                {
                    key.easing    = document.reader.number(first.offset + offset + easing.offset, 1)
                    key.back      = document.reader.floatAt(first.offset + offset + back.offset)
                    key.amplitude = document.reader.floatAt(first.offset + offset + amplitude.offset)
                    key.period    = document.reader.floatAt(first.offset + offset + period.offset)
                    if not Math.isFinite(key.back) or not Math.isFinite(key.amplitude) or not Math.isFinite(key.period)
                    {
                        fail invalidError("Blender animation easing is not finite")
                    }
                }
            }
            else
            {
                key.point = try point(ref document.reader, start + offset)
                key.before = key.point
                key.after = key.point
            }

            if not result.keys.isEmpty() and key.point.frame <= result.keys.back().point.frame
            {
                if key.point.frame < result.keys.back().point.frame
                {
                    fail invalidError("Blender animation keys are not in frame order")
                }

                result.keys[result.keys.count - 1] = key
            }
            else
            {
                result.keys.add(key)
            }

            if index % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        return result
    }

    // Only a Cycles modifier changes which frame a curve reads. Other modifiers are reported.
    private mtd readModifiers(document: *const Document, record: Record) fail
    {
        var address = try document.first(record, "modifiers")
        var index   = 0_u64
        while address
        {
            let modifier = try document.record(try document.requireBlock(address, record.owner), "FModifier")
            let type     = try document.numberIf(modifier, "type")
            let flag     = try document.numberIf(modifier, "flag")
            // Muted and disabled modifiers do nothing.
            if not (flag & ((1 << 0) | (1 << 3)))
            {
                // Blender cycles only through the first modifier, over its whole range and fully.
                if type == 4 and not index and not (flag & ((1 << 4) | (1 << 5)))
                {
                    let data = try document.pointerIf(modifier, "data")
                    let cycles = try document.record(try document.requireBlock(data, record.owner), "FMod_Cycles")
                    .cycles.before      = try document.numberIf(cycles, "before_mode")
                    .cycles.after       = try document.numberIf(cycles, "after_mode")
                    .cycles.countBefore = try document.numberIf(cycles, "before_cycles")
                    .cycles.countAfter  = try document.numberIf(cycles, "after_cycles")
                }
                else
                {
                    .hasUnsupportedFeature = true
                }
            }

            index += 1
            if index > document.blocks.count
            {
                fail invalidError("Blender F-Curve modifiers contain a cycle")
            }

            address = try document.pointerIf(modifier, "next")
        }
    }

    // The frames of the repeated keys that fall inside a clip longer than the curve.
    mtd const addCycledFrames(frames: *Array!{f64}, start, stop: f64, limit: u64) fail
        where ends frames.buffer
    {
        if .keys.count < 2 or not (.cycles.before or .cycles.after)
        {
            return
        }

        let first = .keys[0].point.frame
        let last  = .keys.back().point.frame
        let width = last - first
        let lowest  = Math.floor((start - first) / width)
        let highest = Math.ceil((stop - last) / width)
        if (highest - lowest) * cast(f64, .keys.count) > cast(f64, limit)
        {
            fail limitError("Blender animation exceeds the baked value limit")
        }

        for period in cast(s64, lowest) to cast(s64, highest)
        {
            let after = period > 0
            let mode  = after ? .cycles.after : .cycles.before
            let count = after ? .cycles.countAfter : .cycles.countBefore
            if not period or mode == NoCycle or (count and cast(u64, Math.abs(period)) > count)
            {
                continue
            }

            let mirrored = mode == MirrorCycle and period % 2 != 0
            for ref key in .keys
            {
                let position = mirrored ? last - key.point.frame : key.point.frame - first
                let frame    = first + cast(f64, period) * width + position
                if frame > start and frame < stop
                {
                    frames.add(frame)
                    // An offset or a repetition jumps on the seam between two periods.
                    if mode != MirrorCycle
                    {
                        frames.add(frame - 1.0 / 1024)
                    }
                }
            }
        }
    }

    mtd const sample(frame: f64)->f64
    {
        if .keys.count > 1 and (.cycles.before or .cycles.after)
        {
            var offset = 0_f64
            let mapped = .cycled(frame, ref offset)
            return .sampleKeys(mapped) + offset
        }

        return .sampleKeys(frame)
    }

    // Maps a frame outside of the keys into them, with the value a repetition with offset adds.
    private mtd const cycled(frame: f64, offset: *f64)->f64
    {
        let first = .keys[0].point
        let last  = .keys.back().point
        let width = last.frame - first.frame
        if frame >= first.frame and frame <= last.frame
        {
            return frame
        }

        let after = frame > last.frame
        let mode  = after ? .cycles.after : .cycles.before
        let limit = after ? .cycles.countAfter : .cycles.countBefore
        let distance = after ? frame - last.frame : first.frame - frame
        let periods  = Math.ceil(distance / width)
        if mode == NoCycle or (limit and periods > cast(f64, limit))
        {
            return frame
        }

        if mode == OffsetCycle
        {
            deref offset = (after ? periods : -periods) * (last.value - first.value)
        }

        // The distance run into the current period, zero on the seam that ends it.
        let rest = distance - (periods - 1) * width
        let seam = rest >= width
        let mirrored = mode == MirrorCycle and cast(u64, periods) % 2 == 1
        if after
        {
            if seam
            {
                return mirrored ? first.frame : last.frame
            }

            return mirrored ? last.frame - rest : first.frame + rest
        }

        if seam
        {
            return mirrored ? last.frame : first.frame
        }

        return mirrored ? first.frame + rest : last.frame - rest
    }

    private mtd const sampleKeys(frame: f64)->f64
    {
        let first = .keys[0]
        if .keys.count == 1 or frame <= first.point.frame
        {
            if .extrapolate and .keys.count > 1 and frame < first.point.frame
            {
                return .beyond(first, .keys[1], frame, true)
            }

            return first.point.value
        }

        let last = .keys.back()
        if frame >= last.point.frame
        {
            if .extrapolate and frame > last.point.frame
            {
                return .beyond(last, .keys[.keys.count - 2], frame, false)
            }

            return last.point.value
        }

        var low = 0_u64
        var high = .keys.count - 1
        while high - low > 1
        {
            let middle = low + (high - low) / 2
            if frame < .keys[middle].point.frame
            {
                high = middle
            }
            else
            {
                low = middle
            }
        }

        let left = .keys[low]
        let right = .keys[high]
        if left.interpolation == HoldInterpolation
        {
            return left.point.value
        }

        if left.interpolation == BezierInterpolation
        {
            return sampleBezier(left, right, frame)
        }

        if left.interpolation > BezierInterpolation
        {
            return easedValue(left, right, frame)
        }

        return linear(left.point, right.point, frame)
    }

    private mtd const beyond(key, adjacent: CurveKey, frame: f64, first: bool)->f64
    {
        // Blender follows the interpolation of the end key itself, not of its segment.
        if key.interpolation == HoldInterpolation
        {
            return key.point.value
        }

        if key.interpolation != LinearInterpolation
        {
            let handle = first ? key.before : key.after
            return handle.frame == key.point.frame ? key.point.value : linear(key.point, handle, frame)
        }

        return linear(key.point, adjacent.point, frame)
    }
}

private func linear(a, b: CurvePoint, frame: f64)->f64
    => a.value + (b.value - a.value) * ((frame - a.frame) / (b.frame - a.frame))

private func cubic(a, b, c, d, t: f64)->f64
{
    let s = 1 - t
    return s * s * s * a + 3 * s * s * t * b + 3 * s * t * t * c + t * t * t * d
}

// Blender shortens horizontally overlapping handles together before locating a value in time.
private func sampleBezier(left, right: CurveKey, frame: f64)->f64
{
    let a = left.point
    let d = right.point
    let width = d.frame - a.frame
    let leftSize = Math.abs(left.after.frame - a.frame)
    let rightSize = Math.abs(d.frame - right.before.frame)
    let scale = leftSize + rightSize > width ? width / (leftSize + rightSize) : 1_f64
    let b = CurvePoint{a.frame + leftSize * scale, a.value + (left.after.value - a.value) * scale}
    let c = CurvePoint{d.frame - rightSize * scale, d.value + (right.before.value - d.value) * scale}

    var low = 0_f64
    var high = 1_f64
    for _ in 30
    {
        let middle = (low + high) / 2
        if cubic(0, b.frame - a.frame, c.frame - a.frame, width, middle) < frame - a.frame
        {
            low = middle
        }
        else
        {
            high = middle
        }
    }

    return cubic(a.value, b.value, c.value, d.value, (low + high) / 2)
}
