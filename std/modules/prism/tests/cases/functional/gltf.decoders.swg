#global private

using Core, Core.Math

// Decoders registered for compressed buffer views, texture sources and compressed primitives.
// Each decoder here stands for a real codec with a trivial transform, so the tests check the
// importer's side of the contract: selection by extension, fallbacks and validation.

// The 36 bytes of three float positions: `(0, 0, 0)`, `(1, 0, 0)` and `(0, 1, 0)`.
const DecoderTrianglePositions = "AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"

// "Decompresses" a meshopt view by inverting every byte.
struct InvertingViewDecoder {}

impl Gltf.IBufferViewDecoder for InvertingViewDecoder
{
    mtd impl extension()->string => "EXT_meshopt_compression"

    mtd impl decodeView(source: [..] const u8, view: Gltf.CompressedView)->Array!{u8} fail
    {
        Swag.require(view.byteStride == 12 and view.count == 3 and view.mode == "ATTRIBUTES")
        var result: #returntype
        for value in source
        {
            result.add(~value)
        }

        return result
    }
}

// A compressed position view backed by a fallback buffer without data. The built-in meshopt
// decoder rejects the inverted bytes; a registered decoder replaces it.
#test
{
    var inverted = expect Base64.decode(DecoderTrianglePositions)
    for ref value in inverted
    {
        deref value = ~deref value
    }

    var json: String = #raw """
        {"asset": {"version": "2.0"}, "extensionsUsed": ["EXT_meshopt_compression"], "extensionsRequired": ["EXT_meshopt_compression"],
        "buffers": [{"uri": "data:application/octet-stream;base64,BUFFER", "byteLength": 36},
        {"byteLength": 36, "extensions": {"EXT_meshopt_compression": {"fallback": true}}}],
        "bufferViews": [{"buffer": 1, "byteLength": 36, "byteStride": 12,
        "extensions": {"EXT_meshopt_compression": {"buffer": 0, "byteLength": 36, "byteStride": 12, "count": 3, "mode": "ATTRIBUTES"}}}],
        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
        "nodes": [{"mesh": 0}]}
        """
    json.replace("BUFFER", Base64.encode(inverted.toSlice()))
    let failure = decodeFailure(json)
    Swag.require(failure.startsWith("glTF buffer view 0 cannot be decompressed: "))
    Swag.require(Utf8.contains(failure, "MeshoptViewDecoder, compatibility 1"))

    Gltf.registerDecoder!{InvertingViewDecoder}()
    defer Gltf.unregisterDecoder!{InvertingViewDecoder}()
    let scene = expect Scene.decode(json, "")
    requireVector(scene.meshes[0].primitives[0].positions[1], {1, 0, 0})
    requireVector(scene.meshes[0].primitives[0].positions[2], {0, 1, 0})
}

// Decodes any `KHR_texture_basisu` image to a 3x1 white image.
struct WhiteImageDecoder {}

impl Gltf.IImageDecoder for WhiteImageDecoder
{
    mtd impl extension()->string => "KHR_texture_basisu"

    mtd impl decodeImage(_: [..] const u8, mimeType: string, _: Pixel.DecodeOptions)->Pixel.Image fail
    {
        Swag.require(mimeType == "image/ktx2")
        let white: [12] u8 = [255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255]
        return Pixel.Image.create(3, 1, .RGBA8, white)
    }
}

// A KTX2 texture source is read by [[Pixel.Image.decode]] without a registered decoder, and by
// the registered decoder that replaces it.
#test
{
    let red:  [8] u8 = [255, 0, 0, 255, 255, 0, 0, 255]
    let ktx2         = expect Pixel.Image.create(2, 1, .RGBA8, red).encodeToBytes("red.ktx2")
    var json: String = #raw """
        {"asset": {"version": "2.0"}, "extensionsUsed": ["KHR_texture_basisu"], "extensionsRequired": ["KHR_texture_basisu"],
        "buffers": [{"uri": "data:application/octet-stream;base64,BUFFER", "byteLength": SIZE}],
        "bufferViews": [{"buffer": 0, "byteLength": SIZE}],
        "images": [{"bufferView": 0, "mimeType": "image/ktx2"}],
        "textures": [{"extensions": {"KHR_texture_basisu": {"source": 0}}}],
        "materials": [{"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}}]}
        """
    json.replace("BUFFER", Base64.encode(ktx2.toSlice()))
    json.replace("SIZE", Format.toString("%", ktx2.count))

    let builtin = expect Scene.decode(json, "")
    Swag.require(builtin.ignoredExtensions.isEmpty())
    Swag.require(builtin.imageOf(builtin.materials[0].texture(.BaseColor)) == 0)
    Swag.require(builtin.images[0].width == 2 and builtin.images[0].height == 1)

    Gltf.registerDecoder!{WhiteImageDecoder}()
    defer Gltf.unregisterDecoder!{WhiteImageDecoder}()
    let decoded = expect Scene.decode(json, "")
    Swag.require(decoded.ignoredExtensions.isEmpty())
    Swag.require(decoded.imageOf(decoded.materials[0].texture(.BaseColor)) == 0)
    Swag.require(decoded.images[0].width == 3 and decoded.images[0].height == 1)
}

// "Decompresses" a Draco primitive to one triangle, whatever its bytes.
struct TriangleDecoder {}

impl Gltf.IPrimitiveDecoder for TriangleDecoder
{
    mtd impl extension()->string => "KHR_draco_mesh_compression"

    mtd impl decodePrimitive(_: [..] const u8, requests: [..] const Gltf.AttributeRequest)->Gltf.DecodedPrimitive fail
    {
        Swag.require(requests.count == 1)
        Swag.require(requests[0].id == 7 and
                     requests[0].components == 3 and
                     requests[0].componentType == 5126 and
                     requests[0].count == 3)

        var result: #returntype
        result.indices.add([0_u32, 1, 2])
        result.attributes.add(expect Base64.decode(DecoderTrianglePositions))
        return result
    }
}

// A compressed primitive fills accessors that have no buffer view. The built-in Draco decoder
// rejects bytes that are not a Draco stream; a registered decoder replaces it.
#test
{
    let json = #raw """
        {"asset": {"version": "2.0"}, "extensionsUsed": ["KHR_draco_mesh_compression"], "extensionsRequired": ["KHR_draco_mesh_compression"],
        "buffers": [{"uri": "data:application/octet-stream;base64,AAAA", "byteLength": 3}],
        "bufferViews": [{"buffer": 0, "byteLength": 3}],
        "accessors": [{"componentType": 5126, "count": 3, "type": "VEC3"}, {"componentType": 5123, "count": 3, "type": "SCALAR"}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1,
        "extensions": {"KHR_draco_mesh_compression": {"bufferView": 0, "attributes": {"POSITION": 7}}}}]}],
        "nodes": [{"mesh": 0}]}
        """
    let failure = decodeFailure(json)
    Swag.require(failure.startsWith("glTF mesh 0 primitive 0 cannot be decompressed: "))
    Swag.require(Utf8.contains(failure, "GltfDecoder, compatibility 1"))

    Gltf.registerDecoder!{TriangleDecoder}()
    defer Gltf.unregisterDecoder!{TriangleDecoder}()
    let scene     = expect Scene.decode(json, "")
    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(primitive.indices.count == 3 and primitive.indices[2] == 2)
    requireVector(primitive.positions[1], {1, 0, 0})
}


// A second implementation of Draco returns a different triangle with the same bounds and layout.
struct ShiftedTriangleDecoder {}

impl Gltf.IPrimitiveDecoder for ShiftedTriangleDecoder
{
    mtd impl extension()->string => "KHR_draco_mesh_compression"

    mtd impl decodePrimitive(source: [..] const u8, requests: [..] const Gltf.AttributeRequest)->Gltf.DecodedPrimitive fail
    {
        var original: TriangleDecoder
        let decoder: Gltf.IPrimitiveDecoder = ref original
        var result = try decoder.decodePrimitive(source, requests)
        result.attributes[0][3] = 0x3F     // First position's x changes from 0 to 0.5.
        return #move result
    }
}

// Replacement changes the geometry even when paths, byte digests, bounds and accessors agree.
#[Swag.TestTag("gltf.decoder-cook-separation")]
#test
{
    var files = documentFiles()
    let bytes: [3] u8 = [0, 0, 0]
    discard files.write("triangle.drc", bytes)
    let document = #raw """
        {"asset": {"version": "2.0"}, "extensionsUsed": ["KHR_draco_mesh_compression"], "extensionsRequired": ["KHR_draco_mesh_compression"],
        "buffers": [{"uri": "triangle.drc", "byteLength": 3}], "bufferViews": [{"buffer": 0, "byteLength": 3}],
        "accessors": [{"componentType": 5126, "count": 3, "type": "VEC3", "min": [0,0,0], "max": [1,1,0]},
        {"componentType": 5123, "count": 3, "type": "SCALAR"}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1,
        "extensions": {"KHR_draco_mesh_compression": {"bufferView": 0, "attributes": {"POSITION": 7}}}}]}],
        "nodes": [{"mesh": 0}]}
        """
    let path = files.write("triangle.gltf", cast([..] const u8, document))
    let options = ImportOptions{deferMeshBuffers: true}

    Gltf.registerDecoder!{TriangleDecoder}()
    defer Gltf.unregisterDecoder!{TriangleDecoder}()
    let first = expect Scene.load(path, options)
    let firstFile = ref first.meshes[0].primitives[0].deferred
    Swag.require(not firstFile.isEmpty())

    Gltf.registerDecoder!{ShiftedTriangleDecoder}()
    defer Gltf.unregisterDecoder!{ShiftedTriangleDecoder}()
    let second = expect Scene.load(path, options)
    let secondFile = ref second.meshes[0].primitives[0].deferred
    Swag.require(not secondFile.isEmpty())

    let source: [1] ([..] const u8) = [bytes]
    let original = expect firstFile.decode(source)
    let replaced = expect secondFile.decode(source)
    Swag.require(original.positions[0].x == 0 and replaced.positions[0].x == 0.5)

    for shared in [false, true]
    {
        let directory = Path.combine(files.directory, shared ? "shared" : "local")
        expect Directory.create(directory)
        defer catch Directory.delete(directory, true)
        let tiers: [1] Cook.Tier = [{path: directory.toString(), shared: shared}]
        let config = Cook.CacheOptions{tiers: tiers, copyShared: false, localFreeSpaceReserve: 0}
        var originalKey: Cook.Key
        scope
        {
            var cache: Cook.Cache
            cache.open(config)
            originalKey = expect cache.keyOf(MeshCook.recipe(firstFile, false))
            let cooker = MeshCook{key: originalKey}
            discard cooker.write(MeshCook.cook(ref original), {}, ref cache)
            cache.waitPublications()
        }

        var reopened: Cook.Cache
        reopened.open(config)
        let codec = MeshCook.cooker()
        Swag.require(reopened.lookup(codec, originalKey).isHit())
        let replacedKey = expect reopened.keyOf(MeshCook.recipe(secondFile, false))
        Swag.check(not reopened.lookup(codec, replacedKey).isHit(), "a replacement Draco decoder hit an incompatible geometry pack")
        Swag.check(originalKey != replacedKey)
    }

    Swag.require(firstFile.identity(0) != secondFile.identity(0))

    Gltf.registerDecoder!{ShiftedTriangleDecoder}()
    let replacement = expect Scene.load(path, options)
    let replacementFile = ref replacement.meshes[0].primitives[0].deferred
    var cache: Cook.Cache
    let secondKey = expect cache.keyOf(MeshCook.recipe(secondFile, false))
    let replacementKey = expect cache.keyOf(MeshCook.recipe(replacementFile, false))
    Swag.require(secondKey != replacementKey)
}


// An alternate implementation can change the decoded view without changing its storage.
struct ShiftedViewDecoder {}

impl Gltf.IBufferViewDecoder for ShiftedViewDecoder
{
    mtd impl extension()->string => "EXT_meshopt_compression"

    mtd impl decodeView(source: [..] const u8, view: Gltf.CompressedView)->Array!{u8} fail
    {
        var original: InvertingViewDecoder
        let decoder: Gltf.IBufferViewDecoder = ref original
        var result = try decoder.decodeView(source, view)
        result[3] = 0x3F
        return #move result
    }
}

// Both the shared decoded range and the persistent cook remember the selected meshopt decoder.
#[Swag.TestTag("gltf.decoder-cook-separation")]
#test
{
    var files = documentFiles()
    var stored = expect Base64.decode(DecoderTrianglePositions)
    for ref value in stored
    {
        deref value = ~deref value
    }

    discard files.write("view.bin", stored.toSlice())
    let document = #raw """
        {"asset": {"version": "2.0"}, "extensionsUsed": ["EXT_meshopt_compression"], "extensionsRequired": ["EXT_meshopt_compression"],
        "buffers": [{"uri": "view.bin", "byteLength": 36},
        {"byteLength": 36, "extensions": {"EXT_meshopt_compression": {"fallback": true}}}],
        "bufferViews": [{"buffer": 1, "byteLength": 36, "byteStride": 12,
        "extensions": {"EXT_meshopt_compression": {"buffer": 0, "byteLength": 36, "byteStride": 12, "count": 3, "mode": "ATTRIBUTES"}}}],
        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [0,0,0], "max": [1,1,0]}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}], "nodes": [{"mesh": 0}]}
        """
    let path = files.write("view.gltf", cast([..] const u8, document))
    let options = ImportOptions{deferMeshBuffers: true}

    Gltf.registerDecoder!{InvertingViewDecoder}(1)
    defer Gltf.unregisterDecoder!{InvertingViewDecoder}()
    let first = expect Scene.load(path, options)
    let firstFile = ref first.meshes[0].primitives[0].deferred
    Swag.require(firstFile.ranges.count == 1 and firstFile.ranges[0].isEncoded())
    let firstRange = ref firstFile.ranges[0]

    var cache: Cook.Cache
    let originalKey = expect cache.keyOf(MeshCook.recipe(firstFile, false))
    // Versioned re-registration preserves compatibility even when it takes place after import.
    Gltf.registerDecoder(#typeof(InvertingViewDecoder), 1)
    let equivalent = expect Scene.load(path, options)
    let sameFile = ref equivalent.meshes[0].primitives[0].deferred
    Swag.require(firstRange.key() == sameFile.ranges[0].key())
    Swag.require((expect cache.keyOf(MeshCook.recipe(sameFile, false))) == originalKey)

    Gltf.registerDecoder!{InvertingViewDecoder}(2)
    let revised = expect Scene.load(path, options)
    let revisedFile = ref revised.meshes[0].primitives[0].deferred
    Swag.require(firstRange.key() != revisedFile.ranges[0].key())
    let revisedKey = expect cache.keyOf(MeshCook.recipe(revisedFile, false))
    Swag.require(revisedKey != originalKey)

    Gltf.registerDecoder!{ShiftedViewDecoder}(2)
    defer Gltf.unregisterDecoder!{ShiftedViewDecoder}()
    let alternate = expect Scene.load(path, options)
    let alternateFile  = ref alternate.meshes[0].primitives[0].deferred
    let alternateRange = ref alternateFile.ranges[0]
    Swag.require(revisedFile.ranges[0].key() != alternateRange.key())
    Swag.require((expect cache.keyOf(MeshCook.recipe(alternateFile, false))) != revisedKey)

    let originalBytes  = expect firstRange.decode(stored.toSlice())
    let alternateBytes = expect alternateRange.decode(stored.toSlice())
    let firstViews: [1] ([..] const u8)     = [originalBytes.toSlice()]
    let alternateViews: [1] ([..] const u8) = [alternateBytes.toSlice()]
    Swag.require((expect firstFile.decode(firstViews)).positions[0].x == 0)
    Swag.require((expect alternateFile.decode(alternateViews)).positions[0].x == 0.5)
}


var g_DenseDecodeEntered: Swag.AtomicFlag
var g_DenseDecodeCalls: u32

// Wait inside only the first primitive. All later primitives could decode immediately, so the
// importer must observe the task cancellation between them.
struct CancellableTriangleDecoder {}

impl Gltf.IPrimitiveDecoder for CancellableTriangleDecoder
{
    mtd impl extension()->string => "KHR_draco_mesh_compression"

    mtd impl decodePrimitive(source: [..] const u8, requests: [..] const Gltf.AttributeRequest)->Gltf.DecodedPrimitive fail
    {
        discard Swag.atomicAdd(ref g_DenseDecodeCalls, 1)
        if g_DenseDecodeEntered.raise()
        {
            while not Swag.isCancelled()
            {
                Threading.Thread.sleep(1_ms)
            }
        }

        var original: TriangleDecoder
        let decoder: Gltf.IPrimitiveDecoder = ref original
        return try decoder.decodePrimitive(source, requests)
    }
}

#[Swag.TestTag("gltf.cancel-dense-mesh")]
#test
{
    if not Swag.workerCount()
    {
        reportSkippedCase()
        return
    }

    var json: String = #raw """
        {"asset":{"version":"2.0"},"extensionsUsed":["KHR_draco_mesh_compression"],"extensionsRequired":["KHR_draco_mesh_compression"],
        "buffers":[{"uri":"data:application/octet-stream;base64,AAAA","byteLength":3}],
        "bufferViews":[{"buffer":0,"byteLength":3}],
        "accessors":[{"componentType":5126,"count":3,"type":"VEC3"},{"componentType":5123,"count":3,"type":"SCALAR"}],
        "meshes":[{"primitives":[
        """
    const Primitive = #raw """
        {"attributes":{"POSITION":0},"indices":1,
        "extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":7}}}}
        """
    for index in 4096
    {
        if index
        {
            json.append(",")
        }

        json.append(Primitive)
    }

    json.append("]}],\"nodes\":[{\"mesh\":0}]}")
    g_DenseDecodeEntered.reset()
    g_DenseDecodeCalls = 0
    Gltf.registerDecoder!{CancellableTriangleDecoder}()
    defer Gltf.unregisterDecoder!{CancellableTriangleDecoder}()

    var task: Swag.Task!{bool}
    task.submit(func|ref json|()->bool
    {
        var error: Swag.Error
        discard catch Scene.decode(json, "dense.gltf") into error
        return error.value() is ImportCancelledError
    })

    Threading.waitUntil("the dense glTF decoder starts", func|ref task|()->bool => g_DenseDecodeEntered.isRaised() or task.isDone())
    task.cancel()
    Swag.require(expect task.take())
    let calls = Swag.atomicGet(ref g_DenseDecodeCalls)
    Swag.require(calls == 1, Format.toString("Prism decoded % primitives before returning cancellation", calls))

    let recovered = expect Scene.decode(json, "dense.gltf")
    Swag.require(recovered.triangleCount() == 4096)
}
