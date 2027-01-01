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
struct Attribute!{T = f32}
{
    name:    string = ""
    mapping: Mapping
    indexed: bool
    width:   u32     // Numbers per value.
    values:  Array!{T}
    indices: Array!{s64}     // Value read for each mapped element, when `indexed`.
}

struct Polygon
{
    first: u32     // First corner in the index array.
    count: u32
}

// The attributes of a corner but its texture coordinates. Together, they decide whether two corners
// share a vertex.
private struct Corner
{
    normal:  Vector3
    tangent: Vector4
    color:   Vector4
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
    materials: Attribute!{f64}
    texCoords: Array!{Attribute!{f32}}

    // What stands for the normals without direction of each polygon. Empty when there is none.
    flatNormals: Array!{Vector3}
}

// A primitive being built, and the control point each of its vertices came from.
struct MeshPart
{
    primitive: Primitive
    origins:   Array!{u32}
}

// What the cut of one piece of a part leaves.
private struct CutPiece
{
    stop:  u64              // End of the indices written.
    issue: PolygonIssue     // First polygon cut approximately.
}

// What the meshes of a scene may still hold.
struct MeshBudget
{
    vertices: u64
    indices:  u64
    offsets:  u64     // Morph target offsets.
}

// An attribute being read.
#[Swag.NoCopy]
private struct AttributeRead!{T = f32}
{
    attribute: Attribute!{T}
    reference: string = ""
    values:    NumbersRead!{T}
    indices:   NumbersRead!{s64}
}

private impl AttributeRead
{
    // Starts reading the layer element `layer`, whose values are in child `valueName`.
    mtd start(document: *const Document, layer: u32, valueName, indexName: string, width: u32, limit: u64, isShared: bool)
    {
        .attribute = {name: document.text(document.child(layer, "Name")), width: width}
        if layer == Missing
        {
            return
        }

        let mapping = document.text(document.child(layer, "MappingInformationType"))
        switch mapping
        {
        case "ByPolygonVertex":       .attribute.mapping = .Corner
        case "ByVertice", "ByVertex": .attribute.mapping = .Point
        case "ByPolygon":             .attribute.mapping = .Polygon
        case "AllSame":               .attribute.mapping = .Whole
        default:                      return
        }

        .reference = document.text(document.child(layer, "ReferenceInformationType"))
        .values.start(document, document.child(layer, valueName), limit * width, isShared)
        .indices.start(document, document.child(layer, indexName), limit, isShared)
    }

    mtd take()->Attribute!{T} fail
    {
        if .attribute.isPresent()
        {
            .attribute.values  = try .values.take()
            .attribute.indices = try .indices.take()

            // Some exporters announce indices and write the values directly.
            .attribute.indexed = .reference != "Direct" and not .attribute.indices.isEmpty()
            if .attribute.values.isEmpty()
            {
                .attribute.mapping = .None
            }
        }

        return #move .attribute
    }
}

private impl Attribute
{
    #[Swag.Inline]
    mtd const isPresent()->bool => .mapping != .None

    // Returns where the value of a corner starts in `values`, or `Missing` when the file marks the
    // corner as unmapped with a negative index. `isValid` turns false when the layer has no value
    // for the corner, which `locate` explains.
    #[Swag.Inline]
    mtd const find(corner, point, polygon: u32, isValid: *bool)->u32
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
            if cast(u64, element) >= .indices.count
            {
                deref isValid = false
                return Missing
            }

            element = .indices[cast(u64, element)]
            if element < 0
            {
                return Missing
            }
        }

        let place = cast(u64, element)
        if place >= .values.count or (place + 1) * .width > .values.count
        {
            deref isValid = false
            return Missing
        }

        return cast(u32, place * .width)
    }

    // Returns what `find` does, or fails when the layer has no value for the corner.
    mtd const locate(corner, point, polygon: u32)->u32 fail
    {
        var isValid = true
        let result  = .find(corner, point, polygon, ref isValid)
        if isValid
        {
            return result
        }

        var element = .mapping == .Corner ? corner : .mapping == .Point ? point : .mapping == .Polygon ? polygon : 0_u32
        if .indexed and element >= .indices.count
        {
            fail invalidError("FBX layer \"%\" has % indices, too few for the mesh", .name, .indices.count)
        }

        let value = .indexed ? .indices[element] : cast(s64, element)
        fail invalidError("FBX layer \"%\" refers to value % of %", .name, value, .values.count / .width)
    }

    // Replaces the values that are not finite with zero.
    mtd clean()
    {
        let values = .values.toSlice()
        let pieces = pieceCount(values.count)
        runPieces(pieces, func|values, pieces|(piece)
        {
            zeroNotFinite(values[values.count * piece / pieces until values.count * (piece + 1) / pieces])
        })
    }

    #[Swag.Inline]
    mtd const vectorAt(offset: u32)->Vector3 => {.values[offset], .values[offset + 1], .values[offset + 2]}

    // Does what `vectorAt` does without a temporary, which costs much where every corner is read.
    #[Swag.Inline]
    mtd const readVector(output: *Vector3, offset: u32)
    {
        output.x = .values[offset]
        output.y = .values[offset + 1]
        output.z = .values[offset + 2]
    }

    // Gives every vector a length of one, or of zero. Returns whether one of them is zero.
    mtd normalize()->bool
    {
        let vectors = Swag.makeSlice(cast([*] Vector3, .values.storage()), .values.count / 3)
        let pieces  = pieceCount(vectors.count)
        var hasZero: Array!{bool}
        hasZero.resize(pieces)
        runPieces(pieces, func|vectors, pieces, ref hasZero|(piece)
        {
            var isFound = false
            for ref vector in vectors[vectors.count * piece / pieces until vectors.count * (piece + 1) / pieces]
            {
                let unit = vector.normalizedOrZero()
                vector.x = unit.x
                vector.y = unit.y
                vector.z = unit.z
                isFound  = isFound or unit.isZero()
            }

            hasZero[piece] = isFound
        })

        for isFound in hasZero where isFound
        {
            return true
        }

        return false
    }
}

impl GeometrySource
{
    // Decodes the mesh `object`. Two-corner polygons, which are loose edges, are left out.
    func read(graph: *const ObjectGraph, object: u32, options: ImportOptions)->GeometrySource fail
        where result from nothing
    {
        if graph.classOf(object) == "NurbsSurface"
        {
            return try readSurface(graph, object, options)
        }

        let document = graph.document
        var result: #returntype
        result.object = object

        // The arrays are independent. Read them together, and check them in the order of the file format.
        let cornerLimit = maxCorners(options)
        let element     = graph.objects[object].element
        let isShared    = pieceCount(document.numberCount(graph.member(object, "PolygonVertexIndex"))) > 1
        var coordinates: NumbersRead!{f32}
        var stops:       NumbersRead!{s64}
        var normals:     AttributeRead!{f32}
        var colors:      AttributeRead!{f32}
        var materials:   AttributeRead!{f64}
        var texCoords:   [MaxTexCoordSets] AttributeRead!{f32}
        coordinates.start(document, graph.member(object, "Vertices"), options.maxVertices * 3, isShared)
        stops.start(document, graph.member(object, "PolygonVertexIndex"), cornerLimit, isShared)
        normals.start(document, document.child(element, "LayerElementNormal"), "Normals", "NormalsIndex", 3, cornerLimit, isShared)
        colors.start(document, document.child(element, "LayerElementColor"), "Colors", "ColorIndex", 4, cornerLimit, isShared)
        materials.start(document, document.child(element, "LayerElementMaterial"), "Materials", "", 1, cornerLimit, isShared)
        var set = document.child(element, "LayerElementUV")
        for ref read in texCoords
        {
            read.start(document, set, "UV", "UVIndex", 2, cornerLimit, isShared)
            set = set == Missing ? Missing : document.nextNamed(set)
        }

        try result.setPoints(graph, try coordinates.take())
        try result.setPolygons(graph, try stops.take())
        result.normals   = try normals.take()
        result.colors    = try colors.take()
        result.materials = try materials.take()
        for ref read in texCoords
        {
            try result.addTexCoords(read)
        }

        while set != Missing and result.texCoords.count < MaxTexCoordSets
        {
            var read: AttributeRead!{f32}
            read.start(document, set, "UV", "UVIndex", 2, cornerLimit, false)
            try result.addTexCoords(ref read)
            set = document.nextNamed(set)
        }

        if not result.normals.isPresent()
        {
            try smoothNormals(document, ref result, element)
        }

        result.prepareNormals()
        result.colors.clean()
        return result
    }

    // Reads the polylines of the `Line` object `object`, each as a polygon that stays open.
    func readLines(graph: *const ObjectGraph, object: u32, options: ImportOptions)->GeometrySource fail
        where result from nothing
    {
        var result: #returntype
        result.object = object
        var coordinates: NumbersRead!{f32}
        var stops:       NumbersRead!{s64}
        coordinates.start(graph.document, graph.member(object, "Points"), options.maxVertices * 3, false)
        stops.start(graph.document, graph.member(object, "PointsIndex"), maxCorners(options), false)
        try result.setPoints(graph, try coordinates.take())
        try result.setPolygons(graph, try stops.take(), isLines: true)
        return result
    }

    // Cuts the `NurbsSurface` object `object` into polygons, by the steps the file asks for each span.
    // Its coordinates go from 0 to 1 along both directions.
    func readSurface(graph: *const ObjectGraph, object: u32, options: ImportOptions)->GeometrySource fail
        where result from nothing
    {
        let document = graph.document
        var result: #returntype
        result.object = object
        var surface: NurbsSurface
        for axis, index in [ref surface.u, ref surface.v]
        {
            let member = cast(u32, index)
            let knots  = graph.member(object, member == 0 ? "KnotVectorU" : "KnotVectorV")
            let count  = document.integer(graph.member(object, "Dimensions"), member)
            let order  = document.integer(graph.member(object, "NurbsSurfaceOrder"), member)
            let steps  = document.integer(graph.member(object, "Step"), member)
            axis.count = cast(u32, Math.clamp(count, 0, Swag.S32.Max))
            axis.order = cast(u32, Math.clamp(order, 0, Swag.S32.Max))
            axis.steps = steps > 0 ? cast(u32, Math.min(steps, Swag.S32.Max)) : 4
            axis.knots = try document.reals(knots, options.maxVertices)
            if not axis.isValid()
            {
                fail invalidError("FBX surface % has knots that do not go with its order and its points", graph.idOf(object))
            }
        }

        // Four numbers per control point: its place, then its weight, which does not multiply it.
        let numbers = try document.floats(graph.member(object, "Points"), options.maxVertices * 4)
        if numbers.count / 4 != cast(u64, surface.u.count) * surface.v.count or numbers.count % 4
        {
            fail invalidError("FBX surface % has % coordinates for % by % points", graph.idOf(object), numbers.count, surface.u.count, surface.v.count)
        }

        var controls: Array!{Vector3}
        for index in numbers.count / 4
        {
            controls.add({numbers[index * 4], numbers[index * 4 + 1], numbers[index * 4 + 2]})
            surface.weights.add(numbers[index * 4 + 3])
        }

        // Nothing of the grid is allocated before its size is known to fit.
        if not surface.prepare(Math.min(options.maxVertices, maxCorners(options) / 4))
        {
            fail limitError("FBX surface % needs more points than the limits allow", graph.idOf(object))
        }

        try surface.place(controls.toSlice(), "FBX")
        for position, index in surface.positions where not position.isFinite()
        {
            fail invalidError("FBX surface % reaches a place that is not finite at point %", graph.idOf(object), index)
        }

        var ends: Array!{u32}
        surface.addFaces(ref result.corners, ref ends)
        let isFlipped = document.integer(graph.member(object, "FlipNormals")) != 0
        var first     = 0_u32
        for end in ends
        {
            result.polygons.add({first, end - first})
            if isFlipped
            {
                Slice.reverse(result.corners[cast(u64, first) until end])
            }

            first = end
        }

        result.normals.mapping = .Point
        result.normals.width   = 3
        var coordinates = Attribute!{f32}{mapping: .Point, width: 2}
        for normal, index in surface.normals
        {
            let side  = isFlipped ? -1_f32 : 1_f32
            let place = surface.coordinates(index)
            result.normals.values.add([normal.x * side, normal.y * side, normal.z * side])
            coordinates.values.add([place.x, place.y])
        }

        result.points = #move surface.positions
        result.texCoords.add(#move coordinates)
        result.prepareNormals()
        return result
    }

    private func maxCorners(options: ImportOptions)->u64 => Math.min(options.maxIndices, cast(u64, Swag.U32.Max / 4))

    // Takes the control points from the coordinates `values`.
    private mtd setPoints(graph: *const ObjectGraph, values: Array!{f32}) fail
    {
        if values.count % 3
        {
            fail invalidError("FBX geometry % has % coordinates, not a multiple of 3", graph.idOf(.object), values.count)
        }

        setSize(ref .points, values.count / 3)
        if not areFinite(values.toSlice())
        {
            fail invalidError("FBX geometry % has a vertex that is not finite", graph.idOf(.object))
        }

        Memory.copy(.points.storage(), values.storage(), values.count * #sizeof(f32))
    }

    // Takes the runs of control points in `stored`: the polygons of a mesh, or its polylines. The last
    // corner of a run is stored as the bitwise complement of its index.
    private mtd setPolygons(graph: *const ObjectGraph, stored: Array!{s64}, isLines = false) fail
    {
        var first = 0_u32
        setSize(ref .corners, stored.count)
        for value, index in stored
        {
            let point = value < 0 ? ~value : value
            if cast(u64, point) >= .points.count
            {
                fail invalidError("FBX geometry % refers to vertex % of %", graph.idOf(.object), point, .points.count)
            }

            .corners[index] = cast(u32, point)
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

    // Adds the coordinate set `read` when it has values.
    private mtd addTexCoords(read: *AttributeRead!{f32}) fail
    {
        var attribute = try read.take()
        if attribute.isPresent()
        {
            attribute.clean()
            .texCoords.add(#move attribute)
        }
    }

    // Reads the tangents the file stores along its first coordinate set, when the direction of the
    // binormals tells the orientation of the mapping. Without both, Prism computes them.
    mtd readTangents(document: *const Document, element: u32) fail
    {
        let limit     = .corners.count
        let isShared  = pieceCount(limit) > 1
        let tangents  = document.child(element, "LayerElementTangent")
        let binormals = document.child(element, "LayerElementBinormal")
        if not .normals.isPresent() or tangents == Missing or binormals == Missing
        {
            return
        }

        var tangentRead:  AttributeRead!{f32}
        var binormalRead: AttributeRead!{f32}
        tangentRead.start(document, tangents, "Tangents", "TangentsIndex", 3, limit, isShared)
        binormalRead.start(document, binormals, "Binormals", "BinormalsIndex", 3, limit, isShared)
        .tangents  = try tangentRead.take()
        .binormals = try binormalRead.take()
        .tangents.clean()
        discard .tangents.normalize()
        .binormals.clean()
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

    // Releases what is of no use once the parts are built. The names of the coordinate sets and
    // the slots of the polygons stay.
    mtd trim()
    {
        .points.free()
        .normals.values.free()
        .normals.indices.free()
        .flatNormals.free()
        .tangents.values.free()
        .binormals.values.free()
        .colors.values.free()
        for ref attribute in .texCoords
        {
            attribute.values.free()
            attribute.indices.free()
        }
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
    mtd const build(slotCount: u32, slots: *Array!{u32}, budget: *MeshBudget, issue: *PolygonIssue)->Array!{MeshPart} fail
        where ends slots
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
        setSize(ref order, .polygons.count)
        for slot, index in polygonSlots
        {
            order[next[slot]] = cast(u32, index)
            next[slot]        += 1
        }

        var builder = PartBuilder{source: me, budget: budget}
        builder.latest.resize(.points.count)
        setSize(ref builder.vertices, .corners.count)

        var result: #returntype
        for slot in slotCount + 1 where starts[slot] < starts[slot + 1]
        {
            // Polygons without area leave vertices and no triangle.
            var part = try builder.build(order[starts[slot] until starts[slot + 1]])
            issue.add(builder.issue.face, builder.issue.reason)
            if part.primitive.indices.isEmpty()
            {
                continue
            }

            slots.add(slot)
            result.add(#move part)
        }

        return result
    }

    // Returns the area vector of `polygon`, twice the area long and along the normal of a polygon
    // wound counter-clockwise. It is taken around the first corner, so a polygon far from the
    // origin keeps its precision.
    mtd const areaOf(polygon: Polygon)->Vector3
    {
        var result: #returntype
        let origin = .points[.corners[polygon.first]]
        for corner in polygon.first + 2 until polygon.first + polygon.count
        {
            result += (.points[.corners[corner - 1]] - origin).cross(.points[.corners[corner]] - origin)
        }

        return result
    }

    // Prepares the normals for `cornerAt`: gives them a length of one, and finds what stands for
    // those without a direction.
    private mtd prepareNormals()
    {
        .normals.clean()
        let hasZero = .normals.normalize()
        if not .normals.isPresent() or (not hasZero and not .normals.indexed)
        {
            return
        }

        var isUnmapped = hasZero
        for index in .normals.indices where index < 0
        {
            isUnmapped = true
            break
        }

        if not isUnmapped
        {
            return
        }

        setSize(ref .flatNormals, .polygons.count)
        for polygon, index in .polygons
        {
            let normal = .areaOf(polygon).normalizedOrZero()
            .flatNormals[index] = normal.isZero() ? Vector3.UnitY : normal
        }
    }

    // Returns the attributes of a corner. `isValid` turns false when a layer has no value for it.
    #[Swag.Inline]
    private mtd const cornerAt(corner, point, polygon: u32, isValid: *bool)->Corner
    {
        var result: #returntype
        if .normals.isPresent()
        {
            let offset = .normals.find(corner, point, polygon, isValid)
            if offset != Missing
            {
                .normals.readVector(ref result.normal, offset)
            }

            if result.normal.isZero() and deref isValid
            {
                result.normal = .flatNormals[polygon]
            }
        }

        if .tangents.isPresent()
        {
            result.tangent = .tangentAt(corner, point, polygon, result.normal, isValid)
        }

        if .colors.isPresent()
        {
            let offset = .colors.find(corner, point, polygon, isValid)
            let values = .colors.values.toSlice()
            result.color.x = offset == Missing ? 1 : values[offset]
            result.color.y = offset == Missing ? 1 : values[offset + 1]
            result.color.z = offset == Missing ? 1 : values[offset + 2]
            result.color.w = offset == Missing ? 1 : values[offset + 3]
        }

        return result
    }

    // Reads the coordinates of a corner in `set`. `isValid` turns false when there are none for it.
    #[Swag.Inline]
    private mtd const readTexCoord(output: *Vector2, set: u64, corner, point, polygon: u32, isValid: *bool)
    {
        // FBX measures V from the bottom. Prism's texture coordinates start at the top.
        let attribute = ref .texCoords[set]
        let offset    = attribute.find(corner, point, polygon, isValid)
        output.x = offset == Missing ? 0 : attribute.values[offset]
        output.y = offset == Missing ? 0 : 1 - attribute.values[offset + 1]
    }

    // Returns the tangent of a corner. Its W gives the binormal the side the file states.
    private mtd const tangentAt(corner, point, polygon: u32, normal: Vector3, isValid: *bool)->Vector4
    {
        let binormalOffset = .binormals.find(corner, point, polygon, isValid)
        let tangentOffset  = .tangents.find(corner, point, polygon, isValid)
        let binormal       = binormalOffset == Missing ? Vector3{} : .binormals.vectorAt(binormalOffset)
        var tangent        = tangentOffset == Missing ? Vector3{} : .tangents.vectorAt(tangentOffset)
        if tangent.isZero()
        {
            // A mapping without direction leaves any tangent of the surface.
            let axis = Math.abs(normal.x) < 0.9 ? Vector3.UnitX : Vector3.UnitY
            tangent = (axis - normal * normal.dot(axis)).normalizedOrZero()
        }

        let side = normal.cross(tangent).dot(binormal)
        return {tangent.x, tangent.y, tangent.z, side < 0 ? -1 : 1}
    }

    // Fails with what `cornerAt` found wrong with a corner.
    private mtd const refuseCorner(corner, point, polygon: u32) fail
    {
        if .normals.isPresent()
        {
            discard try .normals.locate(corner, point, polygon)
        }

        if .tangents.isPresent()
        {
            discard try .binormals.locate(corner, point, polygon)
            discard try .tangents.locate(corner, point, polygon)
        }

        if .colors.isPresent()
        {
            discard try .colors.locate(corner, point, polygon)
        }

        for ref attribute in .texCoords
        {
            discard try attribute.locate(corner, point, polygon)
        }
    }

    // Reports whether corner `other` of the same control point has the attributes of a corner.
    #[Swag.Inline]
    private mtd const isSame(corner: *const Corner, texCoords: [..] const Vector2, source: VertexSource, point: u32)->bool
    {
        var isValid = true
        let known   = .cornerAt(source.corner, point, source.polygon, ref isValid)
        if (.normals.isPresent() and corner.normal != known.normal) or
           (.tangents.isPresent() and corner.tangent != known.tangent) or
           (.colors.isPresent() and corner.color != known.color)
        {
            return false
        }

        for texCoord, set in texCoords
        {
            var other: Vector2
            .readTexCoord(ref other, set, source.corner, point, source.polygon, ref isValid)
            if texCoord.x != other.x or texCoord.y != other.y
            {
                return false
            }
        }

        return true
    }
}

// The corner a vertex is made from.
private struct VertexSource
{
    corner:   u32
    polygon:  u32
    previous: u32     // Vertex made before from the same control point, plus one.
}

// Builds the primitive of one material slot at a time.
//
// Corners share a vertex only within a control point. Lanes therefore weld ranges of control points
// apart from each other, and the vertices found are then numbered in the order of the polygons.
private struct PartBuilder
{
    source:   *const GeometrySource
    budget:   *MeshBudget
    latest:   Array!{u32}     // Last vertex a lane made from each control point, plus one.
    vertices: Array!{u32}     // Corner that makes the vertex of each corner, then that vertex.
    made:     Array!{VertexSource}
    issue:    PolygonIssue     // First polygon cut approximately.
}

private impl PartBuilder
{
    // Builds the part holding `polygons`, which are indices in the polygons of the source.
    mtd build(polygons: [..] const u32)->MeshPart fail
    {
        let builder = me
        let source  = .source
        let points  = source.points.count
        var corners = 0_u64
        for index in polygons
        {
            corners += source.polygons[index].count
        }

        let lanes = Math.min(pieceCount(corners), Math.max(cast(u64, Swag.workerCount()), 1))
        runPieces(lanes, func|builder, polygons, points, lanes|(lane)
        {
            builder.weld(polygons, points * lane / lanes, points * (lane + 1) / lanes)
        })

        // Number the vertices, and note where the triangles of each piece go when none is flat.
        let pieces = pieceCount(corners)
        var starts: Array!{u64}
        starts.resize(pieces)
        var piece  = 0_u64
        .made.clear()
        var indexCount = 0_u64
        for index, position in polygons
        {
            while piece < pieces and position == polygons.count * piece / pieces
            {
                starts[piece] = indexCount
                piece         += 1
            }

            if position % 65536 == 0
            {
                try checkImportCancellation("FBX")
            }

            let count = source.polygons[index].count
            if count >= 3
            {
                indexCount += cast(u64, count - 2) * 3
                try .number(index)
            }
        }

        var result: #returntype
        .cut(polygons, starts.toSlice(), indexCount, ref result.primitive.indices)
        .gather(ref result)
        for point in result.origins
        {
            .latest[point] = 0
        }

        return result
    }

    // Finds the first corner with the attributes of each corner of `polygons`, for the control
    // points from `first` up to `last`. A corner to refuse gets `Missing`.
    mtd weld(polygons: [..] const u32, first, last: u64)
    {
        let source    = .source
        var made:   Array!{VertexSource}
        var stored: [MaxTexCoordSets] Vector2
        let texCoords = stored[0 until source.texCoords.count]
        for index, position in polygons
        {
            let polygon = source.polygons[index]
            if polygon.count < 3
            {
                continue
            }

            if position % 65536 == 0 and Swag.isCancelled()
            {
                return
            }

            for corner in polygon.first until polygon.first + polygon.count
            {
                let point = source.corners[corner]
                if point < first or point >= last
                {
                    continue
                }

                var isValid = true
                let values  = source.cornerAt(corner, point, index, ref isValid)
                for ref texCoord, set in texCoords
                {
                    source.readTexCoord(texCoord, set, corner, point, index, ref isValid)
                }

                if not isValid
                {
                    .vertices[corner] = Missing
                    continue
                }

                var owner     = corner
                var candidate = .latest[point]
                for _ in MaxSharingProbes
                {
                    if not candidate
                    {
                        break
                    }

                    let other = made[candidate - 1]
                    if source.isSame(ref values, texCoords, other, point)
                    {
                        owner = other.corner
                        break
                    }

                    candidate = other.previous
                }

                .vertices[corner] = owner
                if owner == corner
                {
                    made.add({corner, index, .latest[point]})
                    .latest[point] = cast(u32, made.count)
                }
            }
        }
    }

    // Gives the corners of polygon `index` their vertices, and counts what they use.
    mtd number(index: u32) fail
    {
        let source     = .source
        let polygon    = source.polygons[index]
        let indexCount = cast(u64, polygon.count - 2) * 3
        if indexCount > .budget.indices
        {
            fail limitError("FBX scene exceeds the limit on triangle indices")
        }

        .budget.indices -= indexCount
        for corner in polygon.first until polygon.first + polygon.count
        {
            let owner = .vertices[corner]
            if owner == Missing
            {
                try source.refuseCorner(corner, source.corners[corner], index)
            }

            if owner != corner
            {
                .vertices[corner] = .vertices[owner]
                continue
            }

            if not .budget.vertices
            {
                fail limitError("FBX scene exceeds the limit on output vertices")
            }

            .budget.vertices  -= 1
            .vertices[corner] = cast(u32, .made.count)
            .made.add({corner, index, 0})
        }
    }

    // Cuts `polygons` into triangles in pieces. Piece `i` fills `indices` from `starts[i]`, as if no
    // polygon was without area, and the gaps are closed at the end.
    mtd cut(polygons: [..] const u32, starts: [..] const u64, indexCount: u64, indices: *Array!{u32})
    {
        setSize(indices, indexCount)
        let builder = me
        let output  = indices.toSlice()
        var pieces: Array!{CutPiece}
        pieces.resize(starts.count)
        runPieces(starts.count, func|builder, polygons, starts, output, ref pieces|(piece)
        {
            let source = builder.source
            var cutter:    PolygonCutter
            var positions: Array!{Vector3}
            var next   = starts[piece]
            for index in polygons[polygons.count * piece / starts.count until polygons.count * (piece + 1) / starts.count]
            {
                let polygon = source.polygons[index]
                setSize(ref positions, polygon.count)
                for ref position, corner in positions
                {
                    deref position = source.points[source.corners[polygon.first + corner]]
                }

                cutter.cut(positions.toSlice())
                pieces[piece].issue.add(index, cutter.fallback)
                for corner in cutter.triangles
                {
                    output[next] = builder.vertices[polygon.first + corner]
                    next         += 1
                }
            }

            pieces[piece].stop = next
        })

        .issue = {}
        for piece in starts.count
        {
            .issue.add(pieces[piece].issue.face, pieces[piece].issue.reason)
        }

        var count = pieces[0].stop
        for start, piece in starts where piece
        {
            let size = pieces[piece].stop - start
            if count != start and size
            {
                Memory.copyOverlapping(ref output[count], ref output[start], size * #sizeof(u32))
            }

            count += size
        }

        indices.count = count
    }

    // Fills the attributes of the vertices of `part`.
    mtd gather(part: *MeshPart)
    {
        let count     = .made.count
        let source    = .source
        let primitive = ref part.primitive
        setSize(ref part.origins, count)
        setSize(ref primitive.positions, count)
        setSize(ref primitive.normals, source.normals.isPresent() ? count : 0)
        setSize(ref primitive.tangents, source.tangents.isPresent() ? count : 0)
        setSize(ref primitive.colors, source.colors.isPresent() ? count : 0)
        primitive.texCoordSets.resize(source.texCoords.count)
        for ref set in primitive.texCoordSets
        {
            setSize(set, count)
        }

        let made   = .made.toSlice()
        let pieces = pieceCount(count)
        runPieces(pieces, func|source, part, made, pieces|(piece)
        {
            let primitive = ref part.primitive
            for vertex in made.count * piece / pieces until made.count * (piece + 1) / pieces
            {
                let {corner, polygon} = made[vertex]
                let point   = source.corners[corner]
                var isValid = true
                let values  = source.cornerAt(corner, point, polygon, ref isValid)
                part.origins[vertex]        = point
                primitive.positions[vertex] = source.points[point]
                if source.normals.isPresent()
                {
                    primitive.normals[vertex] = values.normal
                }

                if source.tangents.isPresent()
                {
                    primitive.tangents[vertex] = values.tangent
                }

                if source.colors.isPresent()
                {
                    primitive.colors[vertex] = values.color
                }

                for ref set, index in primitive.texCoordSets
                {
                    source.readTexCoord(ref set[vertex], index, corner, point, polygon, ref isValid)
                }
            }
        })
    }
}
