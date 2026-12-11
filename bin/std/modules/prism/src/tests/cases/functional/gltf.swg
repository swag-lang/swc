#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

const Tolerance = 0.0001

func requireVector(actual, expected: Vector3)
{
    Swag.require(actual.isEqualEpsilon(expected, Tolerance))
}

// Returns the message of the failure that loading the fixture `fileName` reports.
func loadFailure(fileName: string)->String
{
    var error: Swag.Error
    discard catch Scene.load(testFixturePath(fileName)) into error
    Swag.require(error.value() != null)
    return Errors.message(error.value())
}

// Returns the message of the failure that decoding `json` from memory reports.
func decodeFailure(json: string)->String
{
    var error: Swag.Error
    discard catch Scene.decode(json, "") into error
    Swag.require(error.value() != null)
    return Errors.message(error.value())
}

// Checks the cube every fixture describes: one node, one mesh, twelve triangles, a red material.
func requireCube(scene: Scene)
{
    Swag.require(scene.nodes.count == 1)
    Swag.require(scene.roots.count == 1)
    Swag.require(scene.meshes.count == 1)
    Swag.require(scene.materials.count == 1)
    Swag.require(scene.triangleCount() == 12)

    let mesh = ref scene.meshes[0]
    Swag.require(mesh.name == "Cube")
    Swag.require(mesh.primitives.count == 1)

    let primitive = ref mesh.primitives[0]
    Swag.require(primitive.positions.count == 24)
    Swag.require(primitive.normals.count == 24)
    Swag.require(primitive.texCoords.count == 24)
    Swag.require(primitive.indices.count == 36)
    Swag.require(primitive.material == 0)
    requireVector(primitive.normals[0], {1, 0, 0})

    let bounds = scene.bounds()
    requireVector(bounds.min, {-1, -1, -1})
    requireVector(bounds.max, {1, 1, 1})

    let material = ref scene.materials[0]
    Swag.require(material.name == "Red")
    Swag.require(material.baseColor.isEqualEpsilon({0.8, 0.1, 0.1, 1}, Tolerance))
    Swag.require(Math.isEqualEpsilon(material.metallic, 0.25, Tolerance))
    Swag.require(Math.isEqualEpsilon(material.roughness, 0.5, Tolerance))
    requireVector(material.emissive, {0, 0, 0.5})
    Swag.require(material.doubleSided)
}

#test
{
    let scene = expect Scene.load(testFixturePath("cube.gltf"))
    requireCube(scene)
    Swag.require(scene.images.isEmpty())
    Swag.require(scene.materials[0].baseColorTexture == NoTexture)
}

#test
{
    let scene = expect Scene.load(testFixturePath("cube.glb"))
    requireCube(scene)
    Swag.require(scene.images.count == 1)
    Swag.require(scene.images[0].width == 2 and scene.images[0].height == 2)
    Swag.require(scene.materials[0].baseColorTexture == 0)
}

// Every material map is imported with its factors, and tangents keep their bitangent sign.
#test
{
    let scene = expect Scene.load(testFixturePath("materialmaps.gltf"))
    Swag.require(scene.images.count == 5)
    for image in scene.images
    {
        Swag.require(image.width == 2 and image.height == 2)
    }

    let material = ref scene.materials[0]
    Swag.require(material.name == "Maps")
    Swag.require(material.baseColorTexture == 0)
    Swag.require(material.metallicRoughnessTexture == 1)
    Swag.require(material.normalTexture == 2)
    Swag.require(material.occlusionTexture == 3)
    Swag.require(material.emissiveTexture == 4)
    Swag.require(Math.isEqualEpsilon(material.normalScale, 0.8, Tolerance))
    Swag.require(Math.isEqualEpsilon(material.occlusionStrength, 0.9, Tolerance))
    requireVector(material.emissive, {0.5, 0.5, 0.5})

    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(primitive.tangents.count == 4)
    Swag.require(primitive.tangents[3].isEqualEpsilon({1, 0, 0, 1}, Tolerance))

    // A material without maps keeps the neutral defaults.
    let plain = expect Scene.load(testFixturePath("cube.gltf"))
    with let defaults = ref plain.materials[0]
    {
        Swag.require(.metallicRoughnessTexture == NoTexture and .normalTexture == NoTexture)
        Swag.require(.occlusionTexture == NoTexture and .emissiveTexture == NoTexture)
        Swag.require(.normalScale == 1 and .occlusionStrength == 1)
    }

    Swag.require(plain.meshes[0].primitives[0].tangents.isEmpty())
}

// The GLB container is recognized by content, whatever the file name or directory.
#test
{
    let bytes = expect File.readAllBytes(testFixturePath("cube.glb"))
    let scene = expect Scene.decode(bytes.toSlice(), "cube.png")
    Swag.require(scene.images.count == 1)
}

// Only the default scene's nodes are imported: a root with TRS, a child with a matrix, a leaf.
#test
{
    let scene = expect Scene.load(testFixturePath("nodes.gltf"))
    Swag.require(scene.nodes.count == 3)
    Swag.require(scene.roots.count == 1 and scene.roots[0] == 0)
    Swag.require(scene.nodes[0].name == "Root")
    Swag.require(scene.nodes[1].name == "Child" and scene.nodes[1].hasMatrix)
    Swag.require(scene.nodes[2].name == "Leaf")
    Swag.require(scene.meshes.count == 1)
    Swag.require(scene.triangleCount() == 36)

    // The child moves up 5 units, then the root scales by 2 and moves 10 units along X.
    let transforms = scene.worldTransforms()
    requireVector(transforms[0].transformPoint({0, 0, 0}), {10, 0, 0})
    requireVector(transforms[1].transformPoint({0, 0, 0}), {10, 10, 0})
    requireVector(transforms[2].transformPoint({1, 0, 0}), {12, 10, 0})

    let bounds = scene.bounds()
    requireVector(bounds.min, {8, -2, -2})
    requireVector(bounds.max, {12, 12, 2})
}

#test
{
    Swag.require(loadFailure("badaccessor.gltf") == "glTF mesh 0 primitive 0 refers to missing accessor 7")
    Swag.require(loadFailure("shortbuffer.gltf") == "glTF buffer view 2 extends past the end of buffer 0")
}

#test
{
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "extensionsRequired": ["KHR_draco_mesh_compression"]}""") ==
                 "glTF required extension KHR_draco_mesh_compression is not supported")
    Swag.require(decodeFailure(#raw """{"asset": {"version": "1.0"}}""") == "glTF version 1.0 is not supported")
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "buffers": [{"uri": "../outside.bin", "byteLength": 4}]}""") ==
                 "glTF buffer 0 refers to \"../outside.bin\", which is not a file next to the document")
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "buffers": [{"uri": "inside.bin", "byteLength": 4}]}""") ==
                 "glTF buffer 0 refers to the external file \"inside.bin\", but the document has no directory")
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "nodes": [{"children": [1]}, {"children": [0]}]}""") ==
                 "glTF node 0 is part of a cycle in the node hierarchy")
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "nodes": [{"children": [2]}, {"children": [2]}, {}]}""") ==
                 "glTF node 2 has two parents, nodes 0 and 1")
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "nodes": [{"mesh": 0}]}""") == "glTF node 0 refers to missing mesh 0")
}

// A document without scenes shows every parentless node.
#test
{
    let scene = expect Scene.decode(#raw """{"asset": {"version": "2.0"}, "nodes": [{"children": [2]}, {"translation": [1, 2, 3]}, {}]}""", "")
    Swag.require(scene.nodes.count == 3)
    Swag.require(scene.roots.count == 2)
    requireVector(scene.nodes[scene.roots[1]].translation, {1, 2, 3})
}

// One triangle without indices in a data URI, and accessors of varying validity over it.
const TriangleDocument = #raw """{"asset": {"version": "2.0"},
"buffers": [{"uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA", "byteLength": 36}],
"bufferViews": [{"buffer": 0, "byteLength": 36}],
"accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"},
              {"bufferView": 0, "componentType": 5126, "count": 4, "type": "VEC3"},
              {"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "sparse": {"count": 1}}],
"meshes": [{"primitives": [{"attributes": {"POSITION": ACCESSOR}}, {"attributes": {"POSITION": 0}, "mode": 0}]}],
"nodes": [{"mesh": 0}]}"""

// Returns the triangle document whose first primitive reads its positions from `accessor`.
func triangleDocument(accessor: string)->String
{
    var result: String = TriangleDocument
    result.replace("ACCESSOR", accessor)
    return result
}

// A primitive without indices gets them in vertex order; a primitive that is not a triangle list is skipped.
#test
{
    let scene     = expect Scene.decode(triangleDocument("0"), "")
    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(scene.meshes[0].primitives.count == 1)
    Swag.require(primitive.indices.count == 3)
    Swag.require(primitive.indices[2] == 2)
    Swag.require(primitive.normals.isEmpty() and primitive.texCoords.isEmpty())
    requireVector(primitive.positions[1], {1, 0, 0})
    Swag.require(primitive.material == NoMaterial)
}

#test
{
    Swag.require(decodeFailure(triangleDocument("1")) == "glTF accessor 1 reads past the end of buffer view 0")
    Swag.require(decodeFailure(triangleDocument("2")) == "glTF accessor 2 is sparse, which is not supported")
    Swag.require(decodeFailure(triangleDocument("0, \"TANGENT\": 0")) == "glTF accessor 0 holds TANGENT values that are not float VEC4")
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "materials": [{"normalTexture": {"index": 3}}]}""") ==
                 "glTF material 0 refers to missing texture 3")
}
