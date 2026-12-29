#global private

using Core, Core.Math

// A document declaring counts that no byte of input backs. Each must fail with a limit or a
// format error before anything is allocated for it.

// Returns a document of one triangle, whose accessor 0 is a float VEC3 position of `position`
// elements built from zeros, followed by `accessors`, `extra` being more members of the root.
func countDocument(position: u64, primitive: string, accessors: string = "", extra: string = "", node: string = "")->String
{
    var result: String = #raw """
        {"asset": {"version": "2.0"},
        "accessors": [{"componentType": 5126, "count": COUNT, "type": "VEC3"}ACCESSORS],
        "meshes": [{"primitives": [PRIMITIVE]}],
        "nodes": [{"mesh": 0NODE}]EXTRA}
        """
    result.replace("COUNT", Format.toString("%", position))
    result.replace("ACCESSORS", accessors)
    result.replace("PRIMITIVE", primitive)
    result.replace("NODE", node)
    result.replace("EXTRA", extra)
    return result
}

// Returns whether decoding `json` fails on a limit of the import.
func exceedsLimit(json: string, options: ImportOptions = {})->String
{
    var error: Swag.Error
    discard catch Scene.decode(json, "", null, options) into error
    Swag.require(error.value() is Errors.OverflowError)
    return Errors.message(error.value())
}

const Plain = #raw """{"attributes": {"POSITION": 0}}"""

// A zero-filled accessor of a huge count fails, whatever it feeds, under the default options.
#[Swag.TestTag("gltf.declared-counts")]
#test
{
    Swag.require(exceedsLimit(countDocument(1_000_000_000_000, Plain)) == "glTF scene exceeds the limit of 4294967295 vertices")

    // Below the vertex limit, the bytes are what no input justifies.
    Swag.require(Utf8.startsWith(exceedsLimit(countDocument(3_000_000_000, Plain)), "glTF decoded data exceeds the limit of "))

    // A byte size that overflows 64 bits.
    let huge = #raw """, {"componentType": 5126, "count": 18446744073709551615, "type": "MAT4"}"""
    let skin = #raw """, "skins": [{"joints": [0], "inverseBindMatrices": 1}]"""
    Swag.require(Utf8.startsWith(exceedsLimit(countDocument(3, Plain, huge, skin, #raw """, "skin": 0""")), "glTF decoded data exceeds the limit of "))

    // The limits of the host are compared with the declared count, before anything is built.
    Swag.require(exceedsLimit(countDocument(1_000_000, Plain), {maxVertices: 100}) == "glTF scene exceeds the limit of 100 vertices")

    let indices = #raw """, {"componentType": 5125, "count": 3000000000000, "type": "SCALAR"}"""
    Swag.require(exceedsLimit(countDocument(3, #raw """{"attributes": {"POSITION": 0}, "indices": 1}""", indices)) ==
                 "glTF scene exceeds the limit of 4294967295 indices")
}

// Attributes, morph targets and colors of another count than the positions are refused before
// they are built.
#[Swag.TestTag("gltf.declared-counts")]
#test
{
    let many = #raw """, {"componentType": 5126, "count": 1000000000000, "type": "VEC3"}"""
    Swag.require(decodeFailure(countDocument(3, #raw """{"attributes": {"POSITION": 0, "NORMAL": 1}}""", many)) ==
                 "glTF mesh 0 primitive 0 has 1000000000000 NORMAL values for 3 positions")
    Swag.require(decodeFailure(countDocument(3, #raw """{"attributes": {"POSITION": 0, "COLOR_0": 1}}""", many)) ==
                 "glTF mesh 0 primitive 0 has 1000000000000 COLOR_0 values for 3 positions")
    Swag.require(decodeFailure(countDocument(3, #raw """{"attributes": {"POSITION": 0}, "targets": [{"POSITION": 1}]}""", many)) ==
                 "glTF mesh 0 primitive 0 morph target 0 has 1000000000000 POSITION values for 3 positions")
}

// Sparse accessors, animation samplers and instances are checked the same way.
#[Swag.TestTag("gltf.declared-counts")]
#test
{
    let sparse = #raw """, {"componentType": 5126, "count": 1000000000000, "type": "SCALAR", "sparse": {"count": 1, "indices": {"bufferView": 0, "componentType": 5121}, "values": {"bufferView": 0}}}"""
    let skin = #raw """, "skins": [{"joints": [0], "inverseBindMatrices": 1}]"""
    Swag.require(Utf8.startsWith(exceedsLimit(countDocument(3, Plain, sparse, skin, #raw """, "skin": 0""")), "glTF decoded data exceeds the limit of "))

    let times = #raw """, {"componentType": 5126, "count": 1000000000000, "type": "SCALAR"}, {"componentType": 5126, "count": 3, "type": "VEC3"}"""
    let animation = #raw """, "animations": [{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "translation"}}]}]"""
    Swag.require(Utf8.startsWith(exceedsLimit(countDocument(3, Plain, times, animation)), "glTF decoded data exceeds the limit of "))

    let values = #raw """, {"componentType": 5126, "count": 1, "type": "SCALAR"}, {"componentType": 5126, "count": 1000000000000, "type": "VEC3"}"""
    Swag.require(decodeFailure(countDocument(3, Plain, values, animation)) ==
                 "glTF animation 0 channel 0 has 1000000000000 output values for 1 keyframes")

    let placements = #raw """, {"componentType": 5126, "count": 1000000000000, "type": "VEC3"}"""
    let instanced  = #raw """, "extensions": {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": 1}}}"""
    Swag.require(exceedsLimit(countDocument(3, Plain, placements, "", instanced)) == "glTF scene exceeds the limit of 4294967295 instances")
    Swag.require(exceedsLimit(countDocument(3, Plain, placements, "", instanced), {maxInstances: 10}) == "glTF scene exceeds the limit of 10 instances")

    let billions = #raw """, {"componentType": 5126, "count": 3000000000, "type": "VEC3"}"""
    Swag.require(Utf8.startsWith(exceedsLimit(countDocument(3, Plain, billions, "", instanced)), "glTF decoded data exceeds the limit of "))
}

// An accessor built from zeros is read as often as the document names it, and each use counts.
#[Swag.TestTag("gltf.declared-counts")]
#test
{
    let once  = countDocument(3000, Plain)
    let twice = countDocument(3000, #raw """{"attributes": {"POSITION": 0}}, {"attributes": {"POSITION": 0}}""")
    let budget = twice.count + 36000
    let scene = expect Scene.decode(once, "", null, {maxInputBytes: budget})
    Swag.require(scene.meshes[0].primitives[0].positions.count == 3000)
    Swag.require(exceedsLimit(twice, {maxInputBytes: budget}) == Format.toString("glTF decoded data exceeds the limit of % bytes", budget))
}

// Returns a document whose only buffer view is compressed, of `count` elements of 12 bytes.
func compressedDocument(count: u64, bytes: u64)->String
{
    var result: String = #raw """
        {"asset": {"version": "2.0"}, "extensionsUsed": ["KHR_meshopt_compression"], "extensionsRequired": ["KHR_meshopt_compression"],
        "buffers": [{"uri": "data:application/octet-stream;base64,oAAAAAA=", "byteLength": 5},
        {"byteLength": BYTES, "extensions": {"KHR_meshopt_compression": {"fallback": true}}}],
        "bufferViews": [{"buffer": 1, "byteLength": BYTES,
        "extensions": {"KHR_meshopt_compression": {"buffer": 0, "byteLength": 5, "byteStride": 12, "count": COUNT, "mode": "ATTRIBUTES"}}}],
        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}], "nodes": [{"mesh": 0}]}
        """
    result.replace("BYTES", Format.toString("%", bytes))
    result.replace("COUNT", Format.toString("%", count))
    return result
}

// The declared count of a compressed view is compared with the input and with its stream before
// the decoded view is allocated.
#[Swag.TestTag("gltf.declared-counts")]
#test
{
    Swag.require(Utf8.startsWith(exceedsLimit(compressedDocument(1_000_000_000_000, 12_000_000_000_000)),
                                 "glTF decoded data exceeds the limit of "))

    let failure = decodeFailure(compressedDocument(10_000_000, 120_000_000))
    Swag.require(Utf8.contains(failure, "meshopt stream is too short for its element count"))

    var error: Swag.Error
    let source: [5] u8 = [0xA0, 0, 0, 0, 0]
    discard catch Meshopt.decode(source, {mode: .Attributes, count: 1_000_000_000_000, byteStride: 12}) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// Deferred primitives are read only when streamed: a buffer file shorter than declared, and a
// compressed view larger than its stream can justify, fail at import.
#[Swag.TestTag("gltf.declared-counts")]
#test
{
    var files = documentFiles()
    var bytes: [36] u8
    discard files.write("short.bin", bytes)
    var document: String = #raw """
        {"asset": {"version": "2.0"}, "buffers": [{"uri": "short.bin", "byteLength": 1200000000}],
        "bufferViews": [{"buffer": 0, "byteLength": 1200000000}],
        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 100000000, "type": "VEC3", "min": [0,0,0], "max": [1,1,0]}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "mode": 0}]}], "nodes": [{"mesh": 0}]}
        """
    document.replace(", \"mode\": 0", "")
    document.replace("100000000,", "99999999,")
    var path = files.write("short.gltf", cast([..] const u8, document.toString()))
    var error: Swag.Error
    discard catch Scene.load(path, {deferMeshBuffers: true}) into error
    Swag.require(Errors.message(error.value()) == "glTF buffer 0 declares 1200000000 bytes but holds 36")

    var compressed = compressedDocument(1_000_000_000, 12_000_000_000)
    compressed.replace("data:application/octet-stream;base64,oAAAAAA=", "stream.bin")
    compressed.replace("\"count\": 3, \"type\": \"VEC3\"", "\"count\": 999999999, \"type\": \"VEC3\", \"min\": [0,0,0], \"max\": [1,1,0]")
    let stream: [5] u8 = [0xA0, 0, 0, 0, 0]
    discard files.write("stream.bin", stream)
    path = files.write("compressed.gltf", cast([..] const u8, compressed.toString()))
    error = {}
    discard catch Scene.load(path, {deferMeshBuffers: true}) into error
    Swag.require(Utf8.startsWith(Errors.message(error.value()), "glTF decoded data exceeds the limit of "))
}

// Returns the header of a sequential Draco mesh that claims `faces` triangles over `points`
// points, followed by the bytes those faces need at least.
func claimingDracoStream(faces, points: u32)->Array!{u8}
{
    var result: #returntype
    result.add([68_u8, 82, 65, 67, 79, 2, 2, 1, 0, 0, 0])
    for value in [faces, points]
    {
        var rest = value
        while rest >= 128
        {
            result.add(cast(u8, rest & 127) | 128)
            rest >>= 7
        }

        result.add(cast(u8, rest))
    }

    for _ in cast(u64, faces) * 3 + 1
    {
        result.add(1)
    }

    return result
}

// Returns a document of one Draco primitive of 3 vertices and 1 triangle over `stream`.
func claimingDracoDocument(stream: Array!{u8})->String
{
    var result: String = #raw """
        {"asset": {"version": "2.0"}, "extensionsUsed": ["KHR_draco_mesh_compression"], "extensionsRequired": ["KHR_draco_mesh_compression"],
        "buffers": [{"uri": "data:application/octet-stream;base64,BUFFER", "byteLength": SIZE}],
        "bufferViews": [{"buffer": 0, "byteLength": SIZE}],
        "accessors": [{"componentType": 5126, "count": 3, "type": "VEC3"}, {"componentType": 5123, "count": 3, "type": "SCALAR"}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1,
        "extensions": {"KHR_draco_mesh_compression": {"bufferView": 0, "attributes": {"POSITION": 0}}}}]}],
        "nodes": [{"mesh": 0}]}
        """
    result.replace("BUFFER", Base64.encode(stream.toSlice()))
    result.replace("SIZE", Format.toString("%", stream.count))
    return result
}

// A Draco stream is compared with the limits of the import and with its accessors before the
// decode allocates.
#[Swag.TestTag("gltf.draco-limits")]
#test
{
    const Failure = "glTF mesh 0 primitive 0 cannot be decompressed: Draco mesh is larger than its limits allow"

    // More points than the accessors justify, or than the host allows.
    Swag.require(Utf8.startsWith(exceedsLimit(claimingDracoDocument(claimingDracoStream(1, 16_000_000))), Failure))
    Swag.require(Utf8.startsWith(exceedsLimit(claimingDracoDocument(claimingDracoStream(1, 70_000)), {maxVertices: 100}), Failure))

    // More triangles.
    Swag.require(Utf8.startsWith(exceedsLimit(claimingDracoDocument(claimingDracoStream(70_000, 3))), Failure))
    Swag.require(Utf8.startsWith(exceedsLimit(claimingDracoDocument(claimingDracoStream(70_000, 3)), {maxIndices: 30}), Failure))

    // More bytes: the triangles alone need more than the input limit leaves.
    let large = claimingDracoDocument(claimingDracoStream(1000, 3))
    Swag.require(Utf8.contains(exceedsLimit(large, {maxInputBytes: large.count + 4000}), "Draco mesh needs more memory than its limits allow"))
}
