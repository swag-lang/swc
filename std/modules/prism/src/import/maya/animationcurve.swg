#global namespace Maya

using Core, Core.Math, Core.Errors

const MayaTicksPerSecond = 141120000_f64

enum CurveKind
{
    None
    Angle
    Distance
    Number
    Conversion
    DrivenAngle        // Keys against a driving value in place of time.
    DrivenDistance
    DrivenNumber
    Blend              // Adds two inputs, as animation layers do.
    BlendVector        // Blends three components at once, which the importer does not do.
}

func animationKind(kind: string)->CurveKind
{
    switch kind
    {
    case "animCurveTA", "PCTA":    return .Angle
    case "animCurveTL", "PCTL":    return .Distance
    case "animCurveTU", "PCTU":    return .Number
    case "unitConversion", "DUNT": return .Conversion

    // Driven keys and layers are read from ASCII only: their binary key inputs are not decoded.
    case "animCurveUA":            return .DrivenAngle
    case "animCurveUL":            return .DrivenDistance
    case "animCurveUU":            return .DrivenNumber
    case "animBlendNodeAdditive", "animBlendNodeAdditiveDA", "animBlendNodeAdditiveDL",
         "animBlendNodeAdditiveF", "animBlendNodeAdditiveFA", "animBlendNodeAdditiveFL":
        return .Blend
    case "animBlendNodeAdditiveRotation", "animBlendNodeAdditiveScale":
        return .BlendVector
    default: return .None
    }
}

private enum CurveField
{
    None
    TimeValue
    InType
    OutType
    InX
    InY
    OutX
    OutY
}

// The tangent codes in a Maya animation attribute or per key; zero inherits the curve default.
private const TangentFixed  = 1_u32
const TangentLinear         = 2_u32
private const TangentFlat   = 3_u32
private const TangentSmooth = 4_u32
const TangentStep           = 5_u32
const TangentStepNext       = 10_u32
private const TangentAuto   = 11_u32

struct MayaKey
{
    time, value:          f64
    inX, inY, outX, outY: f64
    inType, outType:      u32
    present:              bool
}

// A curve as stored by Maya. Key data and tangent data can arrive in several independent ranges.
struct MayaCurve
{
    kind:          CurveKind
    factor:        f64 = 1     // Conversion nodes have a factor in place of keys.
    tangent:       u32 = TangentAuto
    weighted:      bool
    before, after: u32
    inputs:        [2] f64             // Unconnected inputs of a blend node.
    weights:       [2] f64 = [1.0, 1.0]
    private keys:  HashTable!{u32, MayaKey}
}

impl MayaCurve
{
    mtd readAscii(name: string, reader: *Reader) fail
    {
        let attrName = name.count != 0 and name[0] == '.' ? name[1 until] : name
        let bracket  = Utf8.indexOf(attrName, '[')
        if bracket == Swag.U64.Max
        {
            switch attrName
            {
            case "tan", "tangentType":      .tangent = try readMode(reader)
            case "wgt", "weightedTangents": .weighted = try reader.boolean()
            case "pre", "preInfinity":      .before = try readMode(reader)
            case "pst", "postInfinity":     .after = try readMode(reader)
            case "cf", "conversionFactor":  .factor = try number64(reader)
            case "ia", "inputA":            try .readBlend(ref .inputs[0], reader)
            case "ib", "inputB":            try .readBlend(ref .inputs[1], reader)
            case "wa", "weightA":           try .readBlend(ref .weights[0], reader)
            case "wb", "weightB":           try .readBlend(ref .weights[1], reader)
            default: try reader.skipArguments()
            }

            return
        }

        let field = fieldOf(attrName[until bracket])
        if field == .None
        {
            try reader.skipArguments()
            return
        }

        let range = try IndexRange.parse(attrName[bracket + 1 until])
        let count = cast(u64, range.last) - range.first + 1
        if count > reader.text.count
        {
            fail InvalidFormatError{"Maya ASCII animation range exceeds the input"}
        }

        for index in range.first until range.last + 1
        {
            let item  = ref .keys.findOrAdd(index).value
            let first = try number64(reader)
            let other = field == .TimeValue ? try number64(reader) : 0_f64
            try writeField(item, field, first, other)
        }
    }

    // Unit conversions and curves have other attributes of these short names.
    private mtd const readBlend(value: *f64, reader: *Reader) fail
    {
        if .kind == .Blend
        {
            deref value = try number64(reader)
        }
        else
        {
            try reader.skipArguments()
        }
    }

    mtd readBinary(chunk: BinaryChunk) fail
    {
        if chunk.tag != "DBLE" and
           chunk.tag != "CMPD" and
           chunk.tag != "FLT2" and
           chunk.tag != "FLT3" and
           chunk.tag != "DBL2"
        {
            return
        }

        var cursor   = BinaryCursor{bytes: chunk.content}
        let attrName = try cursor.cString()
        try cursor.skip(1)
        let bracket = Utf8.indexOf(attrName, '[')
        if bracket == Swag.U64.Max
        {
            if chunk.tag != "DBLE"
            {
                return
            }

            switch attrName
            {
            case "tan", "tangentType":      .tangent = try mode(try binaryNumber(ref cursor))
            case "wgt", "weightedTangents": .weighted = (try binaryNumber(ref cursor)) != 0
            case "pre", "preInfinity":      .before = try mode(try binaryNumber(ref cursor))
            case "pst", "postInfinity":     .after = try mode(try binaryNumber(ref cursor))
            case "cf", "conversionFactor":  .factor = try binaryNumber(ref cursor)
            default: break
            }

            return
        }

        let field = fieldOf(attrName[until bracket])
        if field == .None
        {
            return
        }

        let range       = try IndexRange.parse(attrName[bracket + 1 until])
        let count       = cast(u64, range.last) - range.first + 1
        let bytesPerKey = field == .TimeValue ? 16_u64 : 8_u64
        if count * bytesPerKey != cursor.remaining()
        {
            fail InvalidFormatError{"Maya Binary animation range does not fit its key data"}
        }

        for index in range.first until range.last + 1
        {
            if index % 4096 == 0
            {
                try checkImportCancellation("Maya animation")
            }

            let item  = ref .keys.findOrAdd(index).value
            let first = field == .TimeValue ? cast(f64, cast #bit(s64, try cursor.read!{u64}()))
                        : try binaryNumber(ref cursor)
            let other = field == .TimeValue ? try binaryNumber(ref cursor) : 0_f64
            try writeField(item, field, first, other)
        }
    }

    mtd const prepare(secondsPerUnit, tangentScale: f64)->PreparedCurve fail
    {
        var result = PreparedCurve{tangent: .tangent, weighted: .weighted,
                                   before: .before, after: .after, tangentScale: tangentScale}
        for _, key in .keys where key.present
        {
            var value = deref key
            value.time *= secondsPerUnit
            if not Math.isFinite(value.time)
            {
                fail InvalidFormatError{"Maya animation key time exceeds the finite range"}
            }

            result.keys.add(value)
        }

        result.keys.sort(func(a, b) => a.time < b.time ? -1 : a.time > b.time ? 1 : 0)
        for index in 1 until result.keys.count
        {
            if result.keys[index - 1].time >= result.keys[index].time
            {
                fail InvalidFormatError{"Maya animation curve has multiple keys at the same time"}
            }
        }

        return result
    }
}

private func fieldOf(name: string)->CurveField
{
    switch name
    {
    case "ktv", "keyTimeValue":  return .TimeValue
    case "kit", "keyTanInType":  return .InType
    case "kot", "keyTanOutType": return .OutType
    case "kix", "keyTanInX":     return .InX
    case "kiy", "keyTanInY":     return .InY
    case "kox", "keyTanOutX":    return .OutX
    case "koy", "keyTanOutY":    return .OutY
    default: return .None
    }
}

private func number64(reader: *Reader)->f64 fail
{
    let text   = try reader.take()
    let parsed = catch StrConv.parseF64Invariant(text) orelse {0, 0, true}
    if parsed.eat != text.count or parsed.ovf or not Math.isFinite(parsed.value)
    {
        fail invalidError("Maya animation needs a finite number, found '%'", text)
    }

    return parsed.value
}

private func binaryNumber(cursor: *BinaryCursor)->f64 fail
{
    let result = cast #bit(f64, try cursor.read!{u64}())
    if not Math.isFinite(result)
    {
        fail InvalidFormatError{"Maya Binary animation needs a finite number"}
    }

    return result
}

private func mode(value: f64)->u32 fail
{
    if value < 0 or value >= Swag.U32.Max or Math.floor(value) != value
    {
        fail InvalidFormatError{"Maya animation needs a nonnegative integer mode"}
    }

    return cast(u32, value)
}

private func readMode(reader: *Reader)->u32 fail
    => try mode(try number64(reader))

private func writeField(key: *MayaKey, field: CurveField, first, other: f64) fail
{
    switch field
    {
    case .TimeValue:
        key.time    = first
        key.value   = other
        key.present = true

    case .InType:
        key.inType = try mode(first)

    case .OutType:
        key.outType = try mode(first)

    case .InX:
        key.inX = first

    case .InY:
        key.inY = first

    case .OutX:
        key.outX = first

    case .OutY:
        key.outY = first

    default:
        break
    }
}

// One linked curve with time normalized to seconds and keys in increasing order.
struct PreparedCurve
{
    keys:          Array!{MayaKey}
    tangent:       u32
    weighted:      bool
    before, after: u32
    tangentScale:  f64
}

impl PreparedCurve
{
    mtd const outType(key: u64)->u32
        => .keys[key].outType != 0 ? .keys[key].outType : .tangent

    private mtd const inType(key: u64)->u32
        => .keys[key].inType != 0 ? .keys[key].inType : .tangent

    mtd const curvedSegment(key: u64)->bool
    {
        let out = .outType(key)
        return out != TangentStep and
               out != TangentStepNext and
               (out != TangentLinear or .inType(key + 1) != TangentLinear)
    }

    mtd const sample(time: f64, stepOnly = false)->f64
    {
        let first = .keys.front()
        let last  = .keys.back()
        if .keys.count == 1
        {
            return first.value
        }

        var local  = time
        var offset = 0_f64
        if time < first.time or time > last.time
        {
            let before   = time < first.time
            let infinity = before ? .before : .after
            let endpoint = before ? first : last
            switch infinity
            {
            case 1:
                let index = before ? 0_u64 : .keys.count - 1
                return endpoint.value + (time - endpoint.time) * .slope(index, before, false)

            case 3, 4, 5:
                let span  = last.time - first.time
                let cycle = Math.floor((time - first.time) / span)
                local = time - cycle * span
                if infinity == 4
                {
                    offset = cycle * (last.value - first.value)
                }

                if infinity == 5 and cycle - Math.floor(cycle * 0.5) * 2 != 0
                {
                    local = last.time - (local - first.time)
                }

            default:
                return endpoint.value
            }
        }

        var lower = 0_u64
        var upper = .keys.count
        while lower < upper
        {
            let next = lower + (upper - lower) / 2
            if .keys[next].time <= local
            {
                lower = next + 1
            }
            else
            {
                upper = next
            }
        }

        if lower == 0 or local <= first.time
        {
            return first.value + offset
        }

        if lower == .keys.count
        {
            return last.value + offset
        }

        let index = lower - 1
        let left  = ref .keys[index]
        let right = ref .keys[lower]
        let out   = .outType(index)
        if local == left.time or stepOnly or out == TangentStep
        {
            return left.value + offset
        }

        if out == TangentStepNext
        {
            return right.value + offset
        }

        let span   = right.time - left.time
        let linear = (local - left.time) / span
        if not .curvedSegment(index)
        {
            return Math.lerp(left.value, right.value, linear) + offset
        }

        let m0 = .slope(index, false, true)
        let m1 = .slope(lower, true, true)
        if .weighted
        {
            var x0    = left.outX > 0 ? Math.min(left.outX / 3, span) : span / 3
            var x1    = right.inX > 0 ? Math.min(right.inX / 3, span) : span / 3
            let scale = Math.min(1_f64, span / (x0 + x1))
            x0 *= scale
            x1 *= scale
            var lo = 0_f64
            var hi = 1_f64
            for _ in 24
            {
                let t = (lo + hi) / 2
                if bezier(0, x0, span - x1, span, t) < local - left.time
                {
                    lo = t
                }
                else
                {
                    hi = t
                }
            }

            return bezier(left.value, left.value + m0 * x0, right.value - m1 * x1, right.value, (lo + hi) / 2) + offset
        }

        let square = linear * linear
        let cubic  = square * linear
        return (2 * cubic - 3 * square + 1) * left.value +
               (cubic - 2 * square + linear) * span * m0 +
               (-2 * cubic + 3 * square) * right.value +
               (cubic - square) * span * m1 + offset
    }

    private mtd const slope(index: u64, incoming, clamped: bool)->f64
    {
        let key  = ref .keys[index]
        let last = .keys.count - 1
        let type = incoming ? .inType(index) : .outType(index)
        if type == TangentFlat or type == TangentStep or type == TangentStepNext
        {
            return 0
        }

        let x = incoming ? key.inX : key.outX
        let y = incoming ? key.inY : key.outY
        if type == TangentFixed and x > 0
        {
            return y * .tangentScale / x
        }

        let previous = index == 0 ? index : index - 1
        let next     = index == last ? index : index + 1
        let lhs      = previous == index ? 0_f64 : chord(.keys[previous], deref key)
        let rhs      = next == index ? 0_f64 : chord(deref key, .keys[next])
        if type == TangentLinear
        {
            return incoming ? (index == 0 ? rhs : lhs) : (index == last ? lhs : rhs)
        }

        if type == TangentSmooth
        {
            return chord(.keys[previous], .keys[next])
        }

        if index == 0 or index == last
        {
            return clamped ? 0_f64 : index == 0 ? rhs : lhs
        }

        // Automatic tangents follow the local slope and flatten at an extremum.
        if lhs == 0 or rhs == 0 or (lhs < 0) != (rhs < 0)
        {
            return 0
        }

        return 2 / (1 / lhs + 1 / rhs)
    }
}

private func chord(a, b: MayaKey)->f64 => (b.value - a.value) / (b.time - a.time)

private func bezier(a, b, c, d, t: f64)->f64
{
    let u = 1 - t
    return u * u * u * a + 3 * t * u * u * b + 3 * t * t * u * c + t * t * t * d
}
