#global namespace Maya

using Core, Core.Math, Core.Errors

// One inclusive setAttr interval. File ranges may be written out of order.
struct IndexRange
{
    first, last: u32
}

impl IndexRange
{
    func parse(text: string)->IndexRange fail
    {
        if text.count < 2 or text[text.count - 1] != ']'
        {
            fail invalidError("Maya ASCII attribute range needs a closing bracket, found '%'", text)
        }

        let inner  = text[until text.count - 1]
        let split  = Utf8.indexOf(inner, ':')
        let start  = split == Swag.U64.Max ? inner : inner[until split]
        let finish = split == Swag.U64.Max ? start : inner[split + 1 until]
        let first  = catch StrConv.toU32(start)
        {
            fail invalidError("Maya ASCII attribute range needs a nonnegative index, found '%'", start)
        }

        let last = catch StrConv.toU32(finish)
        {
            fail invalidError("Maya ASCII attribute range needs a nonnegative index, found '%'", finish)
        }

        if last < first or last == Swag.U32.Max
        {
            fail invalidError("Maya ASCII attribute range cannot span indices % through %", first, last)
        }

        return {first, last}
    }
}

struct Edge
{
    start, end: u32
    smooth:     bool
}

// Corner indices into one UV set after the first.
struct CornerCoords
{
    set: u32
    ids: Array!{u32}
}

// The corners of the outer contour come first, then those of each hole.
struct Face
{
    edges: Array!{s32}
    holes: Array!{u32}              // First corner of each hole.
    uv:    Array!{u32}              // Corners of the first UV set, empty or one per corner.
    more:  Array!{CornerCoords}     // The same for the other UV sets.
    color: Array!{u32}
}

struct UvSet
{
    index:  u32
    points: HashTable!{u32, Vector2}
}

struct Shape
{
    positions:    HashTable!{u32, Vector3}
    offsets:      HashTable!{u32, Vector3}
    edges:        HashTable!{u32, Edge}
    uv:           HashTable!{u32, Vector2}     // Points of the UV set 0.
    moreUv:       Array!{UvSet}                // Other UV sets, by increasing index.
    normals:      HashTable!{u32, Vector3}     // Locked normals by face corner, in face order.
    colors:       HashTable!{u32, Vector4}
    faces:        HashTable!{u32, Face}
    groups:       HashTable!{u64, Array!{IndexRange}}
    binaryMesh:   [..] const u8 = []     // Stored geometry of an intermediate Maya Binary shape.
    faceCount:    u32
    intermediate: bool
    otherColors:  bool     // The file holds color sets after the first.
    lockedBinary: bool     // The binary file holds locked normals.
    smoothed:     bool     // Maya displays the smooth preview of this cage.
    flipped:      bool     // A NURBS surface whose normals point the other way.
    nurbs:        NurbsData
    curve:        Array!{Vector3}     // Sampled points of a NURBS curve.

    // Undeformed shape whose topology a skinned shape draws, or `Missing` for its own. Many
    // shapes can name one source, so none of them keeps a copy. See `Document.geometry`.
    source: u32 = Missing
}

impl Shape
{
    mtd read(name: string, reader: *Reader) fail
    {
        if name == ".io" or name == ".intermediateObject"
        {
            .intermediate = try reader.boolean()
            return
        }

        if name == ".dsm" or name == ".displaySmoothMesh"
        {
            .smoothed = (try reader.integer()) != 0
            return
        }

        if .nurbs.kind != .None
        {
            if name == ".cc" or name == ".cached"
            {
                try .nurbs.readAscii(reader)
            }
            else if name == ".op" or name == ".opposite"
            {
                .flipped = try reader.boolean()
            }
            else
            {
                try reader.skipArguments()
            }

            return
        }

        if isGroupComponents(name)
        {
            let plug = meshObjectPlug(name[1 until])
            if plug.valid and plug.group != Missing
            {
                discard .groups.add(objectGroupKey(plug), try readComponents(reader))
                return
            }
        }

        let bracket = Utf8.lastIndexOf(name, '[')
        if bracket == Swag.U64.Max
        {
            try reader.skipArguments()
            return
        }

        let attribute = name[until bracket]
        var uvSet     = Missing
        switch attribute
        {
        case ".vt", ".vrts", ".pt", ".pnts", ".ed", ".edge", ".clst[0].clsp",
             ".colorSet[0].colorSetPoints", ".fc", ".face", ".n", ".normals":
            break

        case ".uvsp":
            uvSet = 0

        default:
            uvSet = setIndex(attribute, ".uvst[", "].uvsp")
            if uvSet == Missing
            {
                uvSet = setIndex(attribute, ".uvSet[", "].uvSetPoints")
            }

            if uvSet == Missing
            {
                .otherColors = .otherColors or
                               setIndex(attribute, ".clst[", "].clsp") != Missing or
                               setIndex(attribute, ".colorSet[", "].colorSetPoints") != Missing
                try reader.skipArguments()
                return
            }
        }

        let range = try IndexRange.parse(name[bracket + 1 until])
        let count = cast(u64, range.last) - range.first + 1
        if count > reader.text.count
        {
            fail invalidError("Maya ASCII attribute range in '%' exceeds the input size", name)
        }

        if uvSet != Missing
        {
            let target = .uvPoints(uvSet)
            for index in range.first until range.last + 1
            {
                let u = try reader.number()
                let v = try reader.number()
                discard target.add(index, {u, 1 - v})
            }

            return
        }

        switch attribute
        {
        case ".vt", ".vrts":
            for index in range.first until range.last + 1
            {
                discard .positions.add(index, try reader.vector3())
            }

        case ".pt", ".pnts":
            for index in range.first until range.last + 1
            {
                discard .offsets.add(index, try reader.vector3())
            }

        case ".ed", ".edge":
            for index in range.first until range.last + 1
            {
                let start  = try readIndex(reader)
                let end    = try readIndex(reader)
                let smooth = try reader.boolean()
                discard .edges.add(index, {start, end, smooth})
            }

        case ".n", ".normals":
            for index in range.first until range.last + 1
            {
                // Maya writes 1e+20 for a normal it computes itself.
                let normal = try reader.vector3()
                if Math.abs(normal.x) < 1e19 and Math.abs(normal.y) < 1e19 and Math.abs(normal.z) < 1e19
                {
                    discard .normals.add(index, normal)
                }
            }

        case ".clst[0].clsp", ".colorSet[0].colorSetPoints":
            for index in range.first until range.last + 1
            {
                let rgb = try reader.vector3()
                let a   = try reader.number()
                discard .colors.add(index, {rgb.x, rgb.y, rgb.z, a})
            }

        case ".fc", ".face":
            for index in range.first until range.last + 1
            {
                discard .faces.add(index, try .readFace(reader))
            }

            .faceCount = Math.max(.faceCount, range.last + 1)

        default:
            break
        }
    }

    // The points of the UV set `index`, created empty when the file first names it.
    mtd uvPoints(index: u32)->*HashTable!{u32, Vector2}
        where result from me
    {
        if index == 0
        {
            return ref .uv
        }

        var at = 0_u64
        while at < .moreUv.count and .moreUv[at].index < index
        {
            at += 1
        }

        if at == .moreUv.count or .moreUv[at].index != index
        {
            .moreUv.insertAt(at, UvSet{index: index})
        }

        return ref .moreUv[at].points
    }

    // Why the locked normals of the file stay out of the mesh, or an empty string.
    mtd const normalsNote()->string
    {
        if .lockedBinary
        {
            return "Maya Binary locked normals"
        }

        if .normals.isEmpty()
        {
            return ""
        }

        var corners: u64
        for index in .faceCount
        {
            if let face = .faces.tryFind(index)
            {
                if not face.value.holes.isEmpty()
                {
                    return "Maya locked normals of a mesh with holes"
                }

                corners += face.value.edges.count
            }
        }

        for corner, _ in .normals
        {
            if corner >= corners
            {
                return "Maya locked normals that do not match the face corners"
            }
        }

        return ""
    }

    private mtd readFace(reader: *Reader)->Face fail
    {
        let marker = try reader.take()
        if marker != "f"
        {
            fail invalidError("Maya ASCII polygon needs an 'f' record, found '%'", marker)
        }

        var result: #returntype
        var contour = try readContour(reader, ref result)
        while reader.token.isArgument() and reader.token.text != "f"
        {
            let kind = try reader.take()
            if kind == "h"
            {
                result.holes.add(cast(u32, result.edges.count))
                contour = try readContour(reader, ref result)
                continue
            }

            if kind != "mu" and kind != "mf" and kind != "mh" and kind != "mc" and kind != "fc"
            {
                fail invalidError("Maya ASCII polygon does not recognize record '%'", kind)
            }

            let set   = kind == "mu" or kind == "mc" ? try readIndex(reader) : 0_u32
            let count = try readIndex(reader)

            // A record follows the contour it describes, or covers all the contours at once.
            let corners = cast(u32, result.edges.count)
            if count != contour and count != corners
            {
                fail invalidError("Maya ASCII polygon has % corners but provides % '%' indices", contour, count, kind)
            }

            let start = corners - count
            if kind == "mc" or kind == "fc"
            {
                try readCornerIndices(reader, set == 0 ? ref result.color : null, start, count)
            }
            else if set == 0
            {
                try readCornerIndices(reader, ref result.uv, start, count)
            }
            else
            {
                var at = 0_u64
                while at < result.more.count and result.more[at].set != set
                {
                    at += 1
                }

                if at == result.more.count
                {
                    result.more.add({set: set})
                }

                try readCornerIndices(reader, ref result.more[at].ids, start, count)
            }
        }

        // Contours without a record have no coordinate on their corners.
        if not result.uv.isEmpty()
        {
            padCorners(ref result.uv, result.edges.count)
        }

        if not result.color.isEmpty()
        {
            padCorners(ref result.color, result.edges.count)
        }

        for ref more in result.more
        {
            padCorners(ref more.ids, result.edges.count)
        }

        return result
    }
}

// Appends the edges of one contour to `face`, and returns how many it has.
private func readContour(reader: *Reader, face: *Face)->u32 fail
{
    let edges = try readIndex(reader)
    if edges < 3 or edges > reader.text.count
    {
        fail invalidError("Maya ASCII polygon edge count % is outside the input bounds", edges)
    }

    for _ in edges
    {
        let edge = try reader.integer()
        if edge < Swag.S32.Min or edge > Swag.S32.Max
        {
            fail invalidError("Maya ASCII polygon edge index % does not fit a signed 32-bit integer", edge)
        }

        face.edges.add(cast(s32, edge))
    }

    return edges
}

// Reads `count` corner indices into `target` from corner `start` on, or drops them without one.
private func readCornerIndices(reader: *Reader, target: maybe *Array!{u32}, start, count: u32) fail
{
    if target
    {
        padCorners(target, start)
        target.count = start
    }

    for _ in count
    {
        let value = try reader.integer()
        if target
        {
            if value < -1 or value >= Swag.U32.Max
            {
                fail invalidError("Maya ASCII polygon index % is outside the supported range", value)
            }

            target.add(value < 0 ? Missing : cast(u32, value))
        }
    }
}

private func padCorners(ids: *Array!{u32}, count: u64)
{
    while ids.count < count
    {
        ids.add(Missing)
    }
}

// The index of an attribute spelled `prefix`, index, `suffix`, or `Missing`.
private func setIndex(attribute, prefix, suffix: string)->u32
{
    if attribute.count <= prefix.count + suffix.count or
       not Utf8.startsWith(attribute, prefix) or
       not Utf8.endsWith(attribute, suffix)
    {
        return Missing
    }

    return catch StrConv.toU32(attribute[prefix.count until attribute.count - suffix.count]) orelse Missing
}

private func readIndex(reader: *Reader)->u32 fail
{
    let value = try reader.integer()
    if value < 0 or value >= Swag.U32.Max
    {
        fail invalidError("Maya ASCII index % is outside the supported range", value)
    }

    return cast(u32, value)
}
