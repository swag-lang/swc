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

struct Face
{
    edges: Array!{s32}
    uv:    Array!{u32}
    color: Array!{u32}
}

struct Shape
{
    positions:    HashTable!{u32, Vector3}
    offsets:      HashTable!{u32, Vector3}
    edges:        HashTable!{u32, Edge}
    uv:           HashTable!{u32, Vector2}
    colors:       HashTable!{u32, Vector4}
    faces:        HashTable!{u32, Face}
    groups:       HashTable!{u64, Array!{IndexRange}}
    binaryMesh:   [..] const u8 = []     // Stored geometry of an intermediate Maya Binary shape.
    faceCount:    u32
    intermediate: bool
}

impl Shape
{
    // Copies the undeformed topology without replacing the visible shape's material groups.
    mtd restoreSkinGeometry(source: *const Shape)
    {
        .positions = source.positions
        .offsets   = source.offsets
        .edges     = source.edges
        .uv        = source.uv
        .colors    = source.colors
        .faces     = source.faces
        .faceCount = source.faceCount
    }

    mtd read(name: string, reader: *Reader) fail
    {
        if name == ".io" or name == ".intermediateObject"
        {
            .intermediate = try reader.boolean()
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
        switch attribute
        {
        case ".vt", ".vrts", ".pt", ".pnts", ".ed", ".edge", ".uvsp",
             ".uvst[0].uvsp", ".uvSet[0].uvSetPoints", ".clst[0].clsp",
             ".colorSet[0].colorSetPoints", ".fc", ".face":
            break

        default:
            try reader.skipArguments()
            return
        }

        let range = try IndexRange.parse(name[bracket + 1 until])
        let count = cast(u64, range.last) - range.first + 1
        if count > reader.text.count
        {
            fail invalidError("Maya ASCII attribute range in '%' exceeds the input size", name)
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

        case ".uvsp", ".uvst[0].uvsp", ".uvSet[0].uvSetPoints":
            for index in range.first until range.last + 1
            {
                let u = try reader.number()
                let v = try reader.number()
                discard .uv.add(index, {u, 1 - v})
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

    private mtd readFace(reader: *Reader)->Face fail
    {
        let marker = try reader.take()
        if marker != "f"
        {
            fail invalidError("Maya ASCII polygon needs an 'f' record, found '%'", marker)
        }

        var result: #returntype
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

            result.edges.add(cast(s32, edge))
        }

        while reader.token.isArgument() and reader.token.text != "f"
        {
            let kind = try reader.take()
            if kind == "h"
            {
                fail UnsupportedFormatError{"Maya ASCII polygon holes are outside the supported mesh subset"}
            }

            if kind != "mu" and kind != "mf" and kind != "mc" and kind != "fc"
            {
                fail invalidError("Maya ASCII polygon does not recognize record '%'", kind)
            }

            let set   = kind == "mu" or kind == "mc" ? try readIndex(reader) : 0_u32
            let count = try readIndex(reader)
            let keep  = set == 0
            if keep and count != edges
            {
                fail invalidError("Maya ASCII polygon has % corners but provides % '%' indices", edges, count, kind)
            }

            var target = kind == "mu" or kind == "mf" ? ref result.uv : ref result.color
            if keep
            {
                target.clear()
            }

            for _ in count
            {
                let value = try reader.integer()
                if keep
                {
                    if value < -1 or value >= Swag.U32.Max
                    {
                        fail invalidError("Maya ASCII polygon index % is outside the supported range", value)
                    }

                    target.add(value < 0 ? Missing : cast(u32, value))
                }
            }
        }

        return result
    }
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
