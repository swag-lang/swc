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
    Swag.require(decodeFailure(json).startsWith("glTF buffer view 0 cannot be decompressed: "))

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
    Swag.require(decodeFailure(json).startsWith("glTF mesh 0 primitive 0 cannot be decompressed: "))

    Gltf.registerDecoder!{TriangleDecoder}()
    defer Gltf.unregisterDecoder!{TriangleDecoder}()
    let scene     = expect Scene.decode(json, "")
    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(primitive.indices.count == 3 and primitive.indices[2] == 2)
    requireVector(primitive.positions[1], {1, 0, 0})
}
