#global namespace Stl

using Core, Core.Math

private const HeaderBytes       = 80_u64
private const FacetBytes        = 50_u64
private const CancellationFacet = 65536_u64

private func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

private func limitError(format: string, values: ...)->Errors.OverflowError
    => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}

private func readFloat32(bytes: [..] const u8, offset: u64)->f32
    => cast #bit(f32, Math.make32(bytes[offset + 3], bytes[offset + 2], bytes[offset + 1], bytes[offset]))

// Collects unshared triangles: STL stores three vertices per facet and no index.
private struct Builder
{
    primitive: Primitive
    options:   ImportOptions
}

private impl Builder
{
    // Adds one facet. A facet normal that is missing, not finite or not unit-length enough to
    // trust is replaced by the one the winding gives.
    mtd addFacet(normal, a, b, c: Vector3) fail
    {
        if .primitive.positions.count + 3 > .options.maxVertices or .primitive.positions.count + 3 > Swag.U32.Max
        {
            fail limitError("STL scene exceeds the limit of % output vertices", Math.min(.options.maxVertices, Swag.U32.Max))
        }

        if .primitive.indices.count + 3 > .options.maxIndices
        {
            fail limitError("STL scene exceeds the limit of % triangle indices", .options.maxIndices)
        }

        for point in [a, b, c]
        {
            if not Math.isFinite(point.x) or not Math.isFinite(point.y) or not Math.isFinite(point.z)
            {
                fail invalidError("STL facet % has a vertex that is not finite", .primitive.positions.count / 3)
            }
        }

        var facetNormal = normal
        if not Math.isFinite(normal.x) or
           not Math.isFinite(normal.y) or
           not Math.isFinite(normal.z) or
           normal.lengthSquared() < 1e-12
        {
            facetNormal = (b - a).cross(c - a)
        }

        facetNormal = facetNormal.normalizedOrZero()
        let first = cast(u32, .primitive.positions.count)
        .primitive.positions.add(a)
        .primitive.positions.add(b)
        .primitive.positions.add(c)
        for 3
        {
            .primitive.normals.add(facetNormal)
        }

        .primitive.indices.add(first)
        .primitive.indices.add(first + 1)
        .primitive.indices.add(first + 2)
    }
}

private func finish(builder: *Builder)->Scene fail
{
    if builder.primitive.indices.isEmpty()
    {
        fail invalidError("STL document contains no facets")
    }

    if builder.options.maxNodes == 0
    {
        fail limitError("STL scene exceeds the limit of % nodes", builder.options.maxNodes)
    }

    var result: Scene
    var mesh:   Mesh
    mesh.primitives.add(#move builder.primitive)
    result.meshes.add(#move mesh)
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return #move result
}

private func parseBinary(bytes: [..] const u8, options: ImportOptions)->Scene fail
{
    let count = cast(u64, Math.make32(bytes[83], bytes[82], bytes[81], bytes[80]))
    var builder: Builder
    builder.options = options
    var offset = HeaderBytes + 4
    for index in count
    {
        let at = offset
        try builder.addFacet({readFloat32(bytes, at), readFloat32(bytes, at + 4), readFloat32(bytes, at + 8)},
                             {readFloat32(bytes, at + 12), readFloat32(bytes, at + 16), readFloat32(bytes, at + 20)},
                             {readFloat32(bytes, at + 24), readFloat32(bytes, at + 28), readFloat32(bytes, at + 32)},
                             {readFloat32(bytes, at + 36), readFloat32(bytes, at + 40), readFloat32(bytes, at + 44)})
        offset += FacetBytes
        if index % CancellationFacet == CancellationFacet - 1
        {
            try checkImportCancellation("STL")
        }
    }

    return try finish(ref builder)
}

private func parseFloat(token: string, lineNumber: u64)->f32 fail
{
    let parsed = catch StrConv.parseF32Invariant(token) as e
    {
        fail invalidError("STL line % has an invalid number \"%\": %", lineNumber, token, Errors.message(e))
    }

    if parsed.eat != token.count or parsed.ovf or not Math.isFinite(parsed.value)
    {
        fail invalidError("STL line % has an invalid number \"%\"", lineNumber, token)
    }

    return parsed.value
}

private func readVector(line: string, cursor: u64, lineNumber: u64)->Vector3 fail
{
    var offset = cursor
    var values: [3] f32
    for slot in 3
    {
        let token = Obj.nextToken(line, offset)
        if token.value.count == 0
        {
            fail invalidError("STL line % is missing a coordinate", lineNumber)
        }

        values[slot] = try parseFloat(token.value, lineNumber)
        offset       = token.next
    }

    return {values[0], values[1], values[2]}
}

private func parseText(bytes: [..] const u8, options: ImportOptions)->Scene fail
{
    var builder: Builder
    builder.options = options
    var normal:  Vector3
    var corners: [3] Vector3
    var cornerCount = 0_u32
    var inFacet     = false
    var offset      = 0_u64
    var lineNumber  = 1_u64
    while offset < bytes.count
    {
        var end = offset
        while end < bytes.count and bytes[end] != '\n'
        {
            end += 1
        }

        let line = cast(string, bytes[offset until end])
        let word = Obj.nextToken(line, 0)
        switch word.value
        {
        case "facet":
            let keyword = Obj.nextToken(line, word.next)
            normal      = keyword.value == "normal" ? try readVector(line, keyword.next, lineNumber) : {}
            cornerCount = 0
            inFacet     = true

        case "vertex":
            if not inFacet or cornerCount >= 3
            {
                fail invalidError("STL line % has a vertex outside a triangular facet", lineNumber)
            }

            corners[cornerCount] = try readVector(line, word.next, lineNumber)
            cornerCount += 1

        case "endfacet":
            if not inFacet or cornerCount != 3
            {
                fail invalidError("STL line % ends a facet that does not have three vertices", lineNumber)
            }

            try builder.addFacet(normal, corners[0], corners[1], corners[2])
            inFacet = false
        }

        offset     = end + 1
        lineNumber += 1
        if lineNumber % CancellationFacet == 0
        {
            try checkImportCancellation("STL")
        }
    }

    if inFacet
    {
        fail invalidError("STL document ends inside a facet")
    }

    return try finish(ref builder)
}

private func parse(bytes: [..] const u8, options: ImportOptions)->Scene fail
{
    if bytes.count > options.maxInputBytes
    {
        fail limitError("STL input exceeds the limit of % bytes", options.maxInputBytes)
    }

    // A binary file declares its facet count, and its size agrees; some binary headers begin with
    // `solid`, so the size decides before the text signature does.
    if bytes.count >= HeaderBytes + 4
    {
        let count = cast(u64, Math.make32(bytes[83], bytes[82], bytes[81], bytes[80]))
        if bytes.count == HeaderBytes + 4 + count * FacetBytes
        {
            return try parseBinary(bytes, options)
        }
    }

    var first = 0_u64
    while first < bytes.count and (bytes[first] == ' ' or bytes[first] == '\t' or bytes[first] == '\r' or bytes[first] == '\n')
    {
        first += 1
    }

    if first + 5 > bytes.count or cast(string, bytes[first until first + 5]) != "solid"
    {
        fail invalidError("STL file is neither a binary STL of the declared size nor a text STL")
    }

    return try parseText(bytes, options)
}

// Imports binary and ASCII STL triangle meshes.
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"STL - Stereolithography", ".stl"}

    // Binary STL has no signature and ASCII STL shares its `solid` word with binary headers; the
    // registry selects it by extension.
    mtd impl matches(_: [..] const u8)->bool => false

    mtd impl load(bytes: [..] const u8, _: maybe string, options: ImportOptions)->Scene fail
        => try parse(bytes, options)
}
