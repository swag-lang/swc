#global private

using Core, Core.Math, Gpu.Vulkan

// Vertices of the zigzag: a strip over them in order is a flat band that faces +Z.
const ZigzagCount = 8_u64

// The zigzag as a strip, and the triangles the glTF specification makes of it.
const ZigzagStrip: [8] u32  = [0, 1, 2, 3, 4, 5, 6, 7]
const ZigzagList:  [18] u32 = [0, 1, 2, 1, 3, 2, 2, 3, 4, 3, 5, 4, 4, 5, 6, 5, 7, 6]

// The zigzag strip as a meshopt index sequence of version 1: eight deltas, then four bytes of tail.
const ZigzagMeshopt: [13] u8 = [0xD1, 0, 4, 4, 4, 4, 4, 4, 4, 0, 0, 0, 0]

// A glTF document of one mesh, whose accessors each read a buffer view of their own.
struct TopologyDocument
{
    bytes:         Array!{u8}
    views:         String
    accessors:     String
    accessorCount: u32
    materials:     String
}

impl TopologyDocument
{
    // Appends `values` as a buffer view and an accessor over it, with the extra accessor
    // properties `extra`, and returns the index of the accessor.
    mtd add(values: [..] const u8, componentType: u32, count: u64, kind: string, extra = "")->u32
    {
        if .accessorCount
        {
            .views     += ", "
            .accessors += ", "
        }

        .views     += Format.toString(#raw """{"buffer": 0, "byteOffset": %, "byteLength": %}""", .bytes.count, values.count)
        .accessors += Format.toString(#raw """{"bufferView": %, "componentType": %, "count": %, "type": "%" """, .accessorCount, componentType, count, kind)
        .accessors += extra
        .accessors += "}"
        .bytes.add(values)
        while .bytes.count % 4
        {
            .bytes.add(0)
        }

        .accessorCount += 1
        return .accessorCount - 1
    }

    mtd addFloats(values: [..] const f32, components: u64, extra = "")->u32
    {
        let kind = Format.toString("VEC%", components)
        return .add(bytesOf(values), 5126, values.count / components, kind, extra)
    }

    // Appends `values` as unsigned scalars of `size` bytes.
    mtd addIndices(values: [..] const u32, size = 2_u32)->u32
    {
        var bytes: Array!{u8}
        for value in values
        {
            for byte in size
            {
                bytes.add(Math.byteAt(value, byte))
            }
        }

        return .add(bytes.toSlice(), size == 1 ? 5121 : size == 2 ? 5123 : 5125, values.count, "SCALAR")
    }

    // Returns the document with the mesh `primitives`, its buffer read from `uri`, or from a data
    // URI without one.
    mtd const json(primitives: string, uri = "")->String
    {
        var source = String.from(uri)
        if uri.count == 0
        {
            source = "data:application/octet-stream;base64,"
            source.append(Base64.encode(.bytes.toSlice()))
        }

        var result: String = #raw """
            {"asset": {"version": "2.0"}, "extensionsUsed": ["KHR_draco_mesh_compression", "EXT_meshopt_compression"],
            "buffers": [{"uri": "URI", "byteLength": SIZE}], "bufferViews": [VIEWS], "accessors": [ACCESSORS], MATERIALS
            "meshes": [{"primitives": [PRIMITIVES]}], "nodes": [{"mesh": 0}]}
            """
        result.replace("SIZE", Format.toString("%", .bytes.count))
        result.replace("VIEWS", .views)
        result.replace("ACCESSORS", .accessors)
        result.replace("MATERIALS", .materials)
        result.replace("PRIMITIVES", primitives)
        result.replace("URI", source)
        return result
    }

    // Returns the only primitive that `primitive` imports to.
    mtd const imported(primitive: string)->Primitive
    {
        var scene = expect Scene.decode(.json(primitive), "")
        Swag.require(scene.meshes[0].primitives.count == 1)
        return #move scene.meshes[0].primitives[0]
    }
}

// Returns a document whose accessor 0 holds the zigzag positions, with their box.
func zigzagDocument()->TopologyDocument
{
    var result: #returntype
    var values: Array!{f32}
    for vertex in ZigzagCount
    {
        values.add([cast(f32, vertex) / 2, vertex % 2 ? 0.0_f32 : 1, 0])
    }

    discard result.addFloats(values.toSlice(), 3, #raw """, "min": [0, 0, 0], "max": [3.5, 1, 0]""")
    return result
}

// Returns a primitive of the zigzag positions with topology `mode` over the indices of `accessor`.
func indexedPrimitive(accessor, mode: u32)->String
{
    return Format.toString(#raw """{"attributes": {"POSITION": 0}, "indices": %, "mode": %}""", accessor, mode)
}

func requireIndices(actual: Array!{u32}, expected: [..] const u32, loc = #callerlocation)
{
    Swag.require(actual.count == expected.count, loc: loc)
    for index, position in expected
    {
        Swag.require(actual[position] == index, loc: loc)
    }
}

// Requires two vertex arrays to hold the same bytes.
func requireEqual!{T}(actual, expected: Array!{T}, loc = #callerlocation)
{
    Swag.require(actual.count == expected.count, loc: loc)
    if expected.count
    {
        Swag.require(Memory.compare(actual.storage(), expected.storage(), expected.count * #sizeof(T)) == 0, loc: loc)
    }
}

// A strip becomes the list the specification gives, every triangle facing the same way, from
// indices of each size and from the vertices in order.
#test
{
    var document = zigzagDocument()
    for size in [1_u32, 2, 4]
    {
        let primitive = document.imported(indexedPrimitive(document.addIndices(ZigzagStrip, size), 5))
        requireIndices(primitive.indices, ZigzagList)
        for triangle in primitive.triangleCount()
        {
            let a = primitive.positions[primitive.indices[triangle * 3]]
            let b = primitive.positions[primitive.indices[triangle * 3 + 1]]
            let c = primitive.positions[primitive.indices[triangle * 3 + 2]]
            Swag.require((b - a).cross(c - a).z > 0)
        }
    }

    let plain = document.imported(#raw """{"attributes": {"POSITION": 0}, "mode": 5}""")
    requireIndices(plain.indices, ZigzagList)
    Swag.require(plain.positions.count == ZigzagCount)

    let reversed = document.imported(indexedPrimitive(document.addIndices([7, 5, 6, 4]), 5))
    requireIndices(reversed.indices, [7, 5, 6, 5, 4, 6])
}

// A fan turns around its first vertex, with or without indices.
#test
{
    var document = zigzagDocument()
    let fan      = document.imported(indexedPrimitive(document.addIndices([6, 1, 3, 5, 7]), 6))
    requireIndices(fan.indices, [1, 3, 6, 3, 5, 6, 5, 7, 6])

    let plain = document.imported(#raw """{"attributes": {"POSITION": 0}, "mode": 6}""")
    requireIndices(plain.indices, [1, 2, 0, 2, 3, 0, 3, 4, 0, 4, 5, 0, 5, 6, 0, 6, 7, 0])

    let single = document.imported(indexedPrimitive(document.addIndices([2, 0, 1]), 6))
    requireIndices(single.indices, [0, 1, 2])
}

// Repeated vertices stitch two strips: their empty triangles are kept, and the triangles of the
// second strip keep their winding.
#test
{
    var document  = zigzagDocument()
    let primitive = document.imported(indexedPrimitive(document.addIndices([0, 1, 2, 3, 3, 4, 4, 5, 6, 7]), 5))
    requireIndices(primitive.indices, [0, 1, 2, 1, 3, 2, 2, 3, 3, 3, 4, 3, 3, 4, 4, 4, 5, 4, 4, 5, 6, 5, 7, 6])
}

// Normals, colors, morph targets and generated tangents of a strip are those of its list.
#test
{
    var document = zigzagDocument()
    var normals, texCoords, offsets: Array!{f32}
    for vertex in ZigzagCount
    {
        normals.add([0_f32, 0, 1])
        texCoords.add([cast(f32, vertex) / 7, vertex % 2 ? 0.0_f32 : 1])
        offsets.add([0_f32, 0, cast(f32, vertex)])
    }

    let normal        = document.addFloats(normals.toSlice(), 3)
    let texCoord      = document.addFloats(texCoords.toSlice(), 2)
    let offset        = document.addFloats(offsets.toSlice(), 3)
    let strip         = document.addIndices(ZigzagStrip)
    let list          = document.addIndices(ZigzagList)
    let white: [4] u8 = [128, 128, 255, 255]
    let png           = expect Pixel.Image.create(1, 1, .RGBA8, white).encodeToBytes("normal.png")
    document.materials = Format.toString(#raw """
        "materials": [{"normalTexture": {"index": 0}}], "textures": [{"source": 0}],
        "images": [{"uri": "data:image/png;base64,%"}],
        """, Base64.encode(png.toSlice()))

    const Primitive = #raw """{"attributes": {"POSITION": 0, "NORMAL": %, "TEXCOORD_0": %, "COLOR_0": %}, "targets": [{"POSITION": %}], "material": 0, "indices": %, "mode": %}"""
    let actual   = document.imported(Format.toString(Primitive, normal, texCoord, offset, offset, strip, 5))
    let expected = document.imported(Format.toString(Primitive, normal, texCoord, offset, offset, list, 4))
    Swag.require(not expected.tangents.isEmpty() and expected.targets.count == 1 and actual.targets.count == 1)
    requireEqual(actual.indices, expected.indices)
    requireEqual(actual.positions, expected.positions)
    requireEqual(actual.normals, expected.normals)
    requireEqual(actual.tangents, expected.tangents)
    requireEqual(actual.colors, expected.colors)
    requireEqual(actual.texCoordSets[0], expected.texCoordSets[0])
    requireEqual(actual.targets[0].positions, expected.targets[0].positions)
}

// Points and lines become marks, an unknown topology is refused.
#test
{
    var document = zigzagDocument()
    let strip    = document.addIndices(ZigzagStrip)
    for mode in 4_u32
    {
        let scene = expect Scene.decode(document.json(indexedPrimitive(strip, mode)), "")
        Swag.require(scene.meshes.count == 1 and scene.meshes[0].primitives.isEmpty())
    }

    Swag.require(decodeFailure(document.json(indexedPrimitive(strip, 7))) == "glTF mesh 0 primitive 0 has the unknown mode 7")
    Swag.require(decodeFailure(document.json(indexedPrimitive(strip, Swag.U32.Max))) == "glTF mesh 0 primitive 0 has the unknown mode 4294967295")
}

// A strip or a fan needs three vertices; one without any vertex adds no primitive, like a list.
#test
{
    var document = zigzagDocument()
    let one      = document.addIndices([0])
    let two      = document.addIndices([0, 1])
    let none     = document.addFloats([], 3)
    for mode in [5_u32, 6]
    {
        Swag.require(decodeFailure(document.json(indexedPrimitive(one, mode))) ==
                     "glTF mesh 0 primitive 0 has 1 vertices, but a triangle strip or fan needs at least 3")
        Swag.require(decodeFailure(document.json(indexedPrimitive(two, mode))) ==
                     "glTF mesh 0 primitive 0 has 2 vertices, but a triangle strip or fan needs at least 3")

        let empty = Format.toString(#raw """{"attributes": {"POSITION": %}, "mode": %}""", none, mode)
        let scene = expect Scene.decode(document.json(empty), "")
        Swag.require(scene.meshes[0].primitives.isEmpty())
    }
}

// An index beyond the vertices and the primitive restart value of each index size are refused, the
// latter even when a vertex has that number.
#test
{
    var document = zigzagDocument()
    let outside  = document.addIndices([0, 1, 2, 8])
    Swag.require(decodeFailure(document.json(indexedPrimitive(outside, 5))) ==
                 Format.toString("glTF accessor % holds the index 8 beyond the 8 vertices of mesh 0 primitive 0", outside))

    let restarts: [3] struct {size, value: u32} = [{1, 0xFF}, {2, 0xFFFF}, {4, 0xFFFFFFFF}]
    for restart in restarts
    {
        let accessor = document.addIndices([0, 1, 2, restart.value, 3, 4, 5], restart.size)
        for mode in [5_u32, 6]
        {
            Swag.require(decodeFailure(document.json(indexedPrimitive(accessor, mode))) ==
                         Format.toString("glTF accessor % holds the primitive restart index %, which glTF does not accept", accessor, restart.value))
        }
    }

    var values: Array!{f32}
    values.resize(256 * 3)
    let many     = document.addFloats(values.toSlice(), 3)
    let accessor = document.addIndices([0, 1, 2, 255, 3, 4], 1)
    let strip    = Format.toString(#raw """{"attributes": {"POSITION": %}, "indices": %, "mode": 5}""", many, accessor)
    Swag.require(decodeFailure(document.json(strip)) ==
                 Format.toString("glTF accessor % holds the primitive restart index 255, which glTF does not accept", accessor))
}

// The limit bounds the indices of the list, over all primitives, and a hostile count neither
// overflows it nor allocates.
#test
{
    var document = zigzagDocument()
    let strip    = indexedPrimitive(document.addIndices(ZigzagStrip), 5)
    let twice    = Format.toString("%, %", strip, strip)
    Swag.require((expect Scene.decode(document.json(twice), "", null, {maxIndices: 36})).triangleCount() == 12)
    Swag.require(decodeFailure(document.json(twice), {maxIndices: 35}) == "glTF scene exceeds the limit of 35 indices")
    Swag.require(decodeFailure(document.json(strip), {maxIndices: 17}) == "glTF scene exceeds the limit of 17 indices")

    let huge = document.accessorCount
    document.accessors += #raw """, {"componentType": 5123, "count": 18446744073709551615, "type": "SCALAR"}"""
    Swag.require(decodeFailure(document.json(indexedPrimitive(huge, 5))) == "glTF scene exceeds the limit of 4294967295 indices")

    // Zeros without a buffer view: a small document that would expand to many indices.
    document.accessors += #raw """, {"componentType": 5121, "count": 1000000, "type": "SCALAR"}"""
    Swag.require(decodeFailure(document.json(indexedPrimitive(huge + 1, 5)), {maxIndices: 2999993}) ==
                 "glTF scene exceeds the limit of 2999993 indices")
}

// Writes `document` with the mesh `primitives` and its buffer in a file of its own, and returns the
// path of the glTF file.
func writeDocument(files: *DocumentFiles, document: TopologyDocument, primitives: string)->String
{
    discard files.write("mesh.bin", document.bytes.toSlice())
    return files.write("mesh.gltf", document.json(primitives, "mesh.bin").toSlice())
}

// A strip or a fan left in its file counts the indices of its list, and decodes to the primitive
// an import reads. The limit and the checks of the count hold there as well.
#test
{
    var files    = documentFiles()
    var document = zigzagDocument()
    let strip    = document.addIndices(ZigzagStrip)
    let two      = document.addIndices([0, 1])
    for mode in [5_u32, 6]
    {
        let plain = Format.toString(#raw """{"attributes": {"POSITION": 0}, "mode": %}""", mode)
        let both  = Format.toString("%, %", indexedPrimitive(strip, mode), plain)
        let path  = writeDocument(ref files, document, both)
        Swag.require(requireDeferredLoad(path) == 2)

        let scene = expect Scene.load(path, {deferMeshBuffers: true, maxIndices: 36})
        Swag.require(scene.meshes[0].primitives[0].deferred.indexCount == 18)
        Swag.require(decodeFailure(document.json(both, "mesh.bin"), {deferMeshBuffers: true, maxIndices: 35}, files.directory) ==
                     "glTF scene exceeds the limit of 35 indices")
        Swag.require(decodeFailure(document.json(indexedPrimitive(two, mode), "mesh.bin"), {deferMeshBuffers: true}, files.directory) ==
                     "glTF mesh 0 primitive 0 has 2 vertices, but a triangle strip or fan needs at least 3")
    }

    // Two topologies over the same bytes are two geometries for the cook.
    let path  = writeDocument(ref files, document, Format.toString("%, %", indexedPrimitive(strip, 5), indexedPrimitive(strip, 6)))
    let scene = expect Scene.load(path, {deferMeshBuffers: true})
    let pair  = ref scene.meshes[0].primitives
    Swag.require(pair[0].deferred.decodeIdentity(0) != pair[1].deferred.decodeIdentity(0))

    // A count whose bytes overflow is refused as the import refuses it.
    let huge = document.accessorCount
    document.accessors += Format.toString(#raw """, {"bufferView": %, "componentType": 5123, "count": 9223372036854775811, "type": "SCALAR"}""", strip)
    Swag.require(decodeFailure(document.json(indexedPrimitive(huge, 5), "mesh.bin"), {deferMeshBuffers: true}, files.directory) ==
                 Format.toString("glTF accessor % reads past the end of buffer view %", huge, strip))
}

// The renderer streams and cooks the rows of a grid stitched in one strip: the full level draws
// every triangle of the list, the empty ones included.
#test
{
    const Cells = 64_u32
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var document:  TopologyDocument
    var positions: Array!{f32}
    for row in Cells + 1
    {
        for column in Cells + 1
        {
            positions.add([cast(f32, column), cast(f32, row), 0])
        }
    }

    var strip: Array!{u32}
    for row in Cells
    {
        let first = row * (Cells + 1)
        if row
        {
            strip.add([strip.back(), first + Cells + 1])
        }

        for column in Cells + 1
        {
            strip.add([first + Cells + 1 + column, first + column])
        }
    }

    discard document.addFloats(positions.toSlice(), 3, #raw """, "min": [0, 0, 0], "max": [64, 64, 0]""")
    let indices = document.addIndices(strip.toSlice())
    let path    = writeDocument(ref files, document, indexedPrimitive(indices, 5))
    var scene   = expect Scene.load(path, {deferMeshBuffers: true})
    let listed  = scene.meshes[0].primitives[0].deferred.indexCount / 3
    Swag.require(listed == strip.count - 2 and listed > 2 * Cells * Cells)

    var world: RenderWorld
    world.extract(ref scene)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    renderer.settings.shadows.enabled = false
    renderer.setMeshLevelFade(0)
    renderer.setMeshLevelError(0)
    expect renderer.upload(ref scene)
    let resident = func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1
    drawMeshesUntil(ref renderer, ref world, camera, target, resident)
    Swag.require(renderer.meshStreamingStats().drawnTriangles == listed)
}

// The binary chunk of a GLB file is read by range: the cube read as a strip and as a fan.
#test
{
    var files = documentFiles()
    var bytes = expect File.readAllBytes(testFixturePath("cube.glb"))
    let mode  = Utf8.indexOf(cast(string, bytes.toSlice()), #raw """"mode": 4""")
    Swag.require(mode != Swag.U64.Max)
    for topology in 5_u8 to 6
    {
        bytes[mode + 8] = cast(u8, '0') + topology
        let path = files.write("cube.glb", bytes.toSlice())
        Swag.require(requireDeferredLoad(path) == 1)
        Swag.require((expect Scene.load(path)).triangleCount() == 34)
    }
}

// A strip compressed as a meshopt index sequence, read at import and from its file.
#test
{
    var files    = documentFiles()
    var document = zigzagDocument()
    let view     = document.accessorCount + 1
    discard document.add(ZigzagMeshopt, 5121, ZigzagMeshopt.count, "SCALAR")
    document.views     += #raw """
        , {"buffer": 0, "byteLength": 16, "extensions": {"EXT_meshopt_compression":
        {"buffer": 0, "byteOffset": 96, "byteLength": 13, "byteStride": 2, "count": 8, "mode": "INDICES"}}}
        """
    document.accessors += Format.toString(#raw """, {"bufferView": %, "componentType": 5123, "count": 8, "type": "SCALAR"}""", view)

    let strip = indexedPrimitive(view, 5)
    requireIndices(document.imported(strip).indices, ZigzagList)
    Swag.require(requireDeferredLoad(writeDocument(ref files, document, strip)) == 1)
}

// Returns a document over the Draco pyramid, of 5 vertices and 6 triangles, whose accessors
// declare `vertexCount` positions and `indexCount` indices.
func dracoDocument(vertexCount, indexCount: u64)->TopologyDocument
{
    var result: #returntype
    let bytes = expect File.readAllBytes(testFixturePath("draco-cube.drc"))
    result.bytes.add(bytes.toSlice())
    result.views     = Format.toString(#raw """{"buffer": 0, "byteLength": %}""", bytes.count)
    result.accessors = Format.toString(#raw """
        {"componentType": 5126, "count": %, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 1]},
        {"componentType": 5123, "count": %, "type": "SCALAR"}
        """, vertexCount, indexCount)
    return result
}

// Returns the Draco primitive of `dracoDocument` with topology `mode`.
func dracoPrimitive(mode: u32)->String
{
    let mesh = expect Draco.decode(expect File.readAllBytes(testFixturePath("draco-cube.drc")).toSlice())
    for attribute in mesh.attributes where attribute.type == .Position
    {
        return Format.toString(#raw """
            {"attributes": {"POSITION": 0}, "indices": 1, "mode": %,
            "extensions": {"KHR_draco_mesh_compression": {"bufferView": 0, "attributes": {"POSITION": %}}}}
            """, mode, attribute.uniqueId)
    }

    Swag.require(false, "the Draco fixture has no positions")
    return {}
}

// Draco stores triangles: those of a primitive declared as a strip are not expanded again, and are
// read at import, their number being known only once decoded. The extension does not take fans.
#test
{
    var files    = documentFiles()
    let expected = dracoDocument(5, 18).imported(dracoPrimitive(4))
    Swag.require(expected.triangleCount() == 6)
    Swag.require(requireDeferredLoad(writeDocument(ref files, dracoDocument(5, 18), dracoPrimitive(4))) == 1)

    // The strip of the accessor holds the six triangles alone, or stitches too.
    for count in [8_u64, 11, 18]
    {
        let strip = dracoDocument(5, count)
        requireEqual(strip.imported(dracoPrimitive(5)).indices, expected.indices)
        Swag.require(requireDeferredLoad(writeDocument(ref files, strip, dracoPrimitive(5))) == 0)
    }

    Swag.require(decodeFailure(dracoDocument(5, 7).json(dracoPrimitive(5))) ==
                 "glTF mesh 0 primitive 0 decompresses to 6 triangles, more than a strip of 7 vertices holds")
    Swag.require(decodeFailure(dracoDocument(5, 0).json(dracoPrimitive(5))) ==
                 "glTF mesh 0 primitive 0 decompresses to 6 triangles, more than a strip of 0 vertices holds")
    Swag.require(decodeFailure(dracoDocument(5, 8).json(dracoPrimitive(4))) ==
                 "glTF mesh 0 primitive 0 decompresses to 18 indices instead of 8")
    Swag.require(decodeFailure(dracoDocument(5, 8).json(dracoPrimitive(5)), {maxIndices: 17}) == "glTF scene exceeds the limit of 17 indices")
    Swag.require(decodeFailure(dracoDocument(5, 8).json(dracoPrimitive(6))) ==
                 "glTF mesh 0 primitive 0 is not a triangle list or strip, which KHR_draco_mesh_compression needs")

    // The counts a deferred list declares are bounded before its bytes are read.
    let hostile = dracoDocument(Swag.U64.Max, 18).json(dracoPrimitive(4), "mesh.bin")
    Swag.require(decodeFailure(hostile, {deferMeshBuffers: true, maxVertices: 100}, files.directory) == "glTF scene exceeds the limit of 100 vertices")
}

// Points, lines, line loops and line strips become points and segments beside the triangles, with or
// without indices, whether the triangles are read at import or left in their file.
#test
{
    var files    = documentFiles()
    let document = zigzagDocument()
    var mixed    = String.from(#raw """{"attributes": {"POSITION": 0}, "mode": 5}""")
    for mode in 4
    {
        mixed += Format.toString(#raw """, {"attributes": {"POSITION": 0}, "mode": %}""", mode)
    }

    let path = writeDocument(ref files, document, mixed)
    for deferred in [false, true]
    {
        let scene = expect Scene.load(path, {deferMeshBuffers: deferred})
        let mesh  = ref scene.meshes[0]
        Swag.require(mesh.primitives.count == 1 and mesh.marks.count == 4 and scene.skippedPrimitives == 0)
        Swag.require(mesh.marks[0].kind == .Points and mesh.marks[0].count() == 8)
        Swag.require(mesh.marks[1].kind == .Lines and mesh.marks[1].count() == 4)
        Swag.require(mesh.marks[2].kind == .Lines and
                     mesh.marks[2].count() == 8 and
                     mesh.marks[2].indices[14] == 7 and
                     mesh.marks[2].indices[15] == 0)
        Swag.require(mesh.marks[3].kind == .Lines and mesh.marks[3].count() == 7)
        for marks in mesh.marks
        {
            Swag.require(marks.positions.count == 8 and
                         marks.positions[7] == Vector3{3.5, 0, 0} and
                         marks.material == NoMaterial)
        }
    }

    var indexed  = zigzagDocument()
    let accessor = indexed.addIndices([5, 1, 1, 3], 2)
    let strip    = expect Scene.decode(indexed.json(indexedPrimitive(accessor, 3)), "")
    Swag.require(strip.meshes[0].primitives.isEmpty())
    requireIndices(strip.meshes[0].marks[0].indices, [5, 1, 1, 1, 1, 3])
    let bounds = strip.meshes[0].bounds()
    Swag.require(bounds.min == Vector3.Zero and bounds.max == Vector3{3.5, 1, 0})

    // Indices are checked, whole segments are needed, and the limits hold.
    let wild = indexed.addIndices([5, 9], 2)
    Swag.require(decodeFailure(indexed.json(indexedPrimitive(wild, 1))) == "glTF accessor 2 holds the index 9 beyond the 8 vertices of mesh 0 primitive 0")
    let odd = indexed.addIndices([5, 1, 2], 2)
    Swag.require(decodeFailure(indexed.json(indexedPrimitive(odd, 1))) == "glTF mesh 0 primitive 0 has 3 vertices, which do not make whole lines")
    Swag.require(decodeFailure(indexed.json(indexedPrimitive(accessor, 3)), {maxIndices: 5}) == "glTF scene exceeds the limit of 5 indices")
}

// A document of one point with one morph target, with mesh weights, node weights and a weight
// clip, `meshWeights` and `nodeWeights` being the members that declare them.
func morphedPoint(meshWeights, nodeWeights: string, keys: u32 = 2)->String
{
    var result: String = #raw """
        {"asset": {"version": "2.0"},
        "buffers": [{"uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgD8AAAAA", "byteLength": 36}],
        "bufferViews": [{"buffer": 0, "byteLength": 36}],
        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 1, "type": "VEC3"},
        {"bufferView": 0, "byteOffset": 24, "componentType": 5126, "count": 2, "type": "SCALAR"},
        {"bufferView": 0, "byteOffset": 24, "componentType": 5126, "count": KEYS, "type": "SCALAR"}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "mode": 0, "targets": [{"POSITION": 0}]}]MESH}],
        "nodes": [{"mesh": 0NODE}],
        "animations": [{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "weights"}}]}]}
        """
    result.replace("KEYS", Format.toString("%", keys))
    result.replace("MESH", meshWeights)
    result.replace("NODE", nodeWeights)
    return result
}

// Points and lines are not morphed: their weights are checked against the targets, then ignored
// and reported.
#[Swag.TestTag("gltf.mark-targets")]
#test
{
    let scene = expect Scene.decode(morphedPoint(#raw """, "weights": [0]""", #raw """, "weights": [1]"""), "")
    Swag.require(scene.meshes[0].marks.count == 1 and scene.meshes[0].weights.isEmpty())
    Swag.require(scene.nodes[0].weights.isEmpty())
    Swag.require(scene.animations.count == 1 and scene.animations[0].channels.isEmpty())
    Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "morph targets of points and lines")

    Swag.require(decodeFailure(morphedPoint(#raw """, "weights": [0, 0]""", "")) == "glTF mesh 0 has 2 default weights for 1 morph targets")
    Swag.require(decodeFailure(morphedPoint("", #raw """, "weights": [0, 0]""")) == "glTF node 0 has 2 morph weights for 1 morph targets")
    Swag.require(decodeFailure(morphedPoint("", "", 1)) == "glTF animation 0 channel 0 has 1 output values for 2 keyframes")
}

// A Draco primitive without an index accessor keeps the connectivity of its compressed mesh, never
// its points in storage order, and is read at import.
#[Swag.TestTag("gltf.draco-unindexed")]
#test
{
    var files    = documentFiles()
    let expected = dracoDocument(5, 18).imported(dracoPrimitive(4))
    for mode in [4_u32, 5]
    {
        var primitive: String = dracoPrimitive(mode)
        primitive.replace(#raw """ "indices": 1,""", "")
        requireEqual(dracoDocument(5, 18).imported(primitive).indices, expected.indices)
        Swag.require(requireDeferredLoad(writeDocument(ref files, dracoDocument(5, 18), primitive)) == 0)
    }
}
