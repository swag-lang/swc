#global namespace Maya

using Core, Core.Math, Core.Errors

enum GeneratorKind
{
    None
    Cube
    Plane
}

func generatorKind(name: string)->GeneratorKind
{
    switch name
    {
    case "polyCube", "PCUB": return .Cube
    case "polyPlane":        return .Plane
    default: return .None
    }
}

struct GeneratorStore
{
    items:         Array!{Generator}
    private names: HashTable!{string, u32}
}

impl GeneratorStore
{
    mtd addNode(kind: GeneratorKind, name: string)->u32 fail
    {
        if name.count == 0 or .names.contains(name)
        {
            fail invalidError("Maya polygon generator has an empty or duplicate name '%'", name)
        }

        if .items.count >= Missing
        {
            fail limitError("Maya exceeds the limit of % polygon generators", Missing)
        }

        let index = cast(u32, .items.count)
        .items.add({kind: kind})
        discard .names.add(name, index)
        return index
    }

    mtd const find(name: string)->u32
        => .names.getOrDefault(name.count != 0 and name[0] == ':' ? name[1 until] : name, Missing)
}

struct Generator
{
    kind: GeneratorKind

    private
    {
        width, height, depth:  f32     = -1
        columns, rows, layers: u32     = 1
        axis:                  Vector3 = Vector3.UnitY
        uvMode:                s64     = -1
    }
}

private struct BoxSide
{
    vertices: [4] u32
    uvStart:  Vector2
    axes:     [2] u32
}

// The ordinary Maya cube cross starts on the front and runs over the top, back and bottom.
private const BoxSides = [BoxSide{[0, 1, 3, 2], {0.375, 0}, [0, 1]},
                          BoxSide{[2, 3, 5, 4], {0.375, 0.25}, [0, 2]},
                          BoxSide{[4, 5, 7, 6], {0.375, 0.5}, [0, 1]},
                          BoxSide{[6, 7, 1, 0], {0.375, 0.75}, [0, 2]},
                          BoxSide{[1, 7, 5, 3], {0.625, 0}, [2, 1]},
                          BoxSide{[6, 0, 2, 4], {0.125, 0}, [2, 1]}]

impl Generator
{
    mtd const usesCanonicalVertices()->bool
        => .kind == .Cube and .columns == 1 and .rows == 1 and .layers == 1

    mtd read!{T}(name: string, reader: *T) fail
    {
        let attribute = name.count != 0 and name[0] == '.' ? name[1 until] : name
        switch attribute
        {
        case "w", "width":               .width = try length(reader)
        case "h", "height":              .height = try length(reader)
        case "d", "depth":               .depth = try length(reader)
        case "sw", "subdivisionsWidth":  .columns = try segments(reader)
        case "sh", "subdivisionsHeight": .rows = try segments(reader)
        case "sd", "subdivisionsDepth":  .layers = try segments(reader)
        case "ax", "axis":               .axis = try reader.vector3()
        case "cuv", "createUVs":         .uvMode = try reader.integer()
        default: try reader.skipArguments()
        }
    }

    mtd const fill(shape: *Shape, meters: f32, vertexLimit, indexLimit: u64)->u64 fail
    {
        let columns = cast(u64, .columns)
        let rows    = cast(u64, .rows)
        let layers  = cast(u64, .layers)
        let faces   = .kind == .Cube ? 2 * (columns * rows + columns * layers + rows * layers)
                      : columns * rows
        if faces > 1_000_000 or faces * 4 > vertexLimit or faces * 6 > indexLimit
        {
            fail OverflowError{"Maya polygon generator exceeds the import geometry budget"}
        }

        if .axis.isZero()
        {
            fail InvalidFormatError{"Maya polygon generator axis must have a direction"}
        }

        shape.positions.clear()
        shape.edges.clear()
        shape.uv.clear()
        shape.faces.clear()

        const DefaultLengthMeters = 0.01_f32
        let defaultLength = DefaultLengthMeters / meters
        let halfWidth     = (.width > 0 ? .width : defaultLength) / 2
        let halfHeight    = (.height > 0 ? .height : defaultLength) / 2
        let halfDepth     = (.depth > 0 ? .depth : defaultLength) / 2
        let rotation      = Quaternion.fromToRotation(Vector3.UnitY, .axis).toMatrix4x4()
        if .kind == .Plane
        {
            let corners: [4] Vector3 = [{-halfWidth, 0, halfHeight}, {halfWidth, 0, halfHeight},
                                        {halfWidth, 0, -halfHeight}, {-halfWidth, 0, -halfHeight}]
            for corner, index in corners
            {
                discard shape.positions.add(cast(u32, index), rotation.transformPoint(corner))
            }

            try addGrid(shape, [0, 1, 2, 3], .columns, .rows, {}, 1, .uvMode != 0)
        }
        else
        {
            let corners: [8] Vector3 = [{-halfWidth, -halfHeight, halfDepth},
                                        {halfWidth, -halfHeight, halfDepth},
                                        {-halfWidth, halfHeight, halfDepth},
                                        {halfWidth, halfHeight, halfDepth},
                                        {-halfWidth, halfHeight, -halfDepth},
                                        {halfWidth, halfHeight, -halfDepth},
                                        {-halfWidth, -halfHeight, -halfDepth},
                                        {halfWidth, -halfHeight, -halfDepth}]
            for corner, index in corners
            {
                discard shape.positions.add(cast(u32, index), rotation.transformPoint(corner))
            }

            let segments = [.columns, .rows, .layers]
            for side in BoxSides
            {
                try addGrid(shape, side.vertices, segments[side.axes[0]], segments[side.axes[1]], side.uvStart, 0.25, .uvMode != 0)
            }
        }

        return faces
    }
}

private func length!{T}(reader: *T)->f32 fail
{
    let value = try reader.number()
    if value <= 0
    {
        fail InvalidFormatError{"Maya polygon generator dimensions must be positive"}
    }

    return value
}

private func segments!{T}(reader: *T)->u32 fail
{
    let count = try reader.integer()
    if count < 1 or count > 32767
    {
        fail InvalidFormatError{"Maya polygon generator subdivisions must lie between 1 and 32767"}
    }

    return cast(u32, count)
}

private func addGrid(shape: *Shape, corners: [4] u32, columns, rows: u32, uvStart: Vector2, uvSize: f32, hasUv: bool) fail
{
    if columns == 1 and rows == 1
    {
        addQuad(shape, corners, uvStart, {uvSize, uvSize}, hasUv)
        return
    }

    let first  = cast(u32, shape.positions.count)
    let width  = columns + 1
    let origin = shape.positions[corners[0]]
    let right  = (shape.positions[corners[1]] - origin) / cast(f32, columns)
    let up     = (shape.positions[corners[3]] - origin) / cast(f32, rows)
    let uv     = Vector2{uvSize / cast(f32, columns), uvSize / cast(f32, rows)}
    for row in rows + 1
    {
        if row % 128 == 0
        {
            try checkImportCancellation("Maya polygon generator")
        }

        for column in width
        {
            let point = origin + right * cast(f32, column) + up * cast(f32, row)
            discard shape.positions.add(first + row * width + column, point)
        }
    }

    for row in rows
    {
        if row % 128 == 0
        {
            try checkImportCancellation("Maya polygon generator")
        }

        for column in columns
        {
            let start  = first + row * width + column
            let offset = Vector2{cast(f32, column) * uv.x, cast(f32, row) * uv.y}
            addQuad(shape, [start, start + 1, start + width + 1, start + width], uvStart + offset, uv, hasUv)
        }
    }
}

private func addQuad(shape: *Shape, vertices: [4] u32, start, extent: Vector2, hasUv: bool)
{
    var face:    Face
    let offsets: [4] Vector2 = [{}, {extent.x, 0}, extent, {0, extent.y}]
    for vertex, index in vertices
    {
        let edge = cast(u32, shape.edges.count)
        discard shape.edges.add(edge, {vertex, vertices[(index + 1) % 4], false})
        face.edges.add(cast(s32, edge))
        if hasUv
        {
            let point   = start + offsets[index]
            let uvIndex = cast(u32, shape.uv.count)
            discard shape.uv.add(uvIndex, {point.x, 1 - point.y})
            face.uv.add(uvIndex)
        }
    }

    discard shape.faces.add(shape.faceCount, #move face)
    shape.faceCount += 1
}

impl Document
{
    mtd generate(options: ImportOptions) fail
    {
        if .generators.items.isEmpty()
        {
            return
        }

        var vertices = options.maxVertices
        var indices  = options.maxIndices
        for ref connection in .materialGraph.connections
        {
            if (connection.source.attribute != "out" and connection.source.attribute != "output") or
               (connection.destination.attribute != "i" and connection.destination.attribute != "inMesh")
            {
                continue
            }

            let generator = .generators.find(connection.source.node)
            let node      = .findNode(connection.destination.node)
            if generator == Missing or node == Missing or .nodes[node].shape == Missing
            {
                continue
            }

            let shape = ref .shapes[.nodes[node].shape]
            if shape.intermediate or shape.faceCount != 0
            {
                continue
            }

            // Tessellation creates its own vertex order for the subdivided sides.
            let source = ref .generators.items[generator]
            if not shape.offsets.isEmpty() and not source.usesCanonicalVertices()
            {
                continue
            }

            let faces = try source.fill(shape, .meters, vertices, indices)
            vertices -= faces * 4
            indices  -= faces * 6
        }
    }
}
