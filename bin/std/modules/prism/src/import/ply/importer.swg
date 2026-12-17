#global namespace Ply

using Core, Core.Math

private const CancellationElements = 65536_u64
private const MaxProperties        = 64_u64
private const MaxElements          = 64_u64
private const MaxFaceCorners       = 4096_u64

private func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

private func unsupportedError(format: string, values: ...)->Errors.UnsupportedFormatError
    => Errors.UnsupportedFormatError{Errors.mkString(Format.toString(format, values))}

private func limitError(format: string, values: ...)->Errors.OverflowError
    => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}

private enum Encoding
{
    Ascii
    BinaryLittle
    BinaryBig
}

private enum ScalarType
{
    S8
    U8
    S16
    U16
    S32
    U32
    F32
    F64
}

private struct Property
{
    name:      String
    type:      ScalarType
    isList:    bool
    countType: ScalarType
}

private struct Element
{
    name:       String
    count:      u64
    properties: Array!{Property}
}

private struct ScalarLookup
{
    found: bool
    type:  ScalarType
}

private func scalarType(name: string)->ScalarLookup
{
    switch name
    {
    case "char", "int8":      return {true, ScalarType.S8}
    case "uchar", "uint8":    return {true, ScalarType.U8}
    case "short", "int16":    return {true, ScalarType.S16}
    case "ushort", "uint16":  return {true, ScalarType.U16}
    case "int", "int32":      return {true, ScalarType.S32}
    case "uint", "uint32":    return {true, ScalarType.U32}
    case "float", "float32":  return {true, ScalarType.F32}
    case "double", "float64": return {true, ScalarType.F64}
    }

    return {false, ScalarType.U8}
}

private func scalarSize(type: ScalarType)->u64
{
    switch type
    {
    case .S8, .U8:         return 1
    case .S16, .U16:       return 2
    case .S32, .U32, .F32: return 4
    case .F64:             return 8
    }
}

// Reads the values of the body, as text tokens or as binary scalars.
private struct Cursor
{
    bytes:    [..] const u8
    offset:   u64
    encoding: Encoding
}

private impl Cursor
{
    mtd readScalar(type: ScalarType)->f64 fail
    {
        if .encoding == .Ascii
        {
            while .offset < .bytes.count and
                  (.bytes[.offset] == ' ' or
                   .bytes[.offset] == '\t' or
                   .bytes[.offset] == '\r' or
                   .bytes[.offset] == '\n')
            {
                .offset += 1
            }

            let start = .offset
            while .offset < .bytes.count and
                  not (.bytes[.offset] == ' ' or
                       .bytes[.offset] == '\t' or
                       .bytes[.offset] == '\r' or
                       .bytes[.offset] == '\n')
            {
                .offset += 1
            }

            if start == .offset
            {
                fail invalidError("PLY body ends before every value is read")
            }

            let token  = cast(string, .bytes[start until .offset])
            let parsed = catch StrConv.parseF64Invariant(token) as e
            {
                fail invalidError("PLY body has an invalid number \"%\": %", token, Errors.message(e))
            }

            if parsed.eat != token.count or parsed.ovf or not Math.isFinite(parsed.value)
            {
                fail invalidError("PLY body has an invalid number \"%\"", token)
            }

            return parsed.value
        }

        let size = scalarSize(type)
        if .offset + size > .bytes.count
        {
            fail invalidError("PLY body ends before every value is read")
        }

        var raw = 0_u64
        for index in size
        {
            let byte = cast(u64, .bytes[.encoding == .BinaryLittle ? .offset + size - 1 - index : .offset + index])
            raw = (raw << 8) | byte
        }

        .offset += size
        switch type
        {
        case .S8:  return cast(f64, cast #bit(s8, cast(u8, raw)))
        case .U8:  return cast(f64, raw)
        case .S16: return cast(f64, cast #bit(s16, cast(u16, raw)))
        case .U16: return cast(f64, raw)
        case .S32: return cast(f64, cast #bit(s32, cast(u32, raw)))
        case .U32: return cast(f64, raw)
        case .F32: return cast(f64, cast #bit(f32, cast(u32, raw)))
        case .F64: return cast #bit(f64, raw)
        }
    }
}

private func srgbToLinear(value: f32)->f32
{
    if value <= 0.04045
    {
        return value / 12.92
    }

    return Math.pow((value + 0.055) / 1.055, 2.4)
}

// Replaces the points of a cloud, which a scene cannot draw, with one small tetrahedron each,
// centred on the point and sized from the spacing the cloud has, so it reads as a cloud at any
// distance. A point keeps its color; the normal of a corner points away from the centre.
private func markPoints(cloud: Primitive, options: ImportOptions)->Primitive fail
{
    let count = cloud.positions.count
    if count * 4 > options.maxVertices or count * 12 > options.maxIndices or count * 4 > Swag.U32.Max
    {
        fail limitError("PLY point cloud exceeds the limit of % vertices once drawn", options.maxVertices)
    }

    var low  = cloud.positions[0]
    var high = low
    for point in cloud.positions
    {
        low  = {Math.min(low.x, point.x), Math.min(low.y, point.y), Math.min(low.z, point.z)}
        high = {Math.max(high.x, point.x), Math.max(high.y, point.y), Math.max(high.z, point.z)}
    }

    let diagonal = (high - low).length()
    var radius   = 0.01_f32
    if diagonal > 0
    {
        let spacing = diagonal / Math.pow(cast(f32, count), 1.0 / 3.0)
        radius = Math.clamp(spacing * 0.35, diagonal * 0.0005, diagonal * 0.02)
    }

    let corners: [4] Vector3 = [{1, 1, 1}, {1, -1, -1}, {-1, 1, -1}, {-1, -1, 1}]
    let faces:   [12] u32    = [0, 1, 2, 0, 3, 1, 0, 2, 3, 1, 3, 2]
    var result:  Primitive
    result.positions.reserve(count * 4)
    result.normals.reserve(count * 4)
    result.indices.reserve(count * 12)
    for point, index in cloud.positions
    {
        let first = cast(u32, index * 4)
        for corner in corners
        {
            let direction = corner.normalized()
            result.positions.add(point + direction * radius)
            result.normals.add(direction)
            if not cloud.colors.isEmpty()
            {
                result.colors.add(cloud.colors[index])
            }
        }

        for face in faces
        {
            result.indices.add(first + face)
        }

        if index % CancellationElements == CancellationElements - 1
        {
            try checkImportCancellation("PLY")
        }
    }

    return #move result
}

private func parse(bytes: [..] const u8, options: ImportOptions)->Scene fail
{
    if bytes.count > options.maxInputBytes
    {
        fail limitError("PLY input exceeds the limit of % bytes", options.maxInputBytes)
    }

    // Header lines, up to `end_header`.
    var offset     = 0_u64
    var encoding   = Encoding.Ascii
    var sawFormat  = false
    var elements: Array!{Element}
    var lineNumber = 0_u64
    var bodyStart  = 0_u64
    var ended      = false
    while offset < bytes.count
    {
        var end = offset
        while end < bytes.count and bytes[end] != '\n'
        {
            end += 1
        }

        var lineEnd = end
        if lineEnd > offset and bytes[lineEnd - 1] == '\r'
        {
            lineEnd -= 1
        }

        let line = cast(string, bytes[offset until lineEnd])
        lineNumber += 1
        offset     = end + 1
        if lineNumber == 1
        {
            if line != "ply"
            {
                fail invalidError("PLY file does not start with the ply signature")
            }

            continue
        }

        let word = Obj.nextToken(line, 0)
        if word.value == "end_header"
        {
            bodyStart = Math.min(offset, bytes.count)
            ended     = true
            break
        }

        switch word.value
        {
        case "format":
            let kind = Obj.nextToken(line, word.next)
            switch kind.value
            {
            case "ascii":                encoding = .Ascii
            case "binary_little_endian": encoding = .BinaryLittle
            case "binary_big_endian":    encoding = .BinaryBig
            default:                     fail unsupportedError("PLY format \"%\" is not supported", kind.value)
            }

            sawFormat = true

        case "element":
            if elements.count >= MaxElements
            {
                fail limitError("PLY header declares more than % elements", MaxElements)
            }

            let name   = Obj.nextToken(line, word.next)
            let count  = Obj.nextToken(line, name.next)
            let parsed = catch StrConv.parseU64(count.value) as e
            {
                fail invalidError("PLY element \"%\" has an invalid count: %", name.value, Errors.message(e))
            }

            if name.value.count == 0 or parsed.eat != count.value.count
            {
                fail invalidError("PLY header has an element without a name and a count")
            }

            var element: Element
            element.name  = String.from(name.value)
            element.count = parsed.value
            elements.add(#move element)

        case "property":
            if elements.isEmpty()
            {
                fail invalidError("PLY header declares a property before any element")
            }

            let first = Obj.nextToken(line, word.next)
            var property: Property
            if first.value == "list"
            {
                let countType = Obj.nextToken(line, first.next)
                let itemType  = Obj.nextToken(line, countType.next)
                let name      = Obj.nextToken(line, itemType.next)
                let countKind = scalarType(countType.value)
                let itemKind  = scalarType(itemType.value)
                if not countKind.found or not itemKind.found or name.value.count == 0
                {
                    fail invalidError("PLY header has an invalid list property")
                }

                property.isList    = true
                property.countType = countKind.type
                property.type      = itemKind.type
                property.name      = String.from(name.value)
            }
            else
            {
                let name = Obj.nextToken(line, first.next)
                let kind = scalarType(first.value)
                if not kind.found or name.value.count == 0
                {
                    fail invalidError("PLY header has an invalid property")
                }

                property.type = kind.type
                property.name = String.from(name.value)
            }

            if elements[elements.count - 1].properties.count >= MaxProperties
            {
                fail limitError("PLY element has more than % properties", MaxProperties)
            }

            elements[elements.count - 1].properties.add(#move property)
        }
    }

    if not ended or not sawFormat
    {
        fail invalidError("PLY header is incomplete")
    }

    var cursor: Cursor
    cursor.bytes    = bytes
    cursor.offset   = bodyStart
    cursor.encoding = encoding

    var primitive: Primitive
    var hasNormals = false
    var hasColors  = false
    var readIndex  = 0_u64
    for element in elements
    {
        let isVertex = element.name == "vertex"
        let isFace   = element.name == "face"
        var px, py, pz, nx, ny, nz, cr, cg, cb, ca, pu, pv: u64
        px = Swag.U64.Max
        py = px
        pz = px
        nx = px
        ny = px
        nz = px
        cr = px
        cg = px
        cb = px
        ca = px
        pu = px
        pv = px
        var listProperty = Swag.U64.Max
        for property, index in element.properties
        {
            let name = property.name.toString()
            if isVertex and not property.isList
            {
                switch name
                {
                case "x":                                px = index
                case "y":                                py = index
                case "z":                                pz = index
                case "nx":                               nx = index
                case "ny":                               ny = index
                case "nz":                               nz = index
                case "red":                              cr = index
                case "green":                            cg = index
                case "blue":                             cb = index
                case "alpha":                            ca = index
                case "s", "u", "texture_u", "texture_s": pu = index
                case "t", "v", "texture_v", "texture_t": pv = index
                }
            }

            if isFace and property.isList and (name == "vertex_indices" or name == "vertex_index")
            {
                listProperty = index
            }
        }

        if isVertex
        {
            if px == Swag.U64.Max or py == Swag.U64.Max or pz == Swag.U64.Max
            {
                fail invalidError("PLY vertices do not have x, y and z properties")
            }

            if element.count > options.maxVertices or element.count > Swag.U32.Max
            {
                fail limitError("PLY scene exceeds the limit of % vertices", Math.min(options.maxVertices, Swag.U32.Max))
            }

            hasNormals = nx != Swag.U64.Max and ny != Swag.U64.Max and nz != Swag.U64.Max
            hasColors  = cr != Swag.U64.Max and cg != Swag.U64.Max and cb != Swag.U64.Max
            let hasUv = pu != Swag.U64.Max and pv != Swag.U64.Max
            var uvs:    Array!{Vector2}
            var values: Array!{f64}
            values.resize(element.properties.count)
            for row in element.count
            {
                for property, index in element.properties
                {
                    if property.isList
                    {
                        let size = cast(u64, try cursor.readScalar(property.countType))
                        for size
                        {
                            discard try cursor.readScalar(property.type)
                        }

                        values[index] = 0
                    }
                    else
                    {
                        values[index] = try cursor.readScalar(property.type)
                    }
                }

                primitive.positions.add({cast(f32, values[px]), cast(f32, values[py]), cast(f32, values[pz])})
                if hasNormals
                {
                    let normal = Vector3{cast(f32, values[nx]), cast(f32, values[ny]), cast(f32, values[nz])}.normalizedOrZero()
                    primitive.normals.add(normal)
                }

                if hasColors
                {
                    // Colors are 8-bit sRGB unless the file stores floats, which are already in 0..1.
                    let scale: f32 = element.properties[cr].type == .F32 or element.properties[cr].type == .F64 ? 1 : 255
                    primitive.colors.add({srgbToLinear(Math.clamp(cast(f32, values[cr]) / scale, 0, 1)),
                                          srgbToLinear(Math.clamp(cast(f32, values[cg]) / scale, 0, 1)),
                                          srgbToLinear(Math.clamp(cast(f32, values[cb]) / scale, 0, 1)),
                                          ca == Swag.U64.Max ? 1 : Math.clamp(cast(f32, values[ca]) / scale, 0, 1)})
                }

                if hasUv
                {
                    uvs.add({cast(f32, values[pu]), 1 - cast(f32, values[pv])})
                }

                if row % CancellationElements == CancellationElements - 1
                {
                    try checkImportCancellation("PLY")
                }
            }

            if hasUv
            {
                primitive.texCoordSets.add(#move uvs)
            }
        }
        else
        {
            for row in element.count
            {
                for property, index in element.properties
                {
                    if not property.isList
                    {
                        discard try cursor.readScalar(property.type)
                        continue
                    }

                    let size = cast(u64, try cursor.readScalar(property.countType))
                    if isFace and index == listProperty
                    {
                        if size > MaxFaceCorners
                        {
                            fail limitError("PLY face has more than % corners", MaxFaceCorners)
                        }

                        var corners: [MaxFaceCorners] u32
                        for corner in size
                        {
                            let value = try cursor.readScalar(property.type)
                            if value < 0 or value >= cast(f64, primitive.positions.count)
                            {
                                fail invalidError("PLY face % refers to a vertex outside the file", row)
                            }

                            corners[corner] = cast(u32, value)
                        }

                        // Fan triangulation: exact for triangles and convex polygons.
                        for corner in 2 until size
                        {
                            if primitive.indices.count + 3 > options.maxIndices
                            {
                                fail limitError("PLY scene exceeds the limit of % triangle indices", options.maxIndices)
                            }

                            primitive.indices.add(corners[0])
                            primitive.indices.add(corners[corner - 1])
                            primitive.indices.add(corners[corner])
                        }
                    }
                    else
                    {
                        for size
                        {
                            discard try cursor.readScalar(property.type)
                        }
                    }
                }

                if (readIndex + row) % CancellationElements == CancellationElements - 1
                {
                    try checkImportCancellation("PLY")
                }
            }

            readIndex += element.count
        }
    }

    if primitive.positions.isEmpty()
    {
        fail invalidError("PLY file contains no vertices")
    }

    if primitive.indices.isEmpty()
    {
        primitive = try markPoints(primitive, options)
    }

    if options.maxNodes == 0
    {
        fail limitError("PLY scene exceeds the limit of % nodes", options.maxNodes)
    }

    var result: Scene
    var mesh:   Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return #move result
}

// Imports Stanford PLY triangle meshes, in ASCII and in binary of either byte order.
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"PLY - Polygon File Format", ".ply"}

    mtd impl matches(head: [..] const u8)->bool
        => head.count >= 4 and
           head[0] == 'p' and
           head[1] == 'l' and
           head[2] == 'y' and
           (head[3] == '\n' or head[3] == '\r')

    mtd impl load(bytes: [..] const u8, _: maybe string, options: ImportOptions)->Scene fail
        => try parse(bytes, options)
}
