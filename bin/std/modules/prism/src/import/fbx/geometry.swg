#global namespace Fbx

using Core, Core.Math

private const MaxTexCoordSets = 8_u32

// Vertices of one control point compared before a corner gets a vertex of its own.
private const MaxSharingProbes = 32_u32

enum Mapping
{
    None     // The layer is absent or mapped in a way that is not read.
    Corner
    Point
    Polygon
    Whole
}

// One attribute of a geometry: normals, tangents, colors, coordinates or materials.
struct Attribute
{
    name:    string = ""
    mapping: Mapping
    indexed: bool
    width:   u32     // Numbers per value.
    values:  Array!{f64}
    indices: Array!{s64}     // Value read for each mapped element, when `indexed`.
}

struct Polygon
{
    first: u32     // First corner in the index array.
    count: u32
}

// The attributes of a corner, which decide whether two corners share a vertex.
private struct Corner
{
    normal:    Vector3
    tangent:   Vector4
    color:     Vector4
    texCoords: [MaxTexCoordSets] Vector2
}

// The geometry of one `Mesh` object, decoded and checked.
#[Swag.NoCopy]
struct GeometrySource
{
    object:    u32
    points:    Array!{Vector3}
    corners:   Array!{u32}     // Control point of each corner.
    polygons:  Array!{Polygon}
    normals:   Attribute
    tangents:  Attribute     // Read only for a material that needs them, with `binormals`.
    binormals: Attribute
    colors:    Attribute
    materials: Attribute
    texCoords: Array!{Attribute}
}

// A primitive being built, and the control point each of its vertices came from.
struct MeshPart
{
    primitive: Primitive
    origins:   Array!{u32}
}

// What the meshes of a scene may still hold.
struct MeshBudget
{
    vertices: u64
    indices:  u64
    offsets:  u64     // Morph target offsets.
}

private impl Attribute
{
    // Reads the layer element `layer`, whose values are in child `valueName`.
    func read(document: *const Document, layer: u32, valueName, indexName: string, width: u32, limit: u64)->Attribute fail
    {
        var result = Attribute{name: document.text(document.child(layer, "Name")), width: width}
        if layer == Missing
        {
            return result
        }

        let mapping = document.text(document.child(layer, "MappingInformationType"))
        switch mapping
        {
        case "ByPolygonVertex":       result.mapping = .Corner
        case "ByVertice", "ByVertex": result.mapping = .Point
        case "ByPolygon":             result.mapping = .Polygon
        case "AllSame":               result.mapping = .Whole
        default:                      return result
        }

        let reference = document.text(document.child(layer, "ReferenceInformationType"))
        result.values  = try document.reals(document.child(layer, valueName), limit * width)
        result.indices = try document.integers(document.child(layer, indexName), limit)

        // Some exporters announce indices and write the values directly.
        result.indexed = reference != "Direct" and not result.indices.isEmpty()
        if result.values.isEmpty()
        {
            result.mapping = .None
        }

        return result
    }
}

private impl Attribute
{
    mtd const isPresent()->bool => .mapping != .None

    // Returns where the value of a corner starts in `values`, or `Missing` when the file marks the
    // corner as unmapped with a negative index.
    mtd const locate(corner, point, polygon: u32)->u32 fail
    {
        var element: s64
        switch #complete .mapping
        {
        case .Corner:       element = corner
        case .Point:        element = point
        case .Polygon:      element = polygon
        case .None, .Whole: element = 0
        }

        if .indexed
        {
            if cast #bit (u64, element) >= .indices.count
            {
                fail invalidError("FBX layer \"%\" has % indices, too few for the mesh", .name, .indices.count)
            }

            element = .indices[cast(u64, element)]
            if element < 0
            {
                return Missing
            }
        }

        if cast #bit (u64, element) >= .values.count / .width
        {
            fail invalidError("FBX layer \"%\" refers to value % of %", .name, element, .values.count / .width)
        }

        return cast(u32, element) * .width
    }

    mtd const at(offset, component: u32)->f32
    {
        let value = cast(f32, .values[offset + component])
        return Math.isFinite(value) ? value : 0
    }
}

impl GeometrySource
{
    // Decodes the mesh `object`. Two-corner polygons, which are loose edges, are left out.
    func read(graph: *const ObjectGraph, object: u32, options: ImportOptions)->GeometrySource fail
    {
        let document = graph.document
        var result: #returntype
        result.object = object

        try result.readPoints(graph, "Vertices", options)
        try result.readPolygons(graph, "PolygonVertexIndex", options)

        let cornerLimit = maxCorners(options)
        let element     = graph.objects[object].element
        let normals     = document.child(element, "LayerElementNormal")
        let colors      = document.child(element, "LayerElementColor")
        let materials   = document.child(element, "LayerElementMaterial")
        result.normals   = try Attribute.read(document, normals, "Normals", "NormalsIndex", 3, cornerLimit)
        result.colors    = try Attribute.read(document, colors, "Colors", "ColorIndex", 4, cornerLimit)
        result.materials = try Attribute.read(document, materials, "Materials", "", 1, cornerLimit)

        var set = document.child(element, "LayerElementUV")
        while set != Missing and result.texCoords.count < MaxTexCoordSets
        {
            var attribute = try Attribute.read(document, set, "UV", "UVIndex", 2, cornerLimit)
            if attribute.isPresent()
            {
                result.texCoords.add(#move attribute)
            }

            set = document.nextNamed(set)
        }

        if not result.normals.isPresent()
        {
            try smoothNormals(document, ref result, element)
        }

        return result
    }

    // Reads the control points in member `member` of the object.
    mtd readPoints(graph: *const ObjectGraph, member: string, options: ImportOptions) fail
    {
        let coordinates = try graph.document.reals(graph.member(.object, member), options.maxVertices * 3)
        if coordinates.count % 3
        {
            fail invalidError("FBX geometry % has % coordinates, not a multiple of 3", graph.idOf(.object), coordinates.count)
        }

        .points.reserve(coordinates.count / 3)
        for index in coordinates.count / 3
        {
            let point = Vector3{cast(f32, coordinates[index * 3]),
                                cast(f32, coordinates[index * 3 + 1]),
                                cast(f32, coordinates[index * 3 + 2])}
            if not point.isFinite()
            {
                fail invalidError("FBX geometry % has a vertex that is not finite", graph.idOf(.object))
            }

            .points.add(point)
        }
    }

    // Reads the runs of control points in member `member`: the polygons of a mesh, or its polylines.
    mtd readPolygons(graph: *const ObjectGraph, member: string, options: ImportOptions, isLines = false) fail
    {
        // The last corner of a polygon or a line is stored as the bitwise complement of its index.
        let stored = try graph.document.integers(graph.member(.object, member), maxCorners(options))
        var first  = 0_u32
        .corners.reserve(stored.count)
        for value, index in stored
        {
            let point = value < 0 ? ~value : value
            if cast #bit (u64, point) >= .points.count
            {
                fail invalidError("FBX geometry % refers to vertex % of %", graph.idOf(.object), point, .points.count)
            }

            .corners.add(cast(u32, point))
            if value < 0
            {
                .polygons.add({first, cast(u32, index) + 1 - first})
                first = cast(u32, index) + 1
            }
        }

        if first != stored.count and isLines
        {
            // Nothing forbids a last line without its mark.
            .polygons.add({first, cast(u32, stored.count) - first})
        }
        else if first != stored.count
        {
            fail invalidError("FBX geometry % ends inside a polygon", graph.idOf(.object))
        }
    }

    private func maxCorners(options: ImportOptions)->u64 => Math.min(options.maxIndices, cast(u64, Swag.U32.Max / 4))

    // Reads the tangents the file stores along its first coordinate set, when the direction of the
    // binormals tells the orientation of the mapping. Without both, Prism computes them.
    mtd readTangents(document: *const Document, element: u32) fail
    {
        let limit     = .corners.count
        let tangents  = document.child(element, "LayerElementTangent")
        let binormals = document.child(element, "LayerElementBinormal")
        if not .normals.isPresent() or tangents == Missing or binormals == Missing
        {
            return
        }

        .tangents  = try Attribute.read(document, tangents, "Tangents", "TangentsIndex", 3, limit)
        .binormals = try Attribute.read(document, binormals, "Binormals", "BinormalsIndex", 3, limit)
        if not .tangents.isPresent() or not .binormals.isPresent()
        {
            .tangents.mapping = .None
        }
    }

    // Returns the slot of the material of polygon `index`, for a model with `slotCount` materials.
    // A polygon outside those slots gives `slotCount`.
    private mtd const slotOf(index: u32, slotCount: u32)->u32 fail
    {
        if not .materials.isPresent()
        {
            return 0
        }

        let first  = .polygons[index].first
        let offset = try .materials.locate(first, .corners[first], index)
        let value  = offset == Missing ? -1_f64 : .materials.values[offset]
        return value >= 0 and value < slotCount ? cast(u32, value) : slotCount
    }

    // Returns, for each of `slotCount` materials, whether a polygon shows it.
    mtd const usedSlots(slotCount: u32)->Array!{bool} fail
    {
        var result: #returntype
        result.resize(cast(u64, slotCount) + 1)
        for index in cast(u32, .polygons.count)
        {
            result[try .slotOf(index, slotCount)] = true
        }

        return result
    }

    // Returns the index of the coordinate set called `name`, the first one when there is none.
    mtd const texCoordSet(name: string)->u32
    {
        for attribute, index in .texCoords where attribute.name == name
        {
            return cast(u32, index)
        }

        return 0
    }

    // Splits the mesh into one part per material slot, for a model with `slotCount` materials.
    // Polygons outside those slots share the part of slot `slotCount`. `slots` receives the slot
    // of each part.
    mtd const build(slotCount: u32, slots: *Array!{u32}, budget: *MeshBudget)->Array!{MeshPart} fail
    {
        // Group the polygons by slot, in file order, with a counting sort.
        var polygonSlots: Array!{u32}
        var starts:       Array!{u32}
        polygonSlots.reserve(.polygons.count)
        starts.resize(cast(u64, slotCount) + 2)
        for index in cast(u32, .polygons.count)
        {
            let slot = try .slotOf(index, slotCount)
            polygonSlots.add(slot)
            starts[slot + 1] += 1
        }

        for index in cast(u64, slotCount) + 1
        {
            starts[index + 1] += starts[index]
        }

        var next:  Array!{u32}
        var order: Array!{u32}
        next.add(starts.toSlice())
        order.resize(.polygons.count)
        for slot, index in polygonSlots
        {
            order[next[slot]] = cast(u32, index)
            next[slot]        += 1
        }

        with var builder = PartBuilder{source: me, budget: budget}
        {
            .latest.resize(me.points.count)
        }

        var result: #returntype
        for slot in slotCount + 1
        {
            for index in starts[slot] until starts[slot + 1]
            {
                try builder.addPolygon(order[index])
            }

            // Polygons without area leave vertices and no triangle.
            var part = builder.finish()
            if part.primitive.indices.isEmpty()
            {
                continue
            }

            slots.add(slot)
            result.add(#move part)
        }

        return result
    }
}

// Builds the primitive of one material slot at a time.
private struct PartBuilder
{
    source:    *const GeometrySource
    budget:    *MeshBudget
    part:      MeshPart
    latest:    Array!{u32}     // Last vertex made from each control point, plus one.
    previous:  Array!{u32}     // Vertex made before from the same control point, plus one.
    positions: Array!{Vector3}
    vertices:  Array!{u32}     // Vertex of each corner of the current polygon.
    cutter:    PolygonCutter
}

// Returns the area vector of `corners`, twice the area long and along the normal of a polygon wound
// counter-clockwise. It is taken around the first corner, so a polygon far from the origin keeps
// its precision.
func polygonNormal(corners: [..] const Vector3)->Vector3
{
    var result: #returntype
    for index in 1 until corners.count - 1
    {
        result += (corners[index] - corners[0]).cross(corners[index + 1] - corners[0])
    }

    return result
}

private impl PartBuilder
{
    mtd addPolygon(index: u32) fail
    {
        let polygon = .source.polygons[index]
        if polygon.count < 3
        {
            return
        }

        if index % 65536 == 0
        {
            try checkImportCancellation("FBX")
        }

        let indexCount = cast(u64, polygon.count - 2) * 3
        if indexCount > .budget.indices
        {
            fail limitError("FBX scene exceeds the limit on triangle indices")
        }

        .budget.indices -= indexCount
        .positions.clear()
        for corner in polygon.count
        {
            .positions.add(.source.points[.source.corners[polygon.first + corner]])
        }

        let normal = polygonNormal(.positions.toSlice())
        .vertices.clear()
        for corner in polygon.first until polygon.first + polygon.count
        {
            .vertices.add(try .addCorner(corner, index, normal))
        }

        .cutter.cut(.positions.toSlice())
        for corner in .cutter.triangles
        {
            .part.primitive.indices.add(.vertices[corner])
        }
    }

    // Returns the vertex of a corner: one already made from the same control point with the same
    // attributes, or a new one.
    mtd addCorner(corner, polygon: u32, polygonNormal: Vector3)->u32 fail
    {
        let source = .source
        let point  = source.corners[corner]
        var values: Corner
        if source.normals.isPresent()
        {
            let offset = try source.normals.locate(corner, point, polygon)
            var normal: Vector3
            if offset != Missing
            {
                normal = {source.normals.at(offset, 0), source.normals.at(offset, 1), source.normals.at(offset, 2)}
            }

            values.normal = normal.normalizedOrZero()
            if values.normal.isZero()
            {
                values.normal = polygonNormal.normalizedOrZero()
            }

            if values.normal.isZero()
            {
                values.normal = Vector3.UnitY
            }
        }

        if source.tangents.isPresent()
        {
            values.tangent = try .tangentAt(corner, point, polygon, values.normal)
        }

        if source.colors.isPresent()
        {
            let offset = try source.colors.locate(corner, point, polygon)
            values.color = {1, 1, 1, 1}
            if offset != Missing
            {
                values.color = {source.colors.at(offset, 0),
                                source.colors.at(offset, 1),
                                source.colors.at(offset, 2),
                                source.colors.at(offset, 3)}
            }
        }

        for ref attribute, set in source.texCoords
        {
            // FBX measures V from the bottom. Prism's texture coordinates start at the top.
            let offset = try attribute.locate(corner, point, polygon)
            if offset != Missing
            {
                values.texCoords[set] = {attribute.at(offset, 0), 1 - attribute.at(offset, 1)}
            }
        }

        var candidate = .latest[point]
        for MaxSharingProbes
        {
            if not candidate
            {
                break
            }

            if .matches(candidate - 1, values)
            {
                return candidate - 1
            }

            candidate = .previous[candidate - 1]
        }

        return try .addVertex(point, values)
    }

    // Returns the tangent of a corner. Its W gives the binormal the side the file states.
    mtd const tangentAt(corner, point, polygon: u32, normal: Vector3)->Vector4 fail
    {
        func vectorAt(attribute: *const Attribute, corner, point, polygon: u32)->Vector3 fail
        {
            let offset = try attribute.locate(corner, point, polygon)
            return offset == Missing ? {} : {attribute.at(offset, 0), attribute.at(offset, 1), attribute.at(offset, 2)}
        }

        let binormal = try vectorAt(ref .source.binormals, corner, point, polygon)
        var tangent  = (try vectorAt(ref .source.tangents, corner, point, polygon)).normalizedOrZero()
        if tangent.isZero()
        {
            // A mapping without direction leaves any tangent of the surface.
            let axis = Math.abs(normal.x) < 0.9 ? Vector3.UnitX : Vector3.UnitY
            tangent = (axis - normal * normal.dot(axis)).normalizedOrZero()
        }

        let side = normal.cross(tangent).dot(binormal)
        return {tangent.x, tangent.y, tangent.z, side < 0 ? -1 : 1}
    }

    mtd const matches(vertex: u32, values: Corner)->bool
    {
        let primitive = ref .part.primitive
        if (not primitive.normals.isEmpty() and primitive.normals[vertex] != values.normal) or
           (not primitive.tangents.isEmpty() and primitive.tangents[vertex] != values.tangent) or
           (not primitive.colors.isEmpty() and primitive.colors[vertex] != values.color)
        {
            return false
        }

        for ref set, index in primitive.texCoordSets where set[vertex] != values.texCoords[index]
        {
            return false
        }

        return true
    }

    mtd addVertex(point: u32, values: Corner)->u32 fail
    {
        if not .budget.vertices
        {
            fail limitError("FBX scene exceeds the limit on output vertices")
        }

        .budget.vertices -= 1
        let vertex    = cast(u32, .part.origins.count)
        let primitive = ref .part.primitive
        primitive.positions.add(.source.points[point])
        if .source.normals.isPresent()
        {
            primitive.normals.add(values.normal)
        }

        if .source.tangents.isPresent()
        {
            primitive.tangents.add(values.tangent)
        }

        if .source.colors.isPresent()
        {
            primitive.colors.add(values.color)
        }

        if not vertex
        {
            primitive.texCoordSets.resize(.source.texCoords.count)
        }

        for ref set, index in primitive.texCoordSets
        {
            set.add(values.texCoords[index])
        }

        .part.origins.add(point)
        .previous.add(.latest[point])
        .latest[point] = vertex + 1
        return vertex
    }

    // Returns the finished part and starts an empty one.
    mtd finish()->MeshPart
    {
        for point in .part.origins
        {
            .latest[point] = 0
        }

        .previous.clear()
        var result: #returntype = #move .part
        .part = {}
        return result
    }
}
