#global #[Swag.StrictSafety]
#global namespace Maya

using Core, Core.Math, Core.Errors

enum SkinKind
{
    None
    Cluster
    GroupParts
    Tweak
    Blend
}

func skinKind(name: string)->SkinKind
{
    switch name
    {
    case "skinCluster", "FSCL": return .Cluster
    case "groupParts", "GRPP":  return .GroupParts
    case "tweak", "FMPT":       return .Tweak
    case "blendShape":          return .Blend     // Its binary type and encodings are not decoded.
    default: return .None
    }
}

// One deformer of the history: a skinCluster's influences, bind matrices and point weights, or the
// targets of a blendShape.
struct SkinSource
{
    kind:         SkinKind
    name:         string = ""
    geometryBind: Matrix4x4
    inverseBind:  HashTable!{u32, Matrix4x4}
    weights:      HashTable!{u64, f32}
    envelope:     f32    = 1
    method:       u32
    hasTweaks:    bool
    blend:        BlendData
}

impl SkinSource
{
    mtd readAscii(name: string, reader: *Reader) fail
        where ends .inverseBind
        where ends .weights
    {
        let property = name.count and name[0] == '.' ? name[1 until] : name
        if .kind == .Tweak
        {
            .hasTweaks = .hasTweaks or tweakValue(property)
            try reader.skipArguments()
            return
        }

        if .kind == .Blend
        {
            if property == "en" or property == "envelope"
            {
                .envelope = Math.saturate(try reader.number())
                return
            }

            try .blend.readAscii(property, reader)
            return
        }

        if .kind != .Cluster
        {
            try reader.skipArguments()
            return
        }

        let part = attributeRange(property)
        switch part.base
        {
        case "wl", "weightList":
            let points = try parsedRange(part)
            let joint  = attributeRange(part.tail)
            if (joint.base != "w" and joint.base != "weights") or not joint.range.count
            {
                try reader.skipArguments()
                return
            }

            try .readWeights(points, try parsedRange(joint), reader, reader.text.count)

        case "pm", "bindPreMatrix":
            let slots = try parsedRange(part)
            let count = cast(u64, slots.last) - slots.first + 1
            if count > reader.text.count
            {
                fail InvalidFormatError{"Maya skin bind matrix range exceeds the input size"}
            }

            for slot in slots.first until slots.last + 1
            {
                discard .inverseBind.add(slot, try readSkinMatrix(reader))
            }

        case "gm", "geomMatrix":
            .geometryBind = try readSkinMatrix(reader)

        case "en", "envelope", "skm", "skinMethod", "skinningMethod":
            try .readControl(part.base, reader)

        default:
            try reader.skipArguments()
        }
    }

    mtd readBinary(chunk: BinaryChunk) fail
        where ends .inverseBind
        where ends .weights
    {
        if chunk.tag != "DBLE" and chunk.tag != "MATR" and chunk.tag != "DBL3" and chunk.tag != "FLT3"
        {
            return
        }

        var cursor   = BinaryCursor{bytes: chunk.content}
        let property = try cursor.cString()
        try cursor.skip(1)
        if .kind == .Tweak
        {
            .hasTweaks = .hasTweaks or tweakValue(property)
            return
        }

        if .kind != .Cluster
        {
            return
        }

        let part   = attributeRange(property)
        var reader = BinaryAttribute{cursor: cursor}
        switch part.base
        {
        case "wl", "weightList":
            if chunk.tag != "DBLE"
            {
                fail InvalidFormatError{"Maya Binary skin weights need a double array"}
            }

            let points = try parsedRange(part)
            let joint  = attributeRange(part.tail)
            if (joint.base == "w" or joint.base == "weights") and joint.range.count
            {
                try .readWeights(points, try parsedRange(joint), ref reader, cursor.remaining() / 8)
            }
            else if joint.base == "w" or joint.base == "weights"
            {
                try .readSparseWeights(points, ref reader)
            }
            else
            {
                return
            }

        case "pm", "bindPreMatrix":
            let slots = try parsedRange(part)
            let count = cast(u64, slots.last) - slots.first + 1
            if chunk.tag != "MATR" or count > cursor.remaining() / 128
            {
                fail InvalidFormatError{"Maya Binary skin bind matrices do not fit their declared range"}
            }

            for slot in slots.first until slots.last + 1
            {
                discard .inverseBind.add(slot, try readSkinMatrix(ref reader))
            }

        case "gm", "geomMatrix":
            if chunk.tag != "MATR"
            {
                fail InvalidFormatError{"Maya Binary skin geometry bind needs a matrix"}
            }

            .geometryBind = try readSkinMatrix(ref reader)

        case "en", "envelope", "skm", "skinMethod", "skinningMethod":
            try .readControl(part.base, ref reader)

        default:
            return
        }

        if reader.cursor.remaining()
        {
            fail invalidError("Maya Binary skin attribute '%' has trailing data", property)
        }
    }

    private mtd readControl!{T}(property: string, reader: *T) fail
    {
        if property == "en" or property == "envelope"
        {
            .envelope = Math.saturate(try reader.number())
            return
        }

        let method = try reader.integer()
        if method < 0 or method > 2
        {
            fail invalidError("Maya skin method needs a value from 0 to 2, found %", method)
        }

        .method = cast(u32, method)
    }

    private mtd readWeights!{T}(points, joints: IndexRange, reader: *T, available: u64) fail
    {
        let pointCount = cast(u64, points.last) - points.first + 1
        let jointCount = cast(u64, joints.last) - joints.first + 1
        if pointCount > available / jointCount
        {
            fail InvalidFormatError{"Maya skin weight range exceeds the input size"}
        }

        for point in points.first until points.last + 1
        {
            for joint in joints.first until joints.last + 1
            {
                try .setWeight(point, joint, try reader.number())
            }
        }
    }

    private mtd readSparseWeights(points: IndexRange, reader: *BinaryAttribute) fail
    {
        let count = cast(u64, points.last) - points.first + 1
        if count > reader.cursor.remaining() / 4
        {
            fail InvalidFormatError{"Maya Binary skin point range exceeds the input size"}
        }

        for point in points.first until points.last + 1
        {
            if point % 4096 == 0
            {
                try checkImportCancellation("Maya")
            }

            let joints = try reader.cursor.read!{u32}()
            if joints > reader.cursor.remaining() / 12
            {
                fail InvalidFormatError{"Maya Binary skin weights end before the declared entries"}
            }

            for _ in joints
            {
                let joint = try reader.cursor.read!{u32}()
                try .setWeight(point, joint, try reader.number())
            }
        }
    }

    private mtd setWeight(point, joint: u32, weight: f32) fail
    {
        if joint == Missing or weight < 0
        {
            fail InvalidFormatError{"Maya skin weights need valid influence indices and nonnegative values"}
        }

        discard .weights.add(Math.make64(point, joint), weight)
    }
}

private func readSkinMatrix!{T}(reader: *T)->Matrix4x4 fail
{
    var result: #returntype
    for row in 4
    {
        for column in 4
        {
            result.m[row, column] = try reader.number()
        }
    }

    return result
}

private struct AttributeRange
{
    base, range, tail: string = ""
}

// Separates the first bracketed range from an attribute path. The range keeps its closing bracket
// for the common Maya range parser. The tail starts after the optional separator dot.
private func attributeRange(text: string)->AttributeRange
{
    let begin = Utf8.indexOf(text, '[')
    if begin == Swag.U64.Max
    {
        return {base: text}
    }

    let rest = text[begin + 1 until]
    let end  = Utf8.indexOf(rest, ']')
    if end == Swag.U64.Max
    {
        return {base: text[until begin]}
    }

    let tail = rest[end + 1 until]
    return {text[until begin], rest[until end + 1], tail.count and tail[0] == '.' ? tail[1 until] : tail}
}

private func parsedRange(part: AttributeRange)->IndexRange fail
{
    if not part.range.count
    {
        fail invalidError("Maya skin attribute '%' needs an index range", part.base)
    }

    return try IndexRange.parse(part.range)
}

private func tweakValue(property: string)->bool
    => Utf8.startsWith(property, "vl[") or
       Utf8.startsWith(property, "vlist[") or
       Utf8.startsWith(property, "vertexList[")
