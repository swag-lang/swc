#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Reads the ranges of a deferred primitive from their files, decodes the encoded ones, and builds
// the primitive from them, as a renderer that streams it does.
func readDeferred(file: Prism.PrimitiveFile)->Prism.Primitive
{
    var owned: Array!{Array!{u8}}
    for range in file.ranges
    {
        let bytes  = expect File.readAllBytes(range.path.toString())
        let stored = bytes[range.offset until range.offset + range.size]
        if range.isEncoded()
        {
            owned.add(expect range.decode(stored))
        }
        else
        {
            var copy: Array!{u8}
            copy.add(stored)
            owned.add(#move copy)
        }
    }

    var ranges: Array!{[..] const u8}
    for bytes in owned
    {
        ranges.add(bytes.toSlice())
    }

    return expect file.decode(ranges.toSlice())
}

// Requires two arrays to hold the same bytes.
func requireSame!{T}(actual, expected: Array!{T})
{
    Swag.require(actual.count == expected.count)
    if expected.count
    {
        Swag.require(Memory.compare(actual.storage(), expected.storage(), expected.count * #sizeof(T)) == 0)
    }
}

// Requires `deferred`, decoded from its files, to hold the geometry of `expected`, the same
// primitive read at import, and its box to hold every position.
func requireSameGeometry(deferred: Prism.Primitive, expected: Prism.Primitive)
{
    Swag.require(deferred.positions.isEmpty() and deferred.indices.isEmpty())
    Swag.require(deferred.material == expected.material)
    Swag.require(deferred.deferred.indexCount == expected.indices.count)
    Swag.require(deferred.triangleCount() == 0 and deferred.deferred.indexCount / 3 == expected.triangleCount())
    let box = expected.bounds()
    Swag.require(deferred.bounds().min.isEqualEpsilon(box.min, 1e-4) and deferred.bounds().max.isEqualEpsilon(box.max, 1e-4))

    let decoded = readDeferred(deferred.deferred)
    requireSame(decoded.positions, expected.positions)
    requireSame(decoded.normals, expected.normals)
    requireSame(decoded.tangents, expected.tangents)
    requireSame(decoded.colors, expected.colors)
    requireSame(decoded.indices, expected.indices)
    Swag.require(decoded.texCoordSets.count == expected.texCoordSets.count)
    for set, index in expected.texCoordSets
    {
        requireSame(decoded.texCoordSets[index], deref set)
    }
}

// Loads `path` with and without deferred mesh buffers, requires the same scene geometry, and
// returns the number of primitives left in their files.
func requireDeferredLoad(path: string)->u64
{
    let plain    = expect Prism.Scene.load(path)
    let deferred = expect Prism.Scene.load(path, {deferMeshBuffers: true})
    Swag.require(deferred.meshes.count == plain.meshes.count)
    Swag.require(deferred.triangleCount() == plain.triangleCount())
    var result: u64
    for mesh, meshIndex in plain.meshes
    {
        Swag.require(deferred.meshes[meshIndex].primitives.count == mesh.primitives.count)
        for primitive, index in mesh.primitives
        {
            let other = ref deferred.meshes[meshIndex].primitives[index]
            if other.deferred.isEmpty()
            {
                requireSame(other.positions, primitive.positions)
                requireSame(other.indices, primitive.indices)
                continue
            }

            requireSameGeometry(deref other, deref primitive)
            result += 1
        }
    }

    return result
}

// Writes the cube fixture with its buffer in a file of its own, `cube.bin`, after applying the
// replacements `edits` to its JSON, and returns the path of the document.
func writeCube(files: *DocumentFiles, edits: [..] const {pattern: string, replacement: string} = [])->String
{
    const Prefix = "data:application/octet-stream;base64,"
    var json    = expect File.readAllText(testFixturePath("cube.gltf"))
    let start   = Utf8.indexOf(json, Prefix)
    let payload = start + Prefix.count
    let end     = Utf8.indexOf(json, '"', payload)
    let bytes   = expect Base64.decode(json[payload until end])
    discard files.write("cube.bin", bytes.toSlice())
    var document = String.from(json[until start])
    document.append("cube.bin")
    document.append(json[end until json.count])
    for edit in edits
    {
        document.replace(edit.pattern, edit.replacement)
    }

    return files.write("cube.gltf", document.toSlice())
}

// A primitive whose buffer is a file next to its document stays there: one range, the nearby
// views of its accessors merged, a box from the accessor, and the arrays of the plain import
// once decoded. In memory, with its directory, the document defers it as well.
#test
{
    var files = documentFiles()
    let path  = writeCube(ref files)
    Swag.require(requireDeferredLoad(path) == 1)

    let scene = expect Prism.Scene.load(path, {deferMeshBuffers: true})
    let file  = ref scene.meshes[0].primitives[0].deferred
    Swag.require(file.ranges.count == 1 and Path.fileName(file.ranges[0].path) == "cube.bin")
    Swag.require(not file.ranges[0].isEncoded())
    Swag.require(file.vertexCount == 24 and file.indexCount == 36)
    Swag.require(file.bounds.min == Vector3{-1, -1, -1} and file.bounds.max == Vector3{1, 1, 1})
    Swag.require(scene.bounds().min == Vector3{-1, -1, -1})

    let json   = expect File.readAllBytes(path.toString())
    let memory = expect Prism.Scene.decode(json.toSlice(), "", files.directory, {deferMeshBuffers: true})
    Swag.require(not memory.meshes[0].primitives[0].deferred.isEmpty())
}

// Without the box of its positions, or with its buffer in a data URI, a primitive is read at
// import. A material that reads a tangent frame makes the decode generate the tangents the
// import generates.
#test
{
    var files = documentFiles()
    let noBox = writeCube(ref files, [{pattern: "\"min\"", replacement: "\"minimum\""}])
    Swag.require(requireDeferredLoad(noBox) == 0)

    let inline = expect Prism.Scene.load(testFixturePath("cube.gltf"), {deferMeshBuffers: true})
    Swag.require(inline.meshes[0].primitives[0].deferred.isEmpty() and inline.meshes[0].primitives[0].positions.count == 24)

    let white: [4] u8 = [128, 128, 255, 255]
    let png           = expect Pixel.Image.create(1, 1, .RGBA8, white).encodeToBytes("normal.png")
    let texture       = Format.toString("\"textures\": [{\"source\": 0}], \"images\": [{\"uri\": \"data:image/png;base64,%\"}], \"accessors\"", Base64.encode(png.toSlice()))
    let mapped        = writeCube(ref files, [{pattern: "\"doubleSided\": true", replacement: "\"doubleSided\": true, \"normalTexture\": {\"index\": 0}"}, {pattern: "\"accessors\"", replacement: texture}])
    Swag.require(requireDeferredLoad(mapped) == 1)
    let scene = expect Prism.Scene.load(mapped, {deferMeshBuffers: true})
    Swag.require(readDeferred(scene.meshes[0].primitives[0].deferred).tangents.count == 24)
}

// The binary chunk of a GLB file loaded by path is read from the file, at the offset of the
// chunk; given in memory, the document has no file to name, and reads it at import.
#test
{
    let path = testFixturePath("cube.glb")
    Swag.require(requireDeferredLoad(path) == 1)
    let scene = expect Prism.Scene.load(path, {deferMeshBuffers: true})
    let range = ref scene.meshes[0].primitives[0].deferred.ranges[0]
    Swag.require(range.path == path and range.offset > 20)

    let bytes  = expect File.readAllBytes(path.toString())
    let memory = expect Prism.Scene.decode(bytes.toSlice(), "cube.glb", null, {deferMeshBuffers: true})
    Swag.require(memory.meshes[0].primitives[0].deferred.isEmpty())
}

// The same budget that rejects an eager import admits the GLB metadata and keeps its binary
// payload file-backed. Several images share the file and must retain distinct, decodable ranges.
#test
{
    let path   = testFixturePath("khronos/texture-settings-test.glb")
    let budget = 16 * 1024_u64
    var error: Swag.Error
    discard catch Prism.Scene.load(path, {maxInputBytes: budget}) into error
    Swag.require(error.value() is Errors.OverflowError)

    let scene = expect Prism.Scene.load(path, {maxInputBytes: budget, deferMeshBuffers: true, deferImageFiles: true})
    let eager = expect Prism.Scene.load(path)
    Swag.require(scene.triangleCount() == eager.triangleCount())
    Swag.require(not scene.meshes[0].primitives[0].deferred.isEmpty())
    Swag.require(scene.imageFiles.count == 3)

    var file = expect File.open(path, .Open, .Read, .Read)
    var offsets: Array!{u64}
    for image, index in scene.imageFiles
    {
        Swag.require(image.path == path and image.offset > 0 and image.size > 0)
        Swag.require(not offsets.contains(image.offset) and scene.images[index].pixels.isEmpty())
        offsets.add(image.offset)
        var bytes: Array!{u8}
        bytes.resize(image.size)
        Swag.require(expect file.readExactAt(image.offset, bytes.toSlice()))
        let decoded = expect Pixel.Image.decode(bytes.toSlice())
        Swag.require(decoded.pixels.toSlice() == eager.images[index].pixels.toSlice())
    }
}

// Skinned and morphed primitives are read at import; the others of a GLB file are deferred.
#test
{
    Swag.require(requireDeferredLoad(testFixturePath("khronos/rigged-figure.glb")) == 0)
    Swag.require(requireDeferredLoad(testFixturePath("khronos/animated-morph-cube.glb")) == 0)
    Swag.require(requireDeferredLoad(testFixturePath("khronos/vertex-color-test.glb")) > 0)
    Swag.require(requireDeferredLoad(testFixturePath("khronos/texture-coordinate-test.glb")) > 0)
}

// A meshopt primitive reads its compressed views, each decoded once from its own range, to the
// arrays the import decodes.
#test
{
    var files = documentFiles()
    let path  = writeMeshoptCube(ref files)
    Swag.require(requireDeferredLoad(path) > 0)
    let scene = expect Prism.Scene.load(path, {deferMeshBuffers: true})
    var encoded: u64
    for mesh in scene.meshes
    {
        for primitive in mesh.primitives
        {
            for range in primitive.deferred.ranges where range.isEncoded()
            {
                Swag.require(range.key() != 0 and Path.fileName(range.path) == "MeshoptCubeTest.bin")
                encoded += 1
            }
        }
    }

    Swag.require(encoded > 0)
}

// A Draco primitive reads its compressed view as one range, decoded with the primitive into the
// arrays the import decodes.
#test
{
    var files = documentFiles()
    let path  = writeDracoAvocado(ref files)
    Swag.require(requireDeferredLoad(path) == 1)
    let scene = expect Prism.Scene.load(path, {deferMeshBuffers: true})
    Swag.require(scene.meshes[0].primitives[0].deferred.ranges.count == 1)
}
