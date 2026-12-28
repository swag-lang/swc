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
}

struct FCurve
{
    path: String
    component: u64
    keys: Array!{CurveKey}
    hasUnsupportedFeature: bool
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
        result.hasUnsupportedFeature = (try document.first(record, "modifiers")) != 0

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
        if bezier and mode.size != 1
        {
            fail invalidError("Blender animation interpolation has an unexpected size")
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
                key.interpolation = document.reader.number(first.offset + offset + mode.offset, 1)
                if key.interpolation > BezierInterpolation
                {
                    key.interpolation = LinearInterpolation
                    result.hasUnsupportedFeature = true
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

    mtd const sample(frame: f64)->f64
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

        return linear(left.point, right.point, frame)
    }

    private mtd const beyond(key, adjacent: CurveKey, frame: f64, first: bool)->f64
    {
        let interpolation = first ? key.interpolation : adjacent.interpolation
        if interpolation == HoldInterpolation
        {
            return key.point.value
        }

        let handle = first ? key.before : key.after
        if interpolation == BezierInterpolation and handle.frame != key.point.frame
        {
            return linear(key.point, handle, frame)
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
