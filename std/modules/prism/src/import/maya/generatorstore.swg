#global #[Swag.StrictSafety]
#global namespace Maya

using Core, Core.Math, Core.Errors

enum GeneratorKind
{
    None
    Cube
    Plane
    Cylinder
    Sphere
}

func generatorKind(name: string)->GeneratorKind
{
    switch name
    {
    case "polyCube", "PCUB":     return .Cube
    case "polyPlane":            return .Plane
    case "polyCylinder", "PCYL": return .Cylinder
    case "polySphere":           return .Sphere     // Its binary type is not established.
    default: return .None
    }
}

struct GeneratorStore
{
    items: Array!{Generator}

    private
    {
        names: HashTable!{string, u32}
        missingCylinderCaps, missingCylinderUvs: bool
        missingSphereUvs, unnumbered:            bool
        unboundTweaks:                           bool
        generatedVertices, generatedIndices:     u64
    }
}

impl GeneratorStore
{
    mtd addNode(kind: GeneratorKind, name: string)->u32 fail
        where .names keeps name
        where ends .items
    {
        if name.count == 0 or .names.contains(name)
        {
            fail invalidError("Maya polygon generator has an empty or duplicate name '%'", name)
        }

        if .items.count >= Missing
        {
            fail limitError("Maya exceeds the limit of % polygon generators", Missing)
        }

        let index  = cast(u32, .items.count)
        var source = Generator{kind: kind}
        if kind == .Cylinder
        {
            source.columns = 20
        }
        else if kind == .Sphere
        {
            source.columns = 20
            source.rows    = 20
        }

        .items.add(source)
        discard .names.add(name, index)
        return index
    }

    mtd const find(name: string)->u32
        => .names.getOrDefault(name.count != 0 and name[0] == ':' ? name[1 until] : name, Missing)

    mtd fill(index: u32, shape: *Shape, meters: f32, options: ImportOptions) fail
        where ends shape.edges
        where ends shape.groups
        where ends shape.faces
        where ends shape.moreUv
        where ends shape.normals
        where ends shape.positions
        where ends shape.uv
    {
        let source = ref .items[index]
        if source.kind == .Cylinder and not source.hasFlatCaps()
        {
            .missingCylinderCaps = true
            return
        }

        if source.kind == .Cylinder and source.uvMode != 0 and not source.hasCylinderUvs()
        {
            .missingCylinderUvs = true
        }

        if source.kind == .Sphere and source.uvMode != 0
        {
            .missingSphereUvs = true
        }

        // Face groups name faces by a numbering that only some generators are known to follow.
        if not source.hasKnownNumbering() and not shape.groups.isEmpty()
        {
            shape.groups.clear()
            .unnumbered = true
        }

        let geometry = try source.fill(shape, meters, options.maxVertices - .generatedVertices, options.maxIndices - .generatedIndices)
        .generatedVertices += geometry.vertices
        .generatedIndices  += geometry.indices
    }

    mtd const publish(scene: *Scene)
        where ends scene.ignoredExtensions
    {
        if .missingCylinderCaps
        {
            scene.noteIgnored("Maya polygon cylinder cap topology")
        }

        if .missingCylinderUvs
        {
            scene.noteIgnored("Maya polygon cylinder UV mode")
        }

        if .unboundTweaks
        {
            scene.noteIgnored("Maya vertex tweaks of a generated mesh that needs baking")
        }

        if .missingSphereUvs
        {
            scene.noteIgnored("Maya polygon sphere UVs")
        }

        if .unnumbered
        {
            scene.noteIgnored("Maya face materials of a generated mesh with unverified face numbering")
        }
    }
}

struct Generator
{
    kind: GeneratorKind

    private
    {
        width, height, depth, radius: f32     = -1
        columns, rows, layers:        u32     = 1
        capSegments:                  u32
        roundCap:                     bool
        axis:                         Vector3 = Vector3.UnitY
        uvMode:                       s64     = -1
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
        => (.kind == .Cube and .columns == 1 and .rows == 1 and .layers == 1) or
           (.kind == .Cylinder and .hasKnownNumbering() and .axis == Vector3.UnitY)

    // Whether vertex and face indices follow Maya's, so that data by component can bind to them.
    // The rings of multi-segment caps and the sphere are generated without that certainty.
    private mtd const hasKnownNumbering()->bool
        => .kind != .Sphere and (.kind != .Cylinder or (.hasFlatCaps() and .capSegments <= 1))

    private mtd const hasFlatCaps()->bool => .capSegments == 0 or not .roundCap

    private mtd const hasCylinderUvs()->bool => .uvMode == 3

    mtd read!{T}(name: string, reader: *T) fail
    {
        let attribute = name.count != 0 and name[0] == '.' ? name[1 until] : name
        switch attribute
        {
        case "w", "width":               .width = try length(reader)
        case "h", "height":              .height = try length(reader)
        case "d", "depth":               .depth = try length(reader)
        case "r", "radius":              .radius = try length(reader)
        case "sw", "subdivisionsWidth":  .columns = try segments(reader)
        case "sh", "subdivisionsHeight": .rows = try segments(reader)
        case "sd", "subdivisionsDepth":  .layers = try segments(reader)
        case "sa", "subdivisionsAxis":   .columns = try segments(reader, 3)
        case "sc", "subdivisionsCaps":   .capSegments = try segments(reader, 0)
        case "rcp", "roundCap":          .roundCap = try reader.boolean()
        case "ax", "axis":               .axis = try reader.vector3()
        case "cuv", "createUVs":         .uvMode = try reader.integer()
        default: try reader.skipArguments()
        }
    }

    private mtd const fill(shape: *Shape, meters: f32, vertexLimit, indexLimit: u64)->struct {vertices, indices: u64} fail
    {
        let columns   = cast(u64, .columns)
        let rows      = cast(u64, .rows)
        let layers    = cast(u64, .layers)
        if .kind == .Sphere and (columns < 3 or rows < 2)
        {
            fail InvalidFormatError{"Maya polygon sphere needs at least three axis and two height subdivisions"}
        }

        var quads     = .kind == .Cube ? 2 * (columns * rows + columns * layers + rows * layers) : columns * rows
        var triangles = 0_u64
        if .kind == .Cylinder and .capSegments != 0
        {
            quads     += 2 * columns * (.capSegments - 1)
            triangles = 2 * columns
        }
        else if .kind == .Sphere
        {
            quads     = columns * (rows - 2)
            triangles = 2 * columns
        }
        let vertices  = quads * 4 + triangles * 3
        let indices   = quads * 6 + triangles * 3
        if quads + triangles > 1_000_000 or vertices > vertexLimit or indices > indexLimit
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
        shape.moreUv.clear()
        shape.normals.clear()
        shape.faces.clear()

        const DefaultLengthMeters = 0.01_f32
        let defaultLength = DefaultLengthMeters / meters
        let halfWidth     = (.width > 0 ? .width : defaultLength) / 2
        let halfHeight    = (.height > 0 ? .height : defaultLength) / 2
        let halfDepth     = (.depth > 0 ? .depth : defaultLength) / 2
        let rotation      = Quaternion.fromToRotation(Vector3.UnitY, .axis).toMatrix4x4()
        if .kind == .Cylinder
        {
            let radius = .radius > 0 ? .radius : defaultLength
            let height = .height > 0 ? .height : 2 * defaultLength
            try fillCylinder(shape, .columns, .rows, .capSegments, radius, height, rotation, .hasCylinderUvs())
        }
        else if .kind == .Sphere
        {
            try fillSphere(shape, .columns, .rows, .radius > 0 ? .radius : defaultLength, rotation)
        }
        else if .kind == .Plane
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

        return {vertices, indices}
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

private func segments!{T}(reader: *T, minimum = 1)->u32 fail
{
    let count = try reader.integer()
    if count < minimum or count > 32767
    {
        fail invalidError("Maya polygon generator subdivisions must lie between % and 32767", minimum)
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
        where ends .shapes
    {
        if .generators.items.isEmpty()
        {
            return
        }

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
            if shape.intermediate or .geometry(.nodes[node].shape).faceCount != 0
            {
                continue
            }

            // Tessellation creates its own vertex order for the subdivided sides.
            let source = ref .generators.items[generator]
            if not shape.offsets.isEmpty() and not source.usesCanonicalVertices()
            {
                .generators.unboundTweaks = true
                continue
            }

            try .generators.fill(generator, shape, .meters, options)
        }
    }
}
