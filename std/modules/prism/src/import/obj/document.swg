#global namespace Obj

using Core, Core.Math

private const MaxFaceCorners = 16384_u64

// Lines read between two checks for cancellation.
private const CancellationLines = 4096_u64

// Meshes and primitives a document can be split into. Above, its groups are only labels of faces, as
// in files that name each of them, and one draw per group would cost more than it tells.
private const MaxMeshes     = 4096_u64
private const MaxPrimitives = 65536_u64

// Marks an absent source value or an index not known yet.
const NoIndex = Swag.U32.Max

// Vertex colors go up to 255 in a document with a component above this value, and up to 1, give or
// take an overshoot, in the others.
private const MaxUnitColor = 2_f32

// The source values a face corner reads, already checked against the arrays.
struct Corner
{
    position: u32
    texCoord: u32
    normal:   u32     // Also absent when the file gives a normal without a direction.
}

struct Face
{
    firstCorner: u32
    cornerCount: u32
    part:        u32     // Index in the parts of the document.
    smoothing:   u32     // Smoothing group, or zero for a flat face.
}

// The faces of one mesh drawn with one material.
struct Part
{
    mesh:         u32
    material:     u32
    hasTexCoords: bool
    hasNormals:   bool     // Whether a face has normals or a smoothing group.
}

// The points or the segments that one part draws, as positions: one per point, two per segment.
struct PartMarks
{
    part:     u32
    kind:     MarkKind
    vertices: Array!{u32}
}

// The statements of a file as flat arrays, before they become meshes.
struct Document
{
    options:        ImportOptions
    materials:      MaterialLibrary
    positions:      Array!{Vector3}
    colors:         Array!{Vector4}     // Linear colors, one per position, or empty.
    texCoords:      Array!{Vector2}
    normals:        Array!{Vector3}     // Unit normals, or zero vectors.
    corners:        Array!{Corner}
    faces:          Array!{Face}
    parts:          Array!{Part}
    meshNames:      Array!{String}
    marks:          Array!{PartMarks}     // What the `p` and `l` statements draw, by part and kind.
    curveCount:     u64      // Number of curves and surfaces, which are not drawn.
    needsSmoothing: bool     // Whether a corner takes its normal from a smoothing group.

    private
    {
        meshIndices:     HashTable!{String, u32}
        partIndices:     HashTable!{u64, u32}
        meshName:        String
        mesh:            u32     = NoIndex     // Mesh of `meshName`, unknown until a face needs it.
        material:        u32     = NoMaterial
        currentParts:    [2] u32 = [NoIndex, NoIndex]     // Parts of the next face, without and with coordinates.
        smoothing:       u32
        hasObjects:      bool     // Whether an `o` was read: groups no longer name the meshes.
        isMerged:        bool     // Whether the names were too many, and one mesh holds every face.
        maxColor:        f32
        triangleIndices: u64     // Indices the faces read so far take when none is degenerate.
        markIndices:     u64     // Positions in `marks`.
        partMarks:       HashTable!{u64, u32}     // Entry of `marks` of each part and kind.
    }
}

impl Document
{
    func read(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Document fail
        where result from options
    {
        with var result: #returntype
        {
            .options   = options
            .materials = MaterialLibrary.create(baseDirectory, options, bytes.count)
        }

        let wideText = wideTextOf(bytes)
        var reader   = LineReader.create(wideText.isEmpty() ? bytes : wideText.toSlice())
        var lines    = 0_u64
        while reader.readLine()
        {
            lines += 1
            if lines % CancellationLines == 0
            {
                try checkImportCancellation("OBJ")
            }

            try result.readStatement(reader.line, reader.lineNumber)
        }

        try result.finishColors()
        return result
    }

    private mtd readStatement(line: string, lineNumber: u64) fail
    {
        let directive = nextToken(line, 0)
        let offset    = directive.next
        switch directive.value
        {
        case "v":
            try .readPosition(line, offset, lineNumber)

        case "vt":
            try .checkCount(.texCoords.count, "texture coordinates")
            var cursor = offset
            let u      = try readCoordinate(line, ref cursor, lineNumber, "texture U", isOptional: false)
            let v      = try readCoordinate(line, ref cursor, lineNumber, "texture V", isOptional: true)

            // OBJ measures V from the bottom. Prism's texture coordinates start at the top.
            .texCoords.add({u, 1 - v})

        case "vn":
            try .checkCount(.normals.count, "normals")
            var cursor = offset
            let normal = Vector3{try readCoordinate(line, ref cursor, lineNumber, "normal X", isOptional: false),
                                 try readCoordinate(line, ref cursor, lineNumber, "normal Y", isOptional: false),
                                 try readCoordinate(line, ref cursor, lineNumber, "normal Z", isOptional: false)}
            let scale = Math.max(Math.abs(normal.x), Math.max(Math.abs(normal.y), Math.abs(normal.z)))
            .normals.add(scale == 0 ? {} : (normal / scale).normalized())

        case "f", "fo":
            try .readFace(line, offset, lineNumber)

        case "p":
            try .readPoints(line, offset, lineNumber)

        case "l":
            try .readLines(line, offset, lineNumber)

        case "curv", "curv2", "surf":
            .curveCount += 1

        case "s":
            .smoothing = smoothingGroup(nextToken(line, offset).value)

        case "o":
            if not .isMerged
            {
                .hasObjects = true
                .nameMesh(textOf(nameOf(line, offset)))
            }

        case "g":
            if not .hasObjects and not .isMerged
            {
                .nameMesh(textOf(nameOf(line, offset)))
            }

        case "usemtl":
            .material     = try .materials.select(textOf(nameOf(line, offset)))
            .currentParts = [NoIndex, NoIndex]

        case "mtllib":
            try .materials.load(textOf(nameOf(line, offset)))

        default:
            break
        }
    }

    private mtd const checkCount(count: u64, kind: string) fail
    {
        let limit = Math.min(.options.maxVertices, NoIndex)
        if count >= limit
        {
            fail limitError("OBJ source exceeds the limit of % %", limit, kind)
        }
    }

    // Reads a position, and the color some exporters write after it.
    private mtd readPosition(line: string, offset, lineNumber: u64) fail
    {
        try .checkCount(.positions.count, "vertices")
        const Fields: [?] string = ["vertex X", "vertex Y", "vertex Z"]
        var values: [7] f32
        var count = 0_u64
        var token = nextToken(line, offset)
        while token.value.count > 0 and count < values.count
        {
            let number = parseNumber(token.value)
            if not number.valid
            {
                if count < 3
                {
                    fail invalidError("OBJ line % has an invalid % value \"%\"", lineNumber, Fields[count], token.value)
                }

                break
            }

            values[count] = number.value
            count         += 1
            token         = nextToken(line, token.next)
        }

        if count < 3
        {
            fail invalidError("OBJ line % is missing %", lineNumber, Fields[count])
        }

        // A single value after the position is the weight of a curve control point.
        .positions.add({values[0], values[1], values[2]})
        if count >= 6
        {
            while .colors.count + 1 < .positions.count
            {
                .colors.add(NoColor)
            }

            for value in values[3 until count]
            {
                .maxColor = Math.max(.maxColor, value)
            }

            .colors.add({values[3], values[4], values[5], count == 7 ? values[6] : OpaqueAlpha})
        }
    }

    // Raw color of a position that has none, and raw alpha of a color without alpha.
    private const NoColor     = Vector4{-1, -1, -1, -1}
    private const OpaqueAlpha = -1_f32

    // Converts the vertex colors to linear light. The format does not name their color space; the
    // scanning and sculpting tools that write them store the sRGB values they display.
    private mtd finishColors() fail
    {
        if .colors.isEmpty()
        {
            return
        }

        while .colors.count < .positions.count
        {
            .colors.add(NoColor)
        }

        let scale = .maxColor > MaxUnitColor ? 1_f32 / 255 : 1_f32
        for ref color, index in .colors
        {
            if color.x < 0 and deref color == NoColor
            {
                deref color = {1, 1, 1, 1}
            }
            else
            {
                let alpha = color.w == OpaqueAlpha ? 1_f32 : Math.clamp(color.w * scale, 0, 1)
                deref color = {Shading.decodeSrgb(Math.clamp(color.x * scale, 0, 1)),
                               Shading.decodeSrgb(Math.clamp(color.y * scale, 0, 1)),
                               Shading.decodeSrgb(Math.clamp(color.z * scale, 0, 1)),
                               alpha}
            }

            if index % 65536 == 65535
            {
                try checkImportCancellation("OBJ")
            }
        }
    }

    private mtd readPoints(line: string, offset, lineNumber: u64) fail
    {
        var token = nextToken(line, offset)
        while token.value.count > 0
        {
            let position = (try .parseCorner(token.value, lineNumber)).position
            try .addMark(.Points, [position])
            token = nextToken(line, token.next)
        }
    }

    // Reads a polyline as segments. One vertex alone draws nothing.
    private mtd readLines(line: string, offset, lineNumber: u64) fail
    {
        var previous = NoIndex
        var token    = nextToken(line, offset)
        while token.value.count > 0
        {
            let position = (try .parseCorner(token.value, lineNumber)).position
            if previous != NoIndex
            {
                try .addMark(.Lines, [previous, position])
            }

            previous = position
            token    = nextToken(line, token.next)
        }
    }

    // Adds a point or a segment to the part of the current mesh and material.
    private mtd addMark(kind: MarkKind, vertices: [..] const u32) fail
    {
        .markIndices += vertices.count
        if .markIndices > .options.maxIndices
        {
            fail limitError("OBJ scene exceeds the limit of % point and line indices", .options.maxIndices)
        }

        let part  = .currentPart(false)
        let key   = (cast(u64, part) << 1) | cast(u64, kind)
        let found = .partMarks.tryFind(key)
        if found
        {
            .marks[found.value].vertices.add(vertices)
            return
        }

        .partMarks.add(key, cast(u32, .marks.count))
        .marks.add({part: part, kind: kind})
        .marks.backPtr().vertices.add(vertices)
    }

    // Reads a face. One with fewer than three corners draws nothing and is dropped.
    private mtd readFace(line: string, offset, lineNumber: u64) fail
    {
        let first        = .corners.count
        var hasTexCoords = false
        var hasNormals   = false
        var needsNormals = false
        var token        = nextToken(line, offset)
        while token.value.count > 0
        {
            if .corners.count - first >= MaxFaceCorners
            {
                fail limitError("OBJ line % exceeds the limit of % face corners", lineNumber, MaxFaceCorners)
            }

            let corner = try .parseCorner(token.value, lineNumber)
            .corners.add(corner)
            hasTexCoords = hasTexCoords or corner.texCoord != NoIndex
            hasNormals   = hasNormals or corner.normal != NoIndex
            needsNormals = needsNormals or corner.normal == NoIndex
            token        = nextToken(line, token.next)
        }

        let count = .corners.count - first
        if count < 3
        {
            .corners.count = first
            return
        }

        .triangleIndices += (count - 2) * 3
        if .triangleIndices > .options.maxIndices or .corners.count >= NoIndex
        {
            fail limitError("OBJ scene exceeds the limit of % triangle indices", Math.min(.options.maxIndices, NoIndex))
        }

        let index = .currentPart(hasTexCoords)
        let part  = ref .parts[index]
        part.hasNormals = part.hasNormals or hasNormals or .smoothing != 0
        .needsSmoothing = .needsSmoothing or (needsNormals and .smoothing != 0)
        .faces.add({cast(u32, first), cast(u32, count), index, .smoothing})
    }

    // Reads `v`, `v/vt`, `v//vn` or `v/vt/vn`. An index left out or null after the first one is an
    // absent value; a negative one counts back from the last value read.
    private mtd const parseCorner(token: string, lineNumber: u64)->Corner fail
    {
        var fields: [3] s64
        var field  = 0
        var offset = 0_u64
        while true
        {
            let number = parseIndex(token, offset)
            fields[field] = number.value
            offset        = number.next
            if offset == token.count
            {
                break
            }

            if token[offset] != '/' or field == 2
            {
                fail invalidError("OBJ line % has an invalid face corner \"%\"", lineNumber, token)
            }

            field  += 1
            offset += 1
        }

        if fields[0] == 0
        {
            fail invalidError("OBJ line % has a face corner \"%\" without a vertex index", lineNumber, token)
        }

        let position = try resolveIndex(fields[0], .positions.count, lineNumber, "vertex")
        let texCoord = try resolveIndex(fields[1], .texCoords.count, lineNumber, "texture")
        let normal   = try resolveIndex(fields[2], .normals.count, lineNumber, "normal")
        let isUsable = normal != NoIndex and not .normals[normal].isZero()
        return {position, texCoord, isUsable ? normal : NoIndex}
    }

    // Returns the part of the next face, point or line, and creates its mesh when it is the first there.
    private mtd currentPart(hasTexCoords: bool)->u32
    {
        let slot = hasTexCoords ? 1 : 0
        if .currentParts[slot] != NoIndex
        {
            return .currentParts[slot]
        }

        if .mesh == NoIndex
        {
            let found = .meshIndices.tryFind(.meshName)
            if found
            {
                .mesh = found.value
            }
            else
            {
                .mesh = cast(u32, .meshNames.count)
                .meshNames.add(.meshName)
                .meshIndices.add(.meshName, .mesh)
            }
        }

        if not .isMerged and
           (.meshNames.count > Math.min(MaxMeshes, Math.max(.options.maxNodes, 1)) or .parts.count >= MaxPrimitives)
        {
            .mergeMeshes()
        }

        // Primitives with and without texture coordinates stay apart until the maps are known.
        let key   = (cast(u64, .mesh) << 33) | (cast(u64, .material) << 1) | cast(u64, slot)
        let found = .partIndices.tryFind(key)
        var index: u32
        if found
        {
            index = found.value
        }
        else
        {
            index = cast(u32, .parts.count)
            .parts.add({mesh: .mesh, material: .material, hasTexCoords: hasTexCoords})
            .partIndices.add(key, index)
        }

        .currentParts[slot] = index
        return index
    }

    private mtd mergeMeshes()
    {
        .isMerged = true
        .mesh     = 0
        .meshNames.clear()
        .meshNames.add("")
        .meshIndices.clear()
        .partIndices.clear()
        for ref part in .parts
        {
            part.mesh = 0
        }
    }

    // Makes the next faces belong to the mesh `name`; a name read before goes on with the
    // mesh it had.
    private mtd nameMesh(name: String)
    {
        .meshName     = name
        .mesh         = NoIndex
        .currentParts = [NoIndex, NoIndex]
    }

    // Gives the parts their published materials, then joins those of one mesh with one material.
    mtd publishMaterials(scene: *Scene)
    {
        var textured:   Array!{bool}
        var untextured: Array!{bool}
        textured.resize(.materials.count())
        untextured.resize(.materials.count())
        for part in .parts where part.material != NoMaterial
        {
            if part.hasTexCoords
            {
                textured[part.material] = true
            }
            else
            {
                untextured[part.material] = true
            }
        }

        let published = .materials.publish(scene, textured.toSlice(), untextured.toSlice())
        var joined:  Array!{Part}
        var indices: HashTable!{u64, u32}
        var remap:   Array!{u32}
        for ref part in .parts
        {
            if part.hasTexCoords and part.material != NoMaterial
            {
                part.material = published[part.material]
            }

            let key   = (cast(u64, part.mesh) << 32) | part.material
            let found = indices.tryFind(key)
            if found
            {
                let target = ref joined[found.value]
                target.hasTexCoords = target.hasTexCoords or part.hasTexCoords
                target.hasNormals   = target.hasNormals or part.hasNormals
                remap.add(found.value)
            }
            else
            {
                let index = cast(u32, joined.count)
                indices.add(key, index)
                remap.add(index)
                joined.add(deref part)
            }
        }

        for ref face in .faces
        {
            face.part = remap[face.part]
        }

        for ref marks in .marks
        {
            marks.part = remap[marks.part]
        }

        .parts = #move joined
    }
}

// Reads a coordinate that an undefined number leaves at zero, as scanners write some.
private func readCoordinate(line: string, offset: *u64, lineNumber: u64, field: string, isOptional: bool)->f32 fail
{
    let token = nextToken(line, deref offset)
    deref offset = token.next
    if token.value.count == 0
    {
        if isOptional
        {
            return 0
        }

        fail invalidError("OBJ line % is missing %", lineNumber, field)
    }

    let number = parseNumber(token.value)
    if not number.valid and not isUndefinedNumber(token.value)
    {
        fail invalidError("OBJ line % has an invalid % value \"%\"", lineNumber, field, token.value)
    }

    return number.value
}

// Reads the signed decimal digits at `start`. The value is zero and `next` is `start` without any.
private func parseIndex(token: string, start: u64)->struct {value: s64, next: u64}
{
    const Limit = 1_s64 << 48
    let isNegative = start < token.count and token[start] == '-'
    let digits     = isNegative ? start + 1 : start
    var offset     = digits
    var value      = 0_s64
    while offset < token.count and Latin1.isDigit(token[offset])
    {
        value  = Math.min(value * 10 + cast(s64, token[offset] - '0'), Limit)
        offset += 1
    }

    if offset == digits
    {
        return {0, start}
    }

    return {isNegative ? -value : value, offset}
}

// Returns the zero-based index of a value already read, or `NoIndex` for zero.
private func resolveIndex(index: s64, count, lineNumber: u64, kind: string)->u32 fail
{
    if index == 0
    {
        return NoIndex
    }

    let resolved = index > 0 ? index - 1 : cast(s64, count) + index
    if resolved < 0 or cast(u64, resolved) >= count
    {
        fail invalidError("OBJ line % has a % index outside the % values already read", lineNumber, kind, count)
    }

    return cast(u32, resolved)
}

// Returns the number of a smoothing group, or zero for `off` and what is not a number.
private func smoothingGroup(token: string)->u32
{
    let group = parseIndex(token, 0)
    if group.next != token.count or group.value <= 0
    {
        return token == "on" ? 1 : 0
    }

    return cast(u32, Math.min(group.value, Swag.U32.Max))
}
