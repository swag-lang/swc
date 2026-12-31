#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Imports of the glTF extensions and core features beyond the first slice, from small documents
// written here: material extensions, texture transforms, alpha modes, quantized and sparse
// accessors, extra texture coordinate sets, vertex colors, material variants, cameras, lights and
// instances.

// Appends `value` to `bytes` as a little-endian IEEE float.
func appendFloat(bytes: *Array!{u8}, value: f32)
{
    let word = cast #bit(u32, value)
    for index in 4
    {
        bytes.add(Math.byteAt(word, index))
    }
}

// Appends `value` to `bytes`, least significant byte first.
func appendShort(bytes: *Array!{u8}, value: u16)
{
    bytes.add(Math.byteAt(value, 0))
    bytes.add(Math.byteAt(value, 1))
}

// Returns `json` with `BUFFER` replaced by `bytes` as a base64 payload.
func withBuffer(json: string, bytes: Array!{u8})->String
{
    var result: String = json
    result.replace("BUFFER", Base64.encode(bytes.toSlice()))
    return result
}

// The 36 bytes of three float positions: `(0, 0, 0)`, `(1, 0, 0)` and `(0, 1, 0)`.
const TrianglePositions = "AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"

// Every ratified material extension on one material, and the defaults on others.
#test
{
    let json = #raw """
        {"asset": {"version": "2.0"}, "textures": [{}, {}],
        "materials": [
        {"name": "All", "alphaMode": "MASK", "alphaCutoff": 0.25,
        "pbrMetallicRoughness": {"baseColorTexture": {"index": 0, "extensions": {"KHR_texture_transform": {"offset": [0.5, 0.25], "rotation": 1.5, "scale": [2, 3], "texCoord": 2}}}},
        "extensions": {
        "KHR_materials_emissive_strength": {"emissiveStrength": 5},
        "KHR_materials_ior": {"ior": 1.4},
        "KHR_materials_specular": {"specularFactor": 0.5, "specularColorFactor": [1, 0.5, 0.25], "specularTexture": {"index": 0}, "specularColorTexture": {"index": 1}},
        "KHR_materials_clearcoat": {"clearcoatFactor": 0.75, "clearcoatRoughnessFactor": 0.2, "clearcoatNormalTexture": {"index": 1, "scale": 0.5, "texCoord": 1}},
        "KHR_materials_sheen": {"sheenColorFactor": [0.9, 0.8, 0.7], "sheenRoughnessFactor": 0.3, "sheenColorTexture": {"index": 0}},
        "KHR_materials_transmission": {"transmissionFactor": 0.6},
        "KHR_materials_volume": {"thicknessFactor": 0.1, "attenuationDistance": 2, "attenuationColor": [0.5, 0.6, 0.7]},
        "KHR_materials_iridescence": {"iridescenceFactor": 1, "iridescenceIor": 1.8, "iridescenceThicknessMinimum": 200, "iridescenceThicknessMaximum": 800, "iridescenceThicknessTexture": {"index": 0}},
        "KHR_materials_anisotropy": {"anisotropyStrength": 0.4, "anisotropyRotation": 1.5, "anisotropyTexture": {"index": 1}},
        "KHR_materials_dispersion": {"dispersion": 0.3},
        "KHR_materials_diffuse_transmission": {"diffuseTransmissionFactor": 0.25, "diffuseTransmissionColorFactor": [0.1, 0.2, 0.3], "diffuseTransmissionColorTexture": {"index": 0}},
        "PRISM_diffuse_transmission": {"directionality": 0.75},
        "KHR_materials_unlit": {}}},
        {"alphaMode": "BLEND"},
        {"extensions": {"KHR_materials_ior": {"ior": 1.5}, "KHR_materials_specular": {}}}]}
        """
    let scene = expect Scene.decode(json, "")

    let all = ref scene.materials[0]
    Swag.require(all.alphaMode == .Mask and all.alphaCutoff == 0.25)
    Swag.require(all.unlit and all.emissiveStrength == 5 and Math.isEqualEpsilon(all.ior, 1.4, Tolerance))
    Swag.require(all.specular.factor == 0.5)
    requireVector(all.specular.color, {1, 0.5, 0.25})
    Swag.require(all.clearcoat.factor == 0.75 and Math.isEqualEpsilon(all.clearcoat.roughness, 0.2, Tolerance))
    Swag.require(all.clearcoat.normalScale == 0.5)
    requireVector(all.sheen.color, {0.9, 0.8, 0.7})
    Swag.require(Math.isEqualEpsilon(all.sheen.roughness, 0.3, Tolerance))
    Swag.require(Math.isEqualEpsilon(all.transmission, 0.6, Tolerance))
    Swag.require(Math.isEqualEpsilon(all.volume.thickness, 0.1, Tolerance) and all.volume.attenuationDistance == 2)
    requireVector(all.volume.attenuationColor, {0.5, 0.6, 0.7})
    Swag.require(all.iridescence.factor == 1 and Math.isEqualEpsilon(all.iridescence.ior, 1.8, Tolerance))
    Swag.require(all.iridescence.thicknessMinimum == 200 and all.iridescence.thicknessMaximum == 800)
    Swag.require(Math.isEqualEpsilon(all.anisotropy.strength, 0.4, Tolerance) and all.anisotropy.rotation.radians == 1.5)
    Swag.require(Math.isEqualEpsilon(all.dispersion, 0.3, Tolerance))
    Swag.require(all.diffuseTransmission.factor == 0.25 and all.diffuseTransmission.directionality == 0.75)
    requireVector(all.diffuseTransmission.color, {0.1, 0.2, 0.3})
    Swag.require(all.features() == .Unlit | .Ior | .Specular | .Clearcoat | .Sheen | .Transmission | .Volume |
                 .Iridescence | .Anisotropy | .Dispersion | .DiffuseTransmission | .TextureTransform)

    // Each texture lands in its slot, with its coordinate set and transform.
    let slots: [8] TextureSlot = [.BaseColor, .Specular, .SpecularColor, .ClearcoatNormal, .SheenColor,
                                  .IridescenceThickness, .Anisotropy, .DiffuseTransmissionColor]
    var mask: u32
    for slot in slots
    {
        mask |= 1 << cast(u32, slot)
    }

    Swag.require(all.textureMask() == mask)
    Swag.require(all.texture(.SpecularColor).texture == 1 and all.texture(.ClearcoatNormal).texCoord == 1)
    let baseColor = all.texture(.BaseColor)
    Swag.require(baseColor.texCoord == 2 and baseColor.transform.rotation.radians == 1.5)
    Swag.require(baseColor.transform.offset.isEqualEpsilon({0.5, 0.25}, Tolerance))
    Swag.require(baseColor.transform.scale.isEqualEpsilon({2, 3}, Tolerance))

    // A blended material, and extensions present with their defaults, change nothing else.
    Swag.require(scene.materials[1].alphaMode == .Blend and scene.materials[1].features() == .None)
    Swag.require(scene.materials[2].alphaMode == .Opaque and scene.materials[2].features() == .None)
    Swag.require(not scene.materials[2].unlit and scene.materials[2].diffuseTransmission.directionality == 0)

    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "materials": [{"alphaMode": "CLIP"}]}""") ==
                 "glTF material 0 has the unknown alpha mode \"CLIP\"")
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "materials": [{"extensions": {"KHR_materials_sheen": {"sheenColorFactor": [1]}}}]}""") ==
                 "glTF material 0 sheen color factor needs 3 numbers")
}

// Mesh wind is catalog metadata and survives extraction into a world.
#test
{
    let json = #raw """
        {"asset": {"version": "2.0"}, "extensionsRequired": ["PRISM_mesh_wind"],
         "meshes": [{"primitives": [], "extensions": {"PRISM_mesh_wind": {"branchBend": 0.5, "leafFlutter": 0.125}}}]}
        """
    let scene = expect Scene.decode(json, "")
    Swag.require(scene.meshes[0].wind.branchBend == 0.5 and scene.meshes[0].wind.leafFlutter == 0.125)
    var world: RenderWorld
    world.extract(ref scene)
    let wind = world.meshWindResponse(0)
    Swag.require(wind.branchBend == 0.5 and wind.leafFlutter == 0.125)

    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "meshes": [{"primitives": [], "extensions": {"PRISM_mesh_wind": {"branchBend": -1}}}]}""") ==
                 "glTF mesh 0 wind needs finite nonnegative offsets")
}

// A texture transform scales, then rotates counter-clockwise, then offsets.
#test
{
    let transform = TextureTransform{offset: {0.5, 0}, rotation: Angle.fromDegrees(90), scale: {2, 2}}
    Swag.require(transform.apply({1, 0}).isEqualEpsilon({0.5, -2}, Tolerance))
    Swag.require(not transform.isIdentity())
    Swag.require(TextureTransform{}.isIdentity())
    Swag.require(TextureTransform{}.apply({0.3, 0.7}).isEqualEpsilon({0.3, 0.7}, Tolerance))
}

// Returns the 72 bytes of `QuantizedDocument`: positions as normalized u16 with a stride of 8,
// normals as normalized s8, texture coordinates as plain u8, positions as plain s8, and colors as
// normalized u8, each padded to 4 bytes per element.
func quantizedBuffer()->Array!{u8}
{
    var result:    #returntype
    let positions: [9] u16 = [0, 0, 0, 65535, 0, 0, 0, 65535, 0]
    for vertex in 3
    {
        for component in 3
        {
            appendShort(ref result, positions[vertex * 3 + component])
        }

        appendShort(ref result, 0)
    }

    let bytes: [48] u8 = [0, 0, 127, 0, 0, 0, 127, 0, 0, 0, 127, 0,
                          0, 0, 0, 0, 2, 0, 0, 0, 0, 3, 0, 0,
                          255, 0, 0, 0, 1, 0, 0, 0, 0, 2, 0, 0,
                          255, 0, 0, 0, 0, 255, 0, 0, 0, 0, 255, 0]
    result.add(bytes)
    Swag.require(result.count == 72)
    return result
}

const QuantizedDocument = #raw """
    {"asset": {"version": "2.0"}, EXTENSIONS
    "buffers": [{"uri": "data:application/octet-stream;base64,BUFFER", "byteLength": 72}],
    "bufferViews": [{"buffer": 0, "byteLength": 24, "byteStride": 8}, {"buffer": 0, "byteOffset": 24, "byteLength": 12, "byteStride": 4},
    {"buffer": 0, "byteOffset": 36, "byteLength": 12, "byteStride": 4}, {"buffer": 0, "byteOffset": 48, "byteLength": 12, "byteStride": 4},
    {"buffer": 0, "byteOffset": 60, "byteLength": 12, "byteStride": 4}],
    "accessors": [{"bufferView": 0, "componentType": 5123, "normalized": true, "count": 3, "type": "VEC3"},
    {"bufferView": 1, "componentType": 5120, "normalized": true, "count": 3, "type": "VEC3"},
    {"bufferView": 2, "componentType": 5121, "count": 3, "type": "VEC2"},
    {"bufferView": 3, "componentType": 5120, "count": 3, "type": "VEC3"},
    {"bufferView": 4, "componentType": 5121, "normalized": true, "count": 3, "type": "VEC3"}],
    "meshes": [{"primitives": [{"attributes": {"POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2, "COLOR_0": 4}}, {"attributes": {"POSITION": 3}}]}],
    "nodes": [{"mesh": 0}]}
    """

// `KHR_mesh_quantization` admits integer attributes, decoded to floats; vertex colors are core.
#test
{
    var json: String = QuantizedDocument
    json.replace("EXTENSIONS", #raw """"extensionsUsed": ["KHR_mesh_quantization"], "extensionsRequired": ["KHR_mesh_quantization"],""")
    let scene = expect Scene.decode(withBuffer(json, quantizedBuffer()), "")

    let normalized = ref scene.meshes[0].primitives[0]
    requireVector(normalized.positions[1], {1, 0, 0})
    requireVector(normalized.positions[2], {0, 1, 0})
    requireVector(normalized.normals[0], {0, 0, 1})
    Swag.require(normalized.texCoords()[1].isEqualEpsilon({2, 0}, Tolerance))
    Swag.require(normalized.texCoords()[2].isEqualEpsilon({0, 3}, Tolerance))
    Swag.require(normalized.colors[1].isEqualEpsilon({0, 1, 0, 1}, Tolerance))

    let integers = ref scene.meshes[0].primitives[1]
    requireVector(integers.positions[0], {-1, 0, 0})
    requireVector(integers.positions[2], {0, 2, 0})

    // Without the extension, the same accessors are refused.
    json = QuantizedDocument
    json.replace("EXTENSIONS", "")
    Swag.require(decodeFailure(withBuffer(json, quantizedBuffer())) == "glTF accessor 0 holds POSITION values that are not float VEC3")
}

// Returns the 68 bytes of `SparseDocument`: three positions, sparse indices 1 and 2 as u16, two
// replacement positions, and the out-of-order indices 2 and 1.
func sparseBuffer()->Array!{u8}
{
    var result = expect Base64.decode(TrianglePositions)
    appendShort(ref result, 1)
    appendShort(ref result, 2)
    let replacements: [6] f32 = [5, 0, 0, 0, 6, 0]
    for value in replacements
    {
        appendFloat(ref result, value)
    }

    appendShort(ref result, 2)
    appendShort(ref result, 1)
    Swag.require(result.count == 68)
    return result
}

const SparseDocument = #raw """
    {"asset": {"version": "2.0"},
    "buffers": [{"uri": "data:application/octet-stream;base64,BUFFER", "byteLength": 68}],
    "bufferViews": [{"buffer": 0, "byteLength": 36}, {"buffer": 0, "byteOffset": 36, "byteLength": 4},
    {"buffer": 0, "byteOffset": 40, "byteLength": 24}, {"buffer": 0, "byteOffset": 64, "byteLength": 4}],
    "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3",
    "sparse": {"count": 2, "indices": {"bufferView": 1, "componentType": 5123}, "values": {"bufferView": 2}}},
    {"componentType": 5126, "count": 3, "type": "VEC3",
    "sparse": {"count": 2, "indices": {"bufferView": 1, "componentType": 5123}, "values": {"bufferView": 2}}},
    {"componentType": 5126, "count": 3, "type": "VEC3",
    "sparse": {"count": 2, "indices": {"bufferView": 3, "componentType": 5123}, "values": {"bufferView": 2}}},
    {"componentType": 5126, "count": 3, "type": "VEC3"},
    {"componentType": 5126, "count": 1, "type": "VEC3",
    "sparse": {"count": 2, "indices": {"bufferView": 1, "componentType": 5123}, "values": {"bufferView": 2}}}],
    "meshes": [{"primitives": [{"attributes": {"POSITION": ACCESSOR}}]}],
    "nodes": [{"mesh": 0}]}
    """

// Returns the positions that the sparse document's only primitive reads from `accessor`.
func sparsePositions(accessor: string)->Array!{Vector3}
{
    var json: String = SparseDocument
    json.replace("ACCESSOR", accessor)
    var scene = expect Scene.decode(withBuffer(json, sparseBuffer()), "")
    return #move scene.meshes[0].primitives[0].positions
}

// A sparse accessor replaces elements of its buffer view, or of zeros without one.
#test
{
    let substituted = sparsePositions("0")
    requireVector(substituted[0], {0, 0, 0})
    requireVector(substituted[1], {5, 0, 0})
    requireVector(substituted[2], {0, 6, 0})

    let fromZeros = sparsePositions("1")
    requireVector(fromZeros[0], {0, 0, 0})
    requireVector(fromZeros[2], {0, 6, 0})

    let zeros = sparsePositions("3")
    Swag.require(zeros.count == 3)
    requireVector(zeros[1], {0, 0, 0})

    func failure(accessor: string)->String
    {
        var json: String = SparseDocument
        json.replace("ACCESSOR", accessor)
        return decodeFailure(withBuffer(json, sparseBuffer()))
    }

    Swag.require(failure("2") == "glTF accessor 2 has the sparse index 1 out of order or range")
    Swag.require(failure("4") == "glTF accessor 4 has 2 sparse values for 1 elements")
}

// A document with one triangle, texture coordinates read as sets 0 and 1, and the materials
// `MATERIALS` for its primitive `PRIMITIVE`.
const TexCoordDocument = #raw """
    {"asset": {"version": "2.0"}, "textures": [{}],
    "buffers": [{"uri": "data:application/octet-stream;base64,BUFFER", "byteLength": 60}],
    "bufferViews": [{"buffer": 0, "byteLength": 36}, {"buffer": 0, "byteOffset": 36, "byteLength": 24}],
    "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"},
    {"bufferView": 1, "componentType": 5126, "count": 3, "type": "VEC2"}],
    "materials": [{"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}},
    {"emissiveTexture": {"index": 0, "texCoord": 1}}],
    "meshes": [{"primitives": [PRIMITIVE]}],
    "nodes": [{"mesh": 0}]}
    """

// Returns the only primitive of `TexCoordDocument` with `primitive` in place.
func texCoordPrimitive(primitive: string)->Primitive
{
    var json: String = TexCoordDocument
    json.replace("PRIMITIVE", primitive)
    var bytes = expect Base64.decode(TrianglePositions)
    let texCoords: [6] f32 = [0, 0, 0.5, 0, 0, 0.25]
    for value in texCoords
    {
        appendFloat(ref bytes, value)
    }

    var scene = expect Scene.decode(withBuffer(json, bytes), "")
    return #move scene.meshes[0].primitives[0]
}

// Set 0 is always read; another set only when a material of the primitive reads it.
#test
{
    let attributes = #raw """"attributes": {"POSITION": 0, "TEXCOORD_0": 1, "TEXCOORD_1": 1}"""
    let firstOnly = texCoordPrimitive(Format.toString("{%, \"material\": 0}", attributes))
    Swag.require(firstOnly.texCoordSets.count == 1 and firstOnly.texCoords(1).count == 0)

    let both = texCoordPrimitive(Format.toString("{%, \"material\": 1}", attributes))
    Swag.require(both.texCoordSets.count == 2)
    Swag.require(both.texCoords(1)[1].isEqualEpsilon({0.5, 0}, Tolerance))

    // A variant's material counts as one of the primitive's materials.
    let variant = texCoordPrimitive(Format.toString(#raw """{%, "material": 0, "extensions": {"KHR_materials_variants": {"mappings": [{"material": 1, "variants": []}]}}}""", attributes))
    Swag.require(variant.texCoordSets.count == 2)
}

// Material variants map a primitive to another material while a variant is active.
#test
{
    let json = #raw """
        {"asset": {"version": "2.0"}, "extensionsUsed": ["KHR_materials_variants"],
        "extensions": {"KHR_materials_variants": {"variants": [{"name": "Red"}, {"name": "Blue"}]}},
        "materials": [{"name": "Default"}, {"name": "Red"}, {"name": "Blue"}],
        "buffers": [{"uri": "data:application/octet-stream;base64,POSITIONS", "byteLength": 36}],
        "bufferViews": [{"buffer": 0, "byteLength": 36}],
        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "material": 0,
        "extensions": {"KHR_materials_variants": {"mappings": [{"material": 1, "variants": [0]}, {"material": 2, "variants": [VARIANT]}]}}}]}],
        "nodes": [{"mesh": 0}]}
        """
    var document: String = json
    document.replace("POSITIONS", TrianglePositions)
    var valid = document
    valid.replace("VARIANT", "1")
    let scene = expect Scene.decode(valid, "")
    Swag.require(scene.variants.count == 2 and scene.variants[1] == "Blue")
    Swag.require(scene.ignoredExtensions.isEmpty())

    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(primitive.materialFor(0) == 1 and
                 primitive.materialFor(1) == 2 and
                 primitive.materialFor(7) == 0)

    document.replace("VARIANT", "2")
    Swag.require(decodeFailure(document) == "glTF mesh 0 primitive 0 refers to missing material variant 2")
}

// Perspective and orthographic cameras placed by nodes.
#test
{
    let scene = expect Scene.decode(#raw """
        {"asset": {"version": "2.0"},
        "cameras": [{"type": "perspective", "perspective": {"yfov": 0.8, "znear": 0.1, "aspectRatio": 1.5}},
        {"type": "orthographic", "name": "Top", "orthographic": {"xmag": 2, "ymag": 3, "znear": 0.5, "zfar": 10}}],
        "nodes": [{"camera": 0}, {"camera": 1, "translation": [0, 5, 0]}]}
        """, "")
    Swag.require(scene.cameras.count == 2 and scene.nodes[0].camera == 0 and scene.nodes[1].camera == 1)

    // Without a far plane, the perspective is infinite; its own aspect ratio wins.
    let perspective = ref scene.cameras[0]
    Swag.require(perspective.kind == .Perspective and perspective.farPlane == 0 and perspective.aspect == 1.5)
    let projection = perspective.projectionMatrix(2)
    Swag.require(Math.isEqualEpsilon(projection.m[0, 0], 1 / Math.tan(0.4_f32) / 1.5, Tolerance))
    Swag.require(projection.m[2, 2] == -1 and Math.isEqualEpsilon(projection.m[3, 2], -0.2, Tolerance))

    let orthographic = ref scene.cameras[1]
    Swag.require(orthographic.kind == .Orthographic and orthographic.name == "Top")
    Swag.require(orthographic.xMagnify == 2 and orthographic.yMagnify == 3 and orthographic.farPlane == 10)
    Swag.require(Math.isEqualEpsilon(orthographic.projectionMatrix(1).m[0, 0], 0.5, Tolerance))

    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "cameras": [{"type": "fisheye"}]}""") ==
                 "glTF camera 0 has the unknown type \"fisheye\"")
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "cameras": [{"type": "perspective", "perspective": {"yfov": 0.8, "znear": 0}}]}""") ==
                 "glTF camera 0 has an invalid perspective projection")
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "nodes": [{"camera": 3}]}""") == "glTF node 0 refers to missing camera 3")
}

// Lights are validated where they are declared and where nodes place them.
#test
{
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "extensions": {"KHR_lights_punctual": {"lights": [{"type": "area"}]}}}""") ==
                 "glTF light 0 has the unknown type \"area\"")
    Swag.require(decodeFailure(#raw """{"asset": {"version": "2.0"}, "nodes": [{"extensions": {"KHR_lights_punctual": {"light": 0}}}]}""") ==
                 "glTF node 0 refers to missing light 0")

    let scene = expect Scene.decode(#raw """
        {"asset": {"version": "2.0"},
        "extensions": {"KHR_lights_punctual": {"lights": [{"type": "directional", "intensity": 3}]}},
        "nodes": [{"extensions": {"KHR_lights_punctual": {"light": 0}}}]}
        """, "")
    Swag.require(scene.lights[0].kind == .Directional and
                 scene.lights[0].intensity == 3 and
                 scene.lights[0].range == 0)
    requireVector(scene.lights[0].color, {1, 1, 1})
    Swag.require(Math.isEqualEpsilon(scene.lights[0].outerConeAngle.radians, Math.ConstF32.Pi / 4, Tolerance))
    Swag.require(scene.nodes[0].light == 0)
}

// An instanced node places its mesh once per instance, from attributes of equal counts.
#test
{
    let json = #raw """
        {"asset": {"version": "2.0"},
        "buffers": [{"uri": "data:application/octet-stream;base64,POSITIONS", "byteLength": 36}],
        "bufferViews": [{"buffer": 0, "byteLength": 36}],
        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"},
        {"bufferView": 0, "componentType": 5126, "count": 2, "type": "VEC3"}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
        "nodes": [NODE]}
        """

    func document(json, node: string)->String
    {
        var result: String = json
        result.replace("POSITIONS", TrianglePositions)
        result.replace("NODE", node)
        return result
    }

    let scene = expect Scene.decode(document(json, #raw """{"mesh": 0, "extensions": {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": 0}}}}"""), "")
    Swag.require(scene.nodes[0].instances.count == 3 and scene.triangleCount() == 3)
    requireVector(scene.nodes[0].instances[1].position, {1, 0, 0})
    requireVector(scene.nodes[0].instances[1].scale, {1, 1, 1})
    requireVector(scene.bounds().max, {2, 2, 0})

    Swag.require(decodeFailure(document(json, #raw """{"mesh": 0, "extensions": {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": 0, "SCALE": 1}}}}""")) ==
                 "glTF node 0 has instance attributes of different counts")
    Swag.require(decodeFailure(document(json, #raw """{"extensions": {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": 0}}}}""")) ==
                 "glTF node 0 has instances but no mesh")
    Swag.require(decodeFailure(document(json, #raw """{"mesh": 0, "extensions": {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": 0}}}}"""), {maxInstances: 2}) ==
                 "glTF scene exceeds the limit of 2 instances")
}

// A material keeps what the scene can hold, and the scene names the two extensions left out of it.
#test
{
    const json = #raw """
        {"asset": {"version": "2.0"},
        "extensionsUsed": ["KHR_materials_scatter", "KHR_materials_retroreflection"],
        "materials": [{"pbrMetallicRoughness": {"roughnessFactor": 0.25}, "extensions": {
        "KHR_materials_scatter": {"multiscatterColor": [1, 0.5, 0.25]},
        "KHR_materials_retroreflection": {"retroreflectionFactor": 1}}}]}
        """
    let scene = expect Scene.decode(json, "")
    Swag.require(scene.materials[0].roughness == 0.25)
    Swag.require(scene.ignoredExtensions.count == 2)
    Swag.require(scene.ignoredExtensions.contains("KHR_materials_scatter"))
    Swag.require(scene.ignoredExtensions.contains("KHR_materials_retroreflection"))
}
