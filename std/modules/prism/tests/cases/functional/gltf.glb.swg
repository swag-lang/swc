#global private

using Core, Core.Math

// GLB identifiers, as little-endian words.
const Magic    = 0x46546C67_u32
const JsonKind = 0x4E4F534A_u32
const BinKind  = 0x004E4942_u32

// A triangle whose positions are buffer 0, which has no URI and is the GLB binary chunk.
const TriangleJson = #raw """
    {"asset": {"version": "2.0"}, "buffers": [{"byteLength": 36}],
    "bufferViews": [{"buffer": 0, "byteLength": 36}],
    "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
    "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}], "nodes": [{"mesh": 0}]}
    """

// Appends `value` to `bytes`, least significant byte first.
func appendU32(bytes: *Array!{u8}, value: u32)
{
    for index in 4
    {
        bytes.add(Math.byteAt(value, index))
    }
}

// Appends a chunk of `kind` holding `data` to `bytes`, declaring `declared` bytes when it is not
// zero, the size of `data` otherwise.
func appendChunk(bytes: *Array!{u8}, kind: u32, data: [..] const u8, declared = 0_u32)
{
    appendU32(bytes, declared != 0 ? declared : cast(u32, data.count))
    appendU32(bytes, kind)
    bytes.add(data)
}

// Returns a GLB container of `version` with the chunks `chunks`, whose header declares
// `declared` bytes when it is not zero, the real size otherwise.
func container(chunks: [..] const u8, version = 2_u32, declared = 0_u32)->Array!{u8}
{
    var result: #returntype
    appendU32(ref result, Magic)
    appendU32(ref result, version)
    appendU32(ref result, declared != 0 ? declared : cast(u32, 12 + chunks.count))
    result.add(chunks)
    return result
}

// Returns the binary chunk of the triangle: three float corners.
func trianglePositions()->Array!{u8}
{
    var result:  #returntype
    let corners: [9] f32 = [0, 0, 0, 1, 0, 0, 0, 1, 0]
    for value in corners
    {
        appendU32(ref result, cast #bit(u32, value))
    }

    return result
}

// The binary chunk is found after chunks of unknown types, which are skipped.
#test
{
    var chunks: Array!{u8}
    appendChunk(ref chunks, JsonKind, TriangleJson)
    let unknown: [4] u8 = [1, 2, 3, 4]
    appendChunk(ref chunks, 0x12345678, unknown)
    appendChunk(ref chunks, BinKind, trianglePositions().toSlice())

    let bytes = container(chunks.toSlice())
    let scene = expect Scene.decode(bytes.toSlice(), "")
    Swag.require(scene.triangleCount() == 1)
    requireVector(scene.meshes[0].primitives[0].positions[1], {1, 0, 0})
}

// Each malformed container part is reported with where it fails.
#test
{
    var empty: Array!{u8}
    Swag.require(decodeBytesFailure(container(empty.toSlice()).toSlice()) == "GLB file is shorter than its header")

    var json: Array!{u8}
    appendChunk(ref json, JsonKind, TriangleJson)
    let size = 12 + json.count
    Swag.require(decodeBytesFailure(container(json.toSlice(), version: 1).toSlice()) == "GLB version 1 is not supported")
    Swag.require(decodeBytesFailure(container(json.toSlice(), declared: 4000).toSlice()) ==
                 Format.toString("GLB header declares 3.91 KB but the file holds %", Format.byteSize(size)))
    Swag.require(decodeBytesFailure(container(json.toSlice(), declared: 16).toSlice()) ==
                 Format.toString("GLB header declares 16 B but the file holds %", Format.byteSize(size)))

    // The JSON chunk is the only one, so buffer 0 has no data.
    Swag.require(decodeBytesFailure(container(json.toSlice()).toSlice()) == "glTF buffer 0 has no URI and no GLB binary chunk")

    var oversized: Array!{u8}
    appendChunk(ref oversized, JsonKind, TriangleJson, declared: 4000)
    Swag.require(decodeBytesFailure(container(oversized.toSlice()).toSlice()) == "GLB chunk at byte 12 extends past the end of the file")

    var binaryFirst: Array!{u8}
    appendChunk(ref binaryFirst, BinKind, trianglePositions().toSlice())
    Swag.require(decodeBytesFailure(container(binaryFirst.toSlice()).toSlice()) == "GLB file does not start with a JSON chunk")

    // A later chunk that runs past the end is found while looking for the binary chunk.
    var truncated: Array!{u8}
    appendChunk(ref truncated, JsonKind, TriangleJson)
    appendChunk(ref truncated, BinKind, trianglePositions().toSlice(), declared: 4000)
    Swag.require(decodeBytesFailure(container(truncated.toSlice()).toSlice()) ==
                 Format.toString("GLB chunk at byte % extends past the end of the file", size))
}

// A threshold by itself must leave a large GLB payload in the file. The same file
// at the threshold remains eager and its full size still counts against a read limit.
#test
{
    const Payload = 1024_u64 * 1024
    const Limit   = 4096_u64
    let vertices: [9] f32 = [0, 0, 0, 1, 0, 0, 0, 1, 0]
    var binary: Array!{u8}
    binary.resize(Payload)
    Memory.copy(unwrap binary.buffer, vertices.buffer, #sizeof(vertices))
    let json = Format.toString(#raw """
        {"asset":{"version":"2.0"},"buffers":[{"byteLength":%}],
         "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36}],
         "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}],
         "meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],"nodes":[{"mesh":0}],
         "scenes":[{"nodes":[0]}],"scene":0}
        """, Payload)
    let glb = binaryGlb(json, binary.toSlice())
    var files = documentFiles()
    let path = files.write("threshold.glb", glb.toSlice())
    requireError(try Prism.Scene.load(path, {deferExternalAboveBytes: glb.count, maxInputBytes: Limit}))
    let eager = expect Prism.Scene.load(path, {deferExternalAboveBytes: glb.count})
    Swag.require(eager.meshes[0].primitives[0].positions.count == 3)

    let explicit = expect Prism.Scene.load(path, {deferMeshBuffers: true, maxInputBytes: Limit})
    let automatic = expect Prism.Scene.load(path, {deferExternalAboveBytes: glb.count - 1, maxInputBytes: Limit})
    let file = ref automatic.meshes[0].primitives[0].deferred
    Swag.require(file.vertexCount == 3 and file.ranges.count == 1 and file.ranges[0].size == #sizeof(vertices))
    Swag.require(file.identity(0) == explicit.meshes[0].primitives[0].deferred.identity(0))
}


// A GLB whose root fits the cutoff can still use range reads because of external geometry
// and images. Equality with the combined input size keeps the budget for eager loading.
#[Swag.TestTag("gltf.glb-sidecar-threshold")]
#test
{
    var files = documentFiles()
    var binary: Array!{u8}
    binary.resize(1024 * 1024)
    let positions = trianglePositions()
    Memory.copy(unwrap binary.buffer, positions.storage(), positions.count)

    var normals: Array!{u8}
    normals.resize(64 * 1024)
    for vertex in 3
    {
        normals[vertex * 12 + 10] = 0x80
        normals[vertex * 12 + 11] = 0x3F
    }

    let image = expect Pixel.Image.create(1, 1, .RGBA8, [220_u8, 120, 40, 255]).encodeToBytes("albedo.png")
    discard files.write("normals.bin", normals.toSlice())
    discard files.write("albedo.png", image.toSlice())
    let json = Format.toString(#raw """
        {"asset":{"version":"2.0"},"buffers":[{"byteLength":%},{"uri":"normals.bin","byteLength":%}],
        "bufferViews":[{"buffer":0,"byteLength":36},{"buffer":1,"byteLength":36}],
        "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]},
        {"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"}],
        "images":[{"uri":"albedo.png"}],"textures":[{"source":0}],
        "materials":[{"pbrMetallicRoughness":{"baseColorTexture":{"index":0}}}],
        "meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1},"material":0}]}],"nodes":[{"mesh":0}]}
        """, binary.count, normals.count)
    let glb = binaryGlb(json, binary.toSlice())
    let path = files.write("sidecars.glb", glb.toSlice())
    let total = glb.count + normals.count + image.count
    const Limit = 4096_u64

    let explicit = expect Scene.load(path, {deferMeshBuffers: true, deferImageFiles: true, maxInputBytes: Limit})
    let automatic = expect Scene.load(path, {deferExternalAboveBytes: total - 1, maxInputBytes: Limit})
    let automaticFile = ref automatic.meshes[0].primitives[0].deferred
    Swag.require(automaticFile.ranges.count == 2 and automaticFile.ranges[0].size == 36 and automaticFile.ranges[1].size == 36)
    Swag.require(automaticFile.identity(0) == explicit.meshes[0].primitives[0].deferred.identity(0))
    Swag.require(automatic.imageFiles.count == 1 and not automatic.imageFiles[0].path.isEmpty())
    Swag.require(automatic.imageFiles[0].path == explicit.imageFiles[0].path and automatic.imageFiles[0].size == image.count)

    var bytesRead = 0_u64
    let rangeOptions = ImportOptions{documentPath: path, deferExternalAboveBytes: total - 1, maxInputBytes: Limit}
    let storedGlb = glb.toSlice()
    let counted = expect Gltf.loadGlbRanges(glb.count, files.directory, rangeOptions,
        func|storedGlb, ref bytesRead|(offset, destination)->bool
    {
        Swag.require(offset <= storedGlb.count and destination.count <= storedGlb.count - offset)
        bytesRead += destination.count
        Memory.copy(destination.buffer, storedGlb.buffer + offset, destination.count)
        return true
    })
    Swag.require(bytesRead <= Limit)
    Swag.require(counted.meshes[0].primitives[0].deferred.identity(0) == automaticFile.identity(0))

    requireError(try Scene.load(path, {deferExternalAboveBytes: total, maxInputBytes: Limit}),
                 Errors.OverflowError, "file size exceeds the byte limit")
    requireError(try Scene.load(path, {deferExternalAboveBytes: total, maxInputBytes: total - 1}), Errors.OverflowError)
    let eager = expect Scene.load(path, {deferExternalAboveBytes: total, maxInputBytes: total})
    let memory = expect Scene.decode(glb.toSlice(), path, files.directory, {maxInputBytes: total})
    let primitive = ref eager.meshes[0].primitives[0]
    Swag.require(primitive.positions.count == 3 and primitive.normals.count == 3)
    Swag.require(primitive.positions == memory.meshes[0].primitives[0].positions)
    Swag.require(primitive.normals == memory.meshes[0].primitives[0].normals)
    Swag.require(eager.images[0].width == 1 and memory.images[0].width == 1)
    Swag.require(eager.bounds().min == automatic.bounds().min and eager.bounds().max == automatic.bounds().max)
    var ranges: Array!{#type [..] const u8}
    for ref range in automaticFile.ranges
    {
        ranges.add(range.path == path ? positions.toSlice() : normals[until 36])
    }

    let streamed = expect automaticFile.decode(ranges.toSlice())
    Swag.require(streamed.positions == primitive.positions and streamed.normals == primitive.normals)

    var missingJson = String.from(json)
    missingJson.replace("normals.bin", "missing.bin")
    let missingGlb  = binaryGlb(missingJson, binary.toSlice())
    let missingPath = files.write("missing.glb", missingGlb.toSlice())
    let missingOpts = ImportOptions{deferExternalAboveBytes: total + 4096}
    var error: Swag.Error
    discard catch Scene.load(missingPath, missingOpts) into error
    Swag.require(not error.isEmpty())
    let pathError = String.from(Errors.message(error.value()))
    Swag.require(pathError == decodeBytesFailure(missingGlb.toSlice(), missingOpts, files.directory))
}
