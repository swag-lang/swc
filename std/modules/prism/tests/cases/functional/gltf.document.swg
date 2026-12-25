#global private

using Core, Core.Math

// Returns the directory of the test fixtures.
func fixtureDirectory()->String => unwrap Path.directoryName(testFixturePath("nodes.gltf"))

// Returns a glTF document of version 2.0 with the top-level properties `properties`.
func document(properties: string)->String => Format.toString(#raw """{"asset": {"version": "2.0"}, %}""", properties)

// The asset names a supported version, and the JSON must be well formed.
#test
{
    Swag.require(decodeFailure(#raw """{"asset": {}}""") == "glTF asset has no version")
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0", "minVersion": "2.1"}}""") == "glTF minimum version 2.1 is not supported")
    Swag.require(Utf8.startsWith(decodeFailure(#raw """{"asset": {"version": "2.0"}, "nodes": [}"""), "glTF JSON is malformed: "))

    // glTF 1.0 names its objects, which the types of 2.0 do not hold.
    Swag.require(decodeFailure(#raw """{"asset": {"version": "1.0"}, "nodes": {"root": {"children": []}}}""") == "glTF version 1.0 is not supported")
    Swag.require(decodeFailure(#raw """{"nodes": {"root": {}}, "asset": {"generator": "x", "profile": {"api": "WebGL"}, "version": "1.0"}}""") == "glTF version 1.0 is not supported")

    let scene = expect Scene.decode(#raw """{"asset": {"version": "2.1", "minVersion": "2.0"}, "extensionsUsed": ["KHR_lights_punctual"]}""", "")
    Swag.require(scene.nodes.isEmpty())
}

// A buffer is base64 data or a file next to the document, at least as long as it declares.
#test
{
    Swag.require(decodeFailure(document(#raw """"buffers": [{"uri": "data:application/octet-stream,AAAA", "byteLength": 3}]""")) ==
                 "glTF buffer 0 has a data URI that is not base64")
    Swag.require(Utf8.startsWith(decodeFailure(document(#raw """"buffers": [{"uri": "data:application/octet-stream;base64,A@AA", "byteLength": 3}]""")),
                                 "glTF buffer 0 has malformed base64 data: "))
    Swag.require(decodeFailure(document(#raw """"buffers": [{"uri": "data:application/octet-stream;base64,AAAA", "byteLength": 8}]""")) ==
                 "glTF buffer 0 declares 8 bytes but holds 3")
    Swag.require(decodeFailure(document(#raw """"buffers": [{"byteLength": 4}]""")) == "glTF buffer 0 has no URI and no GLB binary chunk")

    // A file reference is percent-decoded, then must stay inside the document's directory.
    Swag.require(decodeFailure(document(#raw """"buffers": [{"uri": "a%2", "byteLength": 4}]""")) == "glTF URI \"a%2\" has a malformed percent escape")
    Swag.require(decodeFailure(document(#raw """"buffers": [{"uri": "a%zz", "byteLength": 4}]""")) == "glTF URI \"a%zz\" has a malformed percent escape")
    let outside: [5] string = ["/root.bin", "C:/disk.bin", "https://host/file.bin", "dir/../../up.bin", "dir%2F..%2F..%2Fup.bin"]
    for uri in outside
    {
        let json = document(Format.toString(#raw """"buffers": [{"uri": "%", "byteLength": 4}]""", uri))
        Swag.require(decodeFailure(json, baseDirectory: fixtureDirectory()) ==
                     Format.toString("glTF buffer 0 refers to \"%\", which is not a file next to the document", uri))
    }

    // Dot segments that stay inside are resolved before the file is opened.
    let inside = decodeFailure(document(#raw """"buffers": [{"uri": "dir/../missing.bin", "byteLength": 4}]"""), baseDirectory: fixtureDirectory())
    Swag.require(Utf8.startsWith(inside, "glTF buffer 0 cannot read "), inside)

    let missing = decodeFailure(document(#raw """"buffers": [{"uri": "missing.bin", "byteLength": 4}]"""), baseDirectory: fixtureDirectory())
    Swag.require(Utf8.startsWith(missing, "glTF buffer 0 cannot read \"missing.bin\": "))
}

// A buffer view lies inside its buffer, with a byte stride that drivers accept.
#test
{
    Swag.require(decodeFailure(document(#raw """"bufferViews": [{"buffer": 1, "byteLength": 1}]""")) == "glTF buffer view 0 refers to missing buffer 1")

    let strides: [3] u32 = [2, 6, 256]
    for stride in strides
    {
        let json = document(Format.toString(#raw """"buffers": [{"uri": "data:application/octet-stream;base64,AAAA", "byteLength": 3}],
                                                     "bufferViews": [{"buffer": 0, "byteLength": 3, "byteStride": %}]""", stride))
        Swag.require(decodeFailure(json) == Format.toString("glTF buffer view 0 has an invalid byte stride of %", stride))
    }
}

// The positions of `nodes.bin`, the buffer of the `nodes.gltf` fixture, named through `URI`.
const ExternalDocument = #raw """{"asset": {"version": "2.0"},
"buffers": [{"uri": "URI", "byteLength": 840}],
"bufferViews": [{"buffer": 0, "byteLength": 288}],
"accessors": [{"bufferView": 0, "componentType": 5126, "count": 24, "type": "VEC3"}],
"meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
"nodes": [{"mesh": 0}]}"""

// An escaped file name reads the file it spells, within the input limit.
#test
{
    var json: String = ExternalDocument
    json.replace("URI", "nod%65s%2Ebin")
    let directory = fixtureDirectory()
    let scene     = expect Scene.decode(json, "", directory)
    Swag.require(scene.meshes[0].primitives[0].positions.count == 24)
    Swag.require(scene.triangleCount() == 8)

    let options = ImportOptions{maxInputBytes: json.count + 100}
    requireError(try Scene.decode(json, "", directory, options), Errors.OverflowError, Format.toString("glTF input exceeds the limit of % bytes", options.maxInputBytes))
}

// An image comes from a URI or a buffer view and must decode; a texture names an existing image.
#test
{
    Swag.require(decodeFailure(document(#raw """"images": [{}]""")) == "glTF image 0 has neither a URI nor a buffer view")
    Swag.require(decodeFailure(document(#raw """"images": [{"bufferView": 4}]""")) == "glTF image 0 refers to missing buffer view 4")
    Swag.require(Utf8.startsWith(decodeFailure(document(#raw """"images": [{"uri": "data:image/png;base64,AAAA"}]""")),
                                 "glTF image 0 cannot be decoded: "))
    Swag.require(decodeFailure(document(#raw """"textures": [{"source": 2}], "materials": [{"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}}]""")) ==
                 "glTF texture 0 refers to missing image 2")

    // A texture without a source reads no image; a reference keeps its coordinate set, up to the
    // sets imported.
    let scene = expect Scene.decode(document(#raw """"textures": [{}],
                                                     "materials": [{"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}},
                                                                    "emissiveTexture": {"index": 0, "texCoord": 1}}]"""), "")
    Swag.require(scene.textures.count == 1 and scene.textures[0].image == NoImage)
    Swag.require(scene.imageOf(scene.materials[0].texture(.BaseColor)) == NoImage)
    Swag.require(scene.materials[0].texture(.Emissive).texCoord == 1)
    Swag.require(decodeFailure(document(#raw """"textures": [{}], "materials": [{"emissiveTexture": {"index": 0, "texCoord": 4}}]""")) ==
                 "glTF material 0 reads texture coordinate set 4, beyond the 4 sets imported")

    // An image beyond the pixel limit is refused while it decodes.
    var error: Swag.Error
    discard catch Scene.load(testFixturePath("cube.glb"), {maxImagePixels: 3}) into error
    Swag.require(Utf8.startsWith(Errors.message(error.value()), "glTF image 0 cannot be decoded: "))
}

// Material factors have their glTF arity.
#test
{
    Swag.require(decodeFailure(document(#raw """"materials": [{"pbrMetallicRoughness": {"baseColorFactor": [1, 1, 1]}}]""")) ==
                 "glTF material 0 base color factor needs 4 numbers")
    Swag.require(decodeFailure(document(#raw """"materials": [{"emissiveFactor": [1]}]""")) == "glTF material 0 emissive factor needs 3 numbers")
}

// The node graph is a forest whose scenes list distinct roots, and node transforms have their arity.
#test
{
    Swag.require(decodeFailure(document(#raw """"nodes": [{"children": [3]}]""")) == "glTF node 0 refers to missing child node 3")
    Swag.require(decodeFailure(document(#raw """"nodes": [{}], "scenes": [{"nodes": [4]}]""")) == "glTF scene 0 refers to missing node 4")
    Swag.require(decodeFailure(document(#raw """"nodes": [{"children": [1]}, {}], "scenes": [{"nodes": [1]}]""")) ==
                 "glTF scene 0 lists node 1, which has a parent")
    Swag.require(decodeFailure(document(#raw """"nodes": [{}], "scenes": [{"nodes": [0, 0]}]""")) == "glTF scene 0 lists node 0 twice")
    Swag.require(decodeFailure(document(#raw """"nodes": [{}], "scenes": [{"nodes": [0]}], "scene": 2""")) == "glTF default scene 2 does not exist")
    Swag.require(decodeFailure(document(#raw """"nodes": [{"matrix": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0]}]""")) ==
                 "glTF node 0 matrix needs 16 numbers")
    Swag.require(decodeFailure(document(#raw """"nodes": [{"translation": [1, 2]}]""")) == "glTF node 0 translation needs 3 numbers")
    Swag.require(decodeFailure(document(#raw """"nodes": [{"rotation": [0, 0, 1]}]""")) == "glTF node 0 rotation needs 4 numbers")
    Swag.require(decodeFailure(document(#raw """"nodes": [{"scale": [1]}]""")) == "glTF node 0 scale needs 3 numbers")

    requireError(try Scene.decode(document(#raw """"nodes": [{}, {}]"""), "", null, {maxNodes: 1}), Errors.OverflowError, "glTF document exceeds the limit of 1 nodes")
}

// The default scene is shown, else the first one; nodes are numbered depth first from the roots.
#test
{
    const Scenes = #raw """"nodes": [{"name": "A"}, {"name": "B", "children": [2]}, {"name": "C", "rotation": [0, 0.6, 0, 0.8]}],
                           "scenes": [{"nodes": [0]}, {"nodes": [1]}]"""

    let first = expect Scene.decode(document(Scenes), "")
    Swag.require(first.nodes.count == 1 and first.nodes[0].name == "A")

    let chosen = expect Scene.decode(document(Format.toString("%, \"scene\": 1", Scenes)), "")
    Swag.require(chosen.nodes.count == 2 and chosen.roots.count == 1 and chosen.roots[0] == 0)
    Swag.require(chosen.nodes[0].name == "B" and chosen.nodes[0].children[0] == 1)
    let rotation = chosen.nodes[1].rotation
    Swag.require(Vector4{rotation.x, rotation.y, rotation.z, rotation.w}.isEqualEpsilon({0, 0.6, 0, 0.8}, Tolerance))

    // Without scenes, a root listed after its child still comes first.
    let parentless = expect Scene.decode(document(#raw """"nodes": [{"name": "Leaf"}, {"name": "Root", "children": [0]}]"""), "")
    Swag.require(parentless.roots.count == 1 and parentless.roots[0] == 0)
    Swag.require(parentless.nodes[0].name == "Root" and parentless.nodes[1].name == "Leaf")
    Swag.require(parentless.nodes[0].children[0] == 1)
}
