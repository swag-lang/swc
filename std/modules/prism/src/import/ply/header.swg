#global #[Swag.StrictSafety]
#global namespace Ply

using Core, Core.Math

private const MaxHeaderBytes  = 1024_u64 * 1024
private const MaxProperties   = 256_u64
private const MaxElements     = 64_u64
private const MaxTextures     = 1024_u64
private const MaxMaterials    = 4096_u64
private const MaxExcerptBytes = 64_u64

func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    where result from nothing
        => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

func unsupportedError(format: string, values: ...)->Errors.UnsupportedFormatError
    where result from nothing
        => Errors.UnsupportedFormatError{Errors.mkString(Format.toString(format, values))}

func limitError(format: string, values: ...)->Errors.OverflowError
    where result from nothing
        => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}

// Returns the start of a word of the file, short enough to be quoted in an error.
func excerpt(word: string)->string => word[until Math.min(word.count, MaxExcerptBytes)]

enum Encoding
{
    Ascii
    BinaryLittle
    BinaryBig
}

enum ScalarType
{
    None
    S8
    U8
    S16
    U16
    S32
    U32
    F32
    F64
}

// What the importer reads a property for. `None` covers everything it skips.
enum Role: u32
{
    None

    // Vertex values.
    X
    Y
    Z
    NormalX
    NormalY
    NormalZ
    U
    V
    SplatRed     // Zeroth harmonic of a Gaussian splat, one per color channel.
    SplatGreen
    SplatBlue

    // Vertex or face values.
    Red
    Green
    Blue
    Alpha

    // Material values. The diffuse color uses the color roles.
    Shininess     // Phong exponent.

    // Face values.
    TextureNumber      // Index of the texture file drawn on the face.
    MaterialNumber     // Row of the material drawn on the face.
    Corners            // List of vertex indices.
    CornerUvs          // List of two texture coordinates per corner.
}

const RoleCount = cast(u32, Role.CornerUvs) + 1

enum ElementKind
{
    Other
    Vertex
    Face
    Strips     // Triangle strips, one list of vertex indices where -1 starts a new strip.
    Grid       // Samples of a range scanner, one list of no or one vertex index each.
    Material
}

// One property, or a run of neighbouring scalars that are skipped together.
struct Property
{
    role:      Role
    isList:    bool
    type:      ScalarType     // Type of the scalar, or of the items of the list.
    countType: ScalarType     // Type of the item count of a list.
    values:    u64            // Scalars of the run.
    bytes:     u64            // Binary size of the run.

    // Whether a text row can end before this list: it is unused, and nothing follows it. Tools that
    // declare a list for a vertex and then write none leave such rows.
    canBeMissing: bool
}

struct Element
{
    kind:       ElementKind
    count:      u64
    properties: Array!{Property}
    types:      [RoleCount] ScalarType     // Type of the property read for each role.
    declared:   u64     // Properties the header declares, before skipped runs are merged.
    hasLists:   bool
    rowValues:  u64     // Fewest values of a row, those of a row whose lists are empty.
    rowBytes:   u64     // Fewest binary bytes of a row.
    bodyStart:  u64     // First byte of the rows, set for faces stored before the vertices.
    name:       String     // As the header declares it.
    skipped:    Array!{String}     // Vertex properties that are not read but change the look.
}

struct Header
{
    encoding:  Encoding
    elements:  Array!{Element}
    textures:  Array!{String}     // Files named by `comment TextureFile` lines, in order.
    columns:   u64     // Size of a range grid, zero when the file does not give it.
    rows:      u64
    bodyStart: u64
}

private func scalarType(name: string)->ScalarType
{
    switch name
    {
    case "char", "int8":      return .S8
    case "uchar", "uint8":    return .U8
    case "short", "int16":    return .S16
    case "ushort", "uint16":  return .U16
    case "int", "int32":      return .S32
    case "uint", "uint32":    return .U32
    case "float", "float32":  return .F32
    case "double", "float64": return .F64
    default: return .None
    }
}

func scalarSize(type: ScalarType)->u64
{
    switch #complete type
    {
    case .None:            return 0
    case .S8, .U8:         return 1
    case .S16, .U16:       return 2
    case .S32, .U32, .F32: return 4
    case .F64:             return 8
    }
}

func isReal(type: ScalarType)->bool => type == .F32 or type == .F64

private func elementKind(name: string)->ElementKind
{
    switch name
    {
    case "vertex":     return .Vertex
    case "face":       return .Face
    case "tristrips":  return .Strips
    case "range_grid": return .Grid
    case "material":   return .Material
    default:           return .Other
    }
}

private func colorRole(name: string)->Role
{
    switch name
    {
    case "red", "diffuse_red", "r":     return .Red
    case "green", "diffuse_green", "g": return .Green
    case "blue", "diffuse_blue", "b":   return .Blue
    case "alpha", "diffuse_alpha", "a": return .Alpha
    default: return .None
    }
}

private func vertexRole(name: string)->Role
{
    switch name
    {
    case "x":                                return .X
    case "y":                                return .Y
    case "z":                                return .Z
    case "nx", "normal_x":                   return .NormalX
    case "ny", "normal_y":                   return .NormalY
    case "nz", "normal_z":                   return .NormalZ
    case "s", "u", "texture_u", "texture_s": return .U
    case "t", "v", "texture_v", "texture_t": return .V
    case "f_dc_0":                           return .SplatRed
    case "f_dc_1":                           return .SplatGreen
    case "f_dc_2":                           return .SplatBlue
    default:                                 return colorRole(name)
    }
}

private func roleOf(kind: ElementKind, name: string, isList: bool)->Role
{
    switch #complete kind
    {
    case .Other:
        return .None

    case .Vertex:
        return isList ? .None : vertexRole(name)

    case .Material:
        switch name
        {
        case "opacity":        return isList ? .None : .Alpha
        case "specular_power": return isList ? .None : .Shininess
        default:               return isList ? .None : colorRole(name)
        }

    case .Face, .Strips, .Grid:
        if not isList
        {
            switch name
            {
            case "texnumber":      return .TextureNumber
            case "material_index": return .MaterialNumber
            default: return colorRole(name)
            }
        }

        switch name
        {
        case "vertex_indices", "vertex_index": return .Corners
        case "texcoord": return .CornerUvs
        default:         return .None
        }
    }
}

impl Element
{
    // Returns the type of the property read as `role`, `None` when the element has none.
    mtd const typeOf(role: Role)->ScalarType => .types[cast(u32, role)]

    mtd const has(role: Role)->bool => .typeOf(role) != .None

    mtd const hasColors()->bool => .has(.Red) and .has(.Green) and .has(.Blue)

    // Returns the fewest values of a text row.
    mtd const textRowValues()->u64
    {
        return not .properties.isEmpty() and .properties.back().canBeMissing ? .rowValues - 1 : .rowValues
    }

    // Appends a property. The first one wins when two of them name the same value.
    private mtd addProperty(name: string, type, countType: ScalarType)
    {
        with var property: Property
        {
            .isList    = countType != .None
            .type      = type
            .countType = countType
            .values    = 1
            .bytes     = scalarSize(.isList ? countType : type)
            .role      = roleOf(me.kind, name, .isList)
            if me.has(.role)
            {
                .role = .None
            }
        }

        if property.role != .None
        {
            .types[cast(u32, property.role)] = type
        }
        else if .kind == .Vertex
        {
            switch name
            {
            case "intensity", "scalar_intensity", "scalar_Intensity", "opacity", "scale_0", "rot_0", "f_rest_0":
                .skipped.add(String.from(name))
            default:
                break
            }
        }

        if not .properties.isEmpty()
        {
            .properties.backPtr().canBeMissing = false
            property.canBeMissing = property.isList and property.role == .None
        }

        .declared  += 1
        .hasLists  = .hasLists or property.isList
        .rowValues += 1
        .rowBytes  += property.bytes

        if property.role == .None and not property.isList and not .properties.isEmpty()
        {
            let last = .properties.backPtr()
            if last.role == .None and not last.isList
            {
                last.values += 1
                last.bytes  += property.bytes
                return
            }
        }

        .properties.add(property)
    }
}

// The words of one header line. Unlike in OBJ, `#` is an ordinary character.
private struct Words
{
    line:   string
    offset: u64
}

private func isBlank(value: u8)->bool => value == ' ' or value == '\t'

private impl Words
{
    // Returns the next word, empty at the end of the line.
    mtd next()->string
    {
        while .offset < .line.count and isBlank(.line[.offset])
        {
            .offset += 1
        }

        let start = .offset
        while .offset < .line.count and not isBlank(.line[.offset])
        {
            .offset += 1
        }

        return .line[start until .offset]
    }

    mtd const rest()->string => Latin1.trim(.line[.offset to])
}

// Reports whether `head` starts with the signature line: `ply` in either case, possibly followed
// by blanks.
func isSignature(head: [..] const u8)->bool
{
    if head.count < 4 or
       (head[0] != 'p' and head[0] != 'P') or
       (head[1] != 'l' and head[1] != 'L') or
       (head[2] != 'y' and head[2] != 'Y')
    {
        return false
    }

    var offset = 3_u64
    while offset < head.count and isBlank(head[offset])
    {
        offset += 1
    }

    return offset < head.count and (head[offset] == '\n' or head[offset] == '\r')
}

private impl Header
{
    mtd readFormat(words: *Words) fail
    {
        let kind = words.next()
        switch kind
        {
        case "ascii":                .encoding = .Ascii
        case "binary_little_endian": .encoding = .BinaryLittle
        case "binary_big_endian":    .encoding = .BinaryBig
        default:                     fail unsupportedError("PLY format \"%\" is not supported", excerpt(kind))
        }

        // 1.0 is the only version published; a later minor one would keep the structure read here.
        let version = words.next()
        if version.count and version != "1" and not Utf8.startsWith(version, "1.")
        {
            fail unsupportedError("PLY version \"%\" is not supported", excerpt(version))
        }
    }

    mtd readElement(words: *Words) fail
    {
        if .elements.count >= MaxElements
        {
            fail limitError("PLY header exceeds the limit of % elements", MaxElements)
        }

        let name  = words.next()
        let count = words.next()
        if not count.count
        {
            fail invalidError("PLY header has an element without a name and a count")
        }

        let parsed = catch StrConv.parseU64(count) as e
        {
            fail invalidError("PLY element \"%\" needs a count, found \"%\": %", excerpt(name), excerpt(count), Errors.message(e))
        }

        if parsed.eat != count.count or parsed.ovf
        {
            fail invalidError("PLY element \"%\" needs a count, found \"%\"", excerpt(name), excerpt(count))
        }

        let kind = elementKind(name)
        for element in .elements where kind != .Other and element.kind == kind
        {
            fail invalidError("PLY header declares element \"%\" twice", name)
        }

        if kind == .Material and parsed.value > MaxMaterials
        {
            fail limitError("PLY header exceeds the limit of % materials", MaxMaterials)
        }

        .elements.add({kind: kind, count: parsed.value, name: String.from(name)})
    }

    mtd readProperty(words: *Words) fail
    {
        if .elements.isEmpty()
        {
            fail invalidError("PLY header declares a property before any element")
        }

        let element = .elements.backPtr()
        if element.declared >= MaxProperties
        {
            fail limitError("PLY element exceeds the limit of % properties", MaxProperties)
        }

        var typeName  = words.next()
        var countType = ScalarType.None
        if typeName == "list"
        {
            let countName = words.next()
            countType = scalarType(countName)
            if countType == .None or isReal(countType)
            {
                fail invalidError("PLY list property needs an integer count type, found \"%\"", excerpt(countName))
            }

            typeName = words.next()
        }

        let type = scalarType(typeName)
        if type == .None
        {
            fail invalidError("PLY property needs a scalar type, found \"%\"", excerpt(typeName))
        }

        let name = words.next()
        if not name.count
        {
            fail invalidError("PLY header has a property without a name")
        }

        element.addProperty(name, type, countType)
    }

    // Range scanners give the size of their grid in the general information of the file.
    mtd readInfo(words: *Words)
    {
        let name   = words.next()
        let value  = words.next()
        let parsed = catch StrConv.parseU64(value)
        {
            return
        }
        if parsed.eat != value.count or parsed.ovf
        {
            return
        }

        switch name
        {
        case "num_cols": .columns = parsed.value
        case "num_rows": .rows = parsed.value
        }
    }

    // Scanning tools name the image files of a textured mesh in comments.
    mtd readComment(words: *Words) fail
    {
        if words.next() != "TextureFile"
        {
            return
        }

        if .textures.count >= MaxTextures
        {
            fail limitError("PLY header exceeds the limit of % texture files", MaxTextures)
        }

        .textures.add(words.rest())
    }
}

impl Header
{
    // Returns the number of materials the file holds.
    mtd const materialCount()->u64
    {
        for element in .elements where element.kind == .Material
        {
            return element.count
        }

        return 0
    }

    // Reads the header of `bytes`, whose lines end with LF, CRLF or CR alone.
    func parse(bytes: [..] const u8)->Header fail
    {
        if not isSignature(bytes)
        {
            fail invalidError("PLY file does not start with the ply signature")
        }

        var result:      #returntype
        var hasFormat:   bool
        var bareReturns: bool
        var offset = 0_u64
        let limit  = Math.min(bytes.count, MaxHeaderBytes)
        for
        {
            var end = offset
            while end < limit and bytes[end] != '\n' and bytes[end] != '\r'
            {
                end += 1
            }

            if end == limit
            {
                break
            }

            var words    = Words{line: cast(string, bytes[offset until end])}
            let isReturn = bytes[end] == '\r'
            let isPair   = isReturn and end + 1 < bytes.count and bytes[end + 1] == '\n'
            let isFirst  = offset == 0
            if isFirst
            {
                bareReturns = isReturn and not isPair
            }

            // After a header of CR lines, a line feed is the first byte of the body.
            offset = isPair and not bareReturns ? end + 2 : end + 1
            if isFirst
            {
                continue
            }

            // Unknown keywords carry nothing the scene needs.
            switch words.next()
            {
            case "obj_info":
                result.readInfo(ref words)

            case "comment":
                try result.readComment(ref words)

            case "format":
                try result.readFormat(ref words)
                hasFormat = true

            case "element":
                try result.readElement(ref words)

            case "property":
                try result.readProperty(ref words)

            case "end_header":
                if not hasFormat
                {
                    fail invalidError("PLY header is missing its format line")
                }

                result.bodyStart = offset
                return result
            }
        }

        if bytes.count > MaxHeaderBytes
        {
            fail limitError("PLY header exceeds the limit of %", Format.byteSize(MaxHeaderBytes))
        }

        fail invalidError("PLY file ends before end_header")
    }
}
