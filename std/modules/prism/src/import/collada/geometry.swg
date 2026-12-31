#global namespace Collada

using Core, Core.Math, Prism.Usd

private const NoIndex = Swag.U32.Max

// Longest list of vertices walked at one position. Beyond, a corner makes a vertex of its own.
private const MaxPositionEntries = 64_u32

private const MaxTexCoordSets = 8_u64     // Texture coordinate sets kept of one geometry.
// Pairs of corners compared to join the holes of the polygons of a document to their outlines.
private const MaxHoleTests = 1_u64 << 28

// Numbers of one corner that an element of primitives reads.
private const MaxCornerInputs = 64_u32

// What geometry may still add to the scene.
struct Budget
{
    vertices: u64
    indices:  u64
    offsets:  u64     // Morph target offsets.
}

// The primitives of a geometry drawn with one material symbol.
struct GeometryPart
{
    symbol:    String
    primitive: Primitive       // Without its material, triangles only.
    marks:     MarkSet         // Segments, for a part that holds lines.
    origins:   Array!{u32}     // Position in the file of each vertex.
}

// A `geometry` element, converted once for all the nodes that place it.
struct Geometry
{
    name:          String
    parts:         Array!{GeometryPart}
    sets:          Array!{u32}     // Number that the file gives to each texture coordinate set.
    positionCount: u64
}

// What the corners of an element of primitives read at one offset.
private struct Input
{
    offset: u32
    slot:   u32 = NoIndex           // Index in `GeometryReader.sources`.
    source: maybe *const Source     // The source itself, once every input is known.
}

// The inputs of an element of primitives, by what they mean.
private struct Inputs
{
    stride:    u32     // Indices per corner.
    position:  Input
    normal:    Input
    color:     Input
    texCoords: Array!{Input}
    sets:      Array!{u32}     // Index of each one in `Geometry.sets`.
    offsets:   Array!{u32}     // Every offset that something reads.
}

private impl Input
{
    mtd const isPresent()->bool => .slot != NoIndex

    // Returns the values that the input reads, for an input that is present.
    mtd const values()->*const Source => unwrap .source

    // Returns the place in the source of the value at `corner`, whose indices start there.
    mtd const indexAt(indices: [..] const s32, corner: u64)->u64 fail
    {
        let index = indices[corner + .offset]
        if index < 0 or cast(u64, index) >= .values().count
        {
            fail invalidError("COLLADA primitives refer to value % of a source that has %", index, .values().count)
        }

        return cast(u64, index)
    }
}

// Converts the geometries of a document.
struct GeometryReader
{
    document: *const Document
    options:  ImportOptions
    budget:   *Budget
    scene:    *Scene

    private
    {
        cutter:    PolygonCutter
        faces:     u64              // Polygons of the mesh being read.
        issue:     PolygonIssue     // The first of them cut approximately.
        holeTests: u64 = MaxHoleTests       // Pairs of corners that may still be compared.
        sources:   Array!{Source}           // Sources of the mesh being read.
        sourceOf:  HashTable!{u32, u32}     // Index in `sources` of each `source` element.
        heads:     Array!{u32}              // First vertex at each position in the part being built, or `NoIndex`.
        nexts:     Array!{u32}              // Next vertex at the same position.
        keys:      Array!{s32}              // Indices of each vertex, one per offset read.
        indices:   Array!{s32}              // Indices of the element being read.
        outline:   Array!{Vector3}
        vertices:  Array!{u32}     // Vertex of each corner of the polygon being cut.
    }
}

impl GeometryReader
{
    // Reads the geometry `element`, whose mesh can be missing.
    mtd read(element: u32)->Geometry fail
    {
        let document = .document
        var result   = Geometry{name: document.label(element)}
        var mesh     = document.child(element, "mesh")
        if mesh == NoElement
        {
            mesh = document.child(element, "convex_mesh")
        }

        if mesh == NoElement
        {
            for child in document.children(element) where document.name(child) != "asset" and document.name(child) != "extra"
            {
                .scene.noteIgnored(Format.toString("COLLADA % geometry", shown(document.name(child))))
            }

            return result
        }

        .faces = 0
        .issue = {}
        for child in document.children(mesh)
        {
            switch document.name(child)
            {
            case "triangles", "polylist", "polygons", "trifans", "tristrips": try .readFaces(ref result, mesh, child)
            case "lines", "linestrips": try .readLines(ref result, mesh, child)
            default: break
            }
        }

        try .issue.report(.scene, .options, "COLLADA", result.name)
        .sources.clear()
        .sourceOf.clear()
        return result
    }

    // Returns the positions of the geometry `element`, in the order of the file.
    mtd const positionsOf(element: u32)->Array!{Vector3} fail
    {
        let document = .document
        var result: #returntype
        let vertices = document.child(document.child(element, "mesh"), "vertices")
        for input in document.children(vertices, "input") where document.attribute(input, "semantic") == "POSITION"
        {
            let origin = document.target(input, "source", "source")
            if origin == NoElement
            {
                continue
            }

            let source = try Source.read(document, origin)
            result.reserve(source.count)
            for index in source.count
            {
                result.add(source.vector3(index))
            }

            break
        }

        return result
    }

    private mtd slotOf(element: u32)->u32 fail
    {
        if let known = .sourceOf.tryFind(element)
        {
            return known.value
        }

        try checkImportCancellation("COLLADA")
        let result = cast(u32, .sources.count)
        .sources.add(try Source.read(.document, element))
        .sourceOf.add(element, result)
        return result
    }

    // Reads the inputs of the element `primitives` of `mesh`.
    private mtd readInputs(geometry: *Geometry, mesh, primitives: u32)->Inputs fail
    {
        let document = .document
        var result: #returntype
        for input in document.children(primitives, "input")
        {
            let offset = try document.count(input, "offset", 0)
            if offset >= MaxCornerInputs
            {
                fail limitError("COLLADA primitives exceed the limit of % indices per corner", MaxCornerInputs)
            }

            result.stride = Math.max(result.stride, offset + 1)
            let source = document.find(document.attribute(input, "source"))
            if document.attribute(input, "semantic") == "VERTEX"
            {
                // The vertices list their own inputs, which share the index of the position.
                let vertices = source != NoElement and document.name(source) == "vertices" ? source : document.child(mesh, "vertices")
                for inner in document.children(vertices, "input")
                {
                    try .addInput(geometry, ref result, inner, offset)
                }

                continue
            }

            try .addInput(geometry, ref result, input, offset)
        }

        if not result.position.isPresent()
        {
            fail invalidError("COLLADA geometry \"%\" has primitives without positions", shown(geometry.name))
        }

        // Reading a source moves the other ones, so the inputs refer to them only now.
        for input in [ref result.position, ref result.normal, ref result.color] where input.isPresent()
        {
            input.source = ref .sources[input.slot]
        }

        for ref input in result.texCoords
        {
            input.source = ref .sources[input.slot]
        }

        geometry.positionCount = Math.max(geometry.positionCount, result.position.values().count)
        return result
    }

    private mtd addInput(geometry: *Geometry, inputs: *Inputs, element, offset: u32) fail
    {
        let document = .document
        let semantic = document.attribute(element, "semantic")
        if semantic != "POSITION" and
           semantic != "NORMAL" and
           semantic != "COLOR" and
           semantic != "TEXCOORD"
        {
            return
        }

        let source = document.target(element, "source", "source")
        if source == NoElement
        {
            fail invalidError("COLLADA input % names the missing source \"%\"", semantic, shown(document.attribute(element, "source")))
        }

        let input = Input{offset, try .slotOf(source)}
        switch semantic
        {
        case "POSITION":
            inputs.position = input

        case "NORMAL":
            inputs.normal = input

        case "COLOR":
            if inputs.color.isPresent()
            {
                return
            }

            inputs.color = input

        default:
            let number = try document.count(element, "set", 0)
            var slot   = geometry.sets.count
            for known, index in geometry.sets where known == number
            {
                slot = index
                break
            }

            if slot == MaxTexCoordSets
            {
                .scene.noteIgnored("COLLADA texture coordinate sets after the eighth")
                return
            }

            if slot == geometry.sets.count
            {
                geometry.sets.add(number)
            }

            inputs.texCoords.add(input)
            inputs.sets.add(cast(u32, slot))
        }

        if not Slice.contains(inputs.offsets.toSlice(), offset)
        {
            inputs.offsets.add(offset)
        }
    }

    // Starts a part drawn with the material symbol of `primitives`.
    private mtd startPart(primitives: u32, inputs: *const Inputs)->GeometryPart
    {
        var result = GeometryPart{symbol: .document.attribute(primitives, "material")}
        for set in inputs.sets
        {
            while result.primitive.texCoordSets.count <= set
            {
                result.primitive.texCoordSets.add({})
            }
        }

        while .heads.count < inputs.position.values().count
        {
            .heads.add(NoIndex)
        }

        .nexts.clear()
        .keys.clear()
        return result
    }

    private mtd readFaces(geometry: *Geometry, mesh, primitives: u32) fail
    {
        let document = .document
        let inputs   = try .readInputs(geometry, mesh, primitives)
        let kind     = document.name(primitives)
        var part     = .startPart(primitives, ref inputs)
        var corners: Array!{u64}     // First index of each corner of a face.
        if kind == "polygons"
        {
            for child in document.children(primitives)
            {
                let isHoled = document.name(child) == "ph"
                if not isHoled and document.name(child) != "p"
                {
                    continue
                }

                .indices.clear()
                try document.readIntegers(isHoled ? document.child(child, "p") : child, ref .indices)
                corners = .cornersFrom(0, .indices.count / inputs.stride, inputs.stride)
                for hole in document.children(child, "h")
                {
                    let first = .indices.count - .indices.count % inputs.stride
                    .indices.count = first
                    try document.readIntegers(hole, ref .indices)
                    let ring = .cornersFrom(first, (.indices.count - first) / inputs.stride, inputs.stride)
                    try .joinHole(ref inputs, ref corners, ring.toSlice())
                }

                try .addFace(ref part, ref inputs, corners.toSlice())
            }

            .finishPart(geometry, #move part)
            return
        }

        var counts: Array!{s32}
        if kind == "polylist"
        {
            let list = document.child(primitives, "vcount")
            if list != NoElement
            {
                try document.readIntegers(list, ref counts)
            }
        }

        for list in document.children(primitives, "p")
        {
            try checkImportCancellation("COLLADA")
            .indices.clear()
            try document.readIntegers(list, ref .indices)
            let total = .indices.count / inputs.stride
            switch kind
            {
            case "polylist":
                var next = 0_u64
                for count, face in counts
                {
                    if face % CancellationBatch == CancellationBatch - 1
                    {
                        try checkImportCancellation("COLLADA")
                    }

                    if count < 0 or cast(u64, count) > total - next
                    {
                        fail invalidError("COLLADA polygons of geometry \"%\" have more corners than indices", shown(geometry.name))
                    }

                    corners = .cornersFrom(next * inputs.stride, cast(u64, count), inputs.stride)
                    try .addFace(ref part, ref inputs, corners.toSlice())
                    next += cast(u64, count)
                }

                // The counts are those of the only list.
                counts.clear()

            case "triangles":
                for face in total / 3
                {
                    if face % CancellationBatch == CancellationBatch - 1
                    {
                        try checkImportCancellation("COLLADA")
                    }

                    let first = face * 3 * inputs.stride
                    try .addFace(ref part, ref inputs, [first, first + inputs.stride, first + 2 * inputs.stride])
                }

            default:

                // Every other triangle of a strip turns the other way.
                let isFan = kind == "trifans"
                for face in 2 until total
                {
                    let last  = face * inputs.stride
                    let isOdd = not isFan and face % 2 == 1
                    let a     = isFan ? 0 : last - (isOdd ? 1_u64 : 2) * inputs.stride
                    let b     = last - (isOdd ? 2_u64 : 1) * inputs.stride
                    try .addFace(ref part, ref inputs, [a, b, last])
                }
            }
        }

        .finishPart(geometry, #move part)
    }

    private mtd const cornersFrom(first, count: u64, stride: u32)->Array!{u64}
    {
        var result: #returntype
        result.reserve(count)
        for index in count
        {
            result.add(first + index * stride)
        }

        return result
    }

    // Joins the corners `ring` of a hole to the outline `corners`, through the shortest segment
    // between the two, which the outline then follows in both directions.
    private mtd joinHole(inputs: *const Inputs, corners: *Array!{u64}, ring: [..] const u64) fail
    {
        if ring.count < 3 or corners.count < 3
        {
            return
        }

        if corners.count * ring.count > .holeTests
        {
            .scene.noteIgnored("COLLADA holes of large polygons")
            return
        }

        .holeTests -= corners.count * ring.count
        let outside = try .pointsOf(inputs, corners.toSlice())
        let inside  = try .pointsOf(inputs, ring)
        var nearest = Swag.F32.Max
        var from:  u64
        var ahead: u64
        for point, index in outside
        {
            for other, position in inside where (other - point).lengthSquared() < nearest
            {
                nearest = (other - point).lengthSquared()
                from    = index
                ahead   = position
            }
        }

        // A hole turns the other way round than the outline.
        let isSame = areaOf(outside).dot(areaOf(inside)) > 0
        var joined: Array!{u64}
        joined.add(corners[until from + 1])
        for step in ring.count + 1
        {
            joined.add(ring[(isSame ? ahead + ring.count * 2 - step : ahead + step) % ring.count])
        }

        joined.add(corners[from until corners.count])
        deref corners = #move joined
    }

    private mtd const pointsOf(inputs: *const Inputs, corners: [..] const u64)->Array!{Vector3} fail
    {
        var result: #returntype
        for corner in corners
        {
            result.add(inputs.position.values().vector3(try inputs.position.indexAt(.indices.toSlice(), corner)))
        }

        return result
    }

    private mtd addFace(part: *GeometryPart, inputs: *const Inputs, corners: [..] const u64) fail
    {
        if corners.count < 3
        {
            return
        }

        let indices = .indices.toSlice()
        .outline.clear()
        for corner in corners
        {
            .outline.add(inputs.position.values().vector3(try inputs.position.indexAt(indices, corner)))
        }

        .cutter.cut(.outline.toSlice())
        .issue.add(.faces, .cutter.fallback)
        .faces += 1
        let used = .cutter.triangles.count
        if used > .budget.indices
        {
            fail limitError("COLLADA scene exceeds the limit of % indices", .options.maxIndices)
        }

        .budget.indices -= used
        .vertices.resize(corners.count)
        .vertices.fill(NoIndex)
        for corner in .cutter.triangles
        {
            if .vertices[corner] == NoIndex
            {
                .vertices[corner] = try .addVertex(part, inputs, corners[corner])
            }

            part.primitive.indices.add(.vertices[corner])
        }
    }

    // Returns the vertex of a corner, one that an earlier face made when it reads the same values.
    private mtd addVertex(part: *GeometryPart, inputs: *const Inputs, corner: u64)->u32 fail
    {
        let indices  = .indices.toSlice()
        let position = try inputs.position.indexAt(indices, corner)
        let width    = inputs.offsets.count
        var known    = .heads[position]
        for _ in MaxPositionEntries
        {
            if known == NoIndex
            {
                break
            }

            var isSame = true
            for offset, slot in inputs.offsets where .keys[known * width + slot] != indices[corner + offset]
            {
                isSame = false
                break
            }

            if isSame
            {
                return known
            }

            known = .nexts[known]
        }

        if .budget.vertices == 0
        {
            fail limitError("COLLADA scene exceeds the limit of % output vertices", .options.maxVertices)
        }

        .budget.vertices -= 1
        let result = cast(u32, part.origins.count)
        .nexts.add(.heads[position])
        .heads[position] = result
        for offset in inputs.offsets
        {
            .keys.add(indices[corner + offset])
        }

        let primitive = ref part.primitive
        part.origins.add(cast(u32, position))
        primitive.positions.add(inputs.position.values().vector3(position))
        if inputs.normal.isPresent()
        {
            primitive.normals.add(inputs.normal.values().vector3(try inputs.normal.indexAt(indices, corner)).normalizedOrZero())
        }

        if inputs.color.isPresent()
        {
            primitive.colors.add(inputs.color.values().color(try inputs.color.indexAt(indices, corner)))
        }

        // The V of COLLADA points up.
        for input, slot in inputs.texCoords
        {
            let set = ref primitive.texCoordSets[inputs.sets[slot]]
            if set.count == result
            {
                let value = input.values().vector2(try input.indexAt(indices, corner))
                set.add({value.x, 1 - value.y})
            }
        }

        return result
    }

    private mtd finishPart(geometry: *Geometry, part: #move GeometryPart)
    {
        .releaseHeads(ref part)
        if part.primitive.indices.isEmpty()
        {
            return
        }

        // A zero normal has no direction: let the renderer compute them all.
        for normal in part.primitive.normals where normal.isZero()
        {
            part.primitive.normals = {}
            break
        }

        geometry.parts.add(#move part)
    }

    // Forgets the vertices of a finished part, for the next one.
    private mtd releaseHeads(part: *const GeometryPart)
    {
        for position in part.origins
        {
            .heads[position] = NoIndex
        }
    }

    private mtd readLines(geometry: *Geometry, mesh, primitives: u32) fail
    {
        let document = .document
        let inputs   = try .readInputs(geometry, mesh, primitives)
        let isStrip  = document.name(primitives) == "linestrips"
        var part     = .startPart(primitives, ref inputs)
        part.marks.kind = .Lines
        for list in document.children(primitives, "p")
        {
            .indices.clear()
            try document.readIntegers(list, ref .indices)
            let total = .indices.count / inputs.stride
            for index in 1 until total where isStrip or index % 2 == 1
            {
                let start = try .addVertex(ref part, ref inputs, (index - 1) * inputs.stride)
                let end   = try .addVertex(ref part, ref inputs, index * inputs.stride)
                if .budget.indices < 2
                {
                    fail limitError("COLLADA scene exceeds the limit of % indices", .options.maxIndices)
                }

                .budget.indices -= 2
                part.marks.indices.add([start, end])
            }
        }

        .releaseHeads(ref part)
        if part.marks.indices.isEmpty()
        {
            return
        }

        part.marks.positions = #move part.primitive.positions
        part.marks.colors    = #move part.primitive.colors
        part.primitive       = {}
        geometry.parts.add(#move part)
    }
}

// Returns twice the area of a polygon, along its normal.
private func areaOf(points: Array!{Vector3})->Vector3
{
    var result: #returntype
    for index in 2 until points.count
    {
        result += (points[index - 1] - points[0]).cross(points[index] - points[0])
    }

    return result
}
