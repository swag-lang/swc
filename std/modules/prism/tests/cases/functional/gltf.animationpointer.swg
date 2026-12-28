#global private

using Core, Core.Math

// Returns a document of one triangle whose clip animates `pointer` from zero to `values`, in two
// keyframes of `values.count` floats each. It holds two materials, lights and cameras, and every
// texture that can move.
func pointerDocument(pointer: string, values: [..] const f32, interpolation = "LINEAR")->String
{
    var numbers: Array!{f32}
    numbers.add([0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 1])
    for _ in values
    {
        numbers.add(0)
    }

    numbers.add(values)
    let bytes = Swag.makeSlice(cast([*] const u8, numbers.storage()), numbers.count * 4)
    let types:  [4] string = ["SCALAR", "VEC2", "VEC3", "VEC4"]
    var result: String = #raw """
        {"asset": {"version": "2.0"}, "extensionsUsed": ["KHR_animation_pointer", "KHR_lights_punctual", "KHR_texture_transform", "KHR_node_visibility"],
        "extensions": {"KHR_lights_punctual": {"lights": [{"type": "point"}, {"type": "spot"}]}},
        "cameras": [{"type": "perspective", "perspective": {"yfov": 1, "znear": 0.1}}, {"type": "orthographic", "orthographic": {"xmag": 1, "ymag": 1, "znear": 0.1, "zfar": 9}}],
        "images": [{"uri": "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="}],
        "textures": [{"source": 0}],
        "materials": [{}, {"pbrMetallicRoughness": {"metallicRoughnessTexture": {"index": 0}}, "extensions": {"KHR_materials_clearcoat": {"clearcoatNormalTexture": {"index": 0}}}}],
        "buffers": [{"uri": "data:application/octet-stream;base64,BYTES", "byteLength": LENGTH}],
        "bufferViews": [{"buffer": 0, "byteLength": 36}, {"buffer": 0, "byteOffset": 36, "byteLength": 8}, {"buffer": 0, "byteOffset": 44, "byteLength": VALUES}],
        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"},
        {"bufferView": 1, "componentType": 5126, "count": 2, "type": "SCALAR"},
        {"bufferView": 2, "componentType": 5126, "count": 2, "type": "TYPE"}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "material": 1}]}],
        "nodes": [{"mesh": 0}, {"extensions": {"KHR_lights_punctual": {"light": 1}}}, {"camera": 1}],
        "animations": [{"samplers": [{"input": 1, "output": 2, "interpolation": "INTERPOLATION"}],
        "channels": [{"sampler": 0, "target": {"path": "pointer", "extensions": {"KHR_animation_pointer": {"pointer": "POINTER"}}}}]}]}
        """
    result.replace("BYTES", Base64.encode(bytes))
    result.replace("LENGTH", Format.toString("%", bytes.count))
    result.replace("VALUES", Format.toString("%", values.count * 8))
    result.replace("TYPE", types[values.count - 1])
    result.replace("INTERPOLATION", interpolation)
    result.replace("POINTER", pointer)
    return result
}

// Requires that `pointer` becomes a channel of `path` for `target`, and that nothing is left unread.
func requirePointer(pointer: string, path: AnimationPath, target: u32, values: [..] const f32, slot = TextureSlot.BaseColor, loc = #callerlocation)
{
    let scene = expect Scene.decode(pointerDocument(pointer, values), "")
    Swag.require(scene.ignoredExtensions.isEmpty(), pointer, loc)
    Swag.require(scene.animations[0].channels.count == 1, pointer, loc)
    let channel = scene.animations[0].channels[0]
    Swag.require(channel.path == path and channel.target == target and channel.slot == slot, pointer, loc)
    let sampler = ref scene.animations[0].samplers[0]
    Swag.require(sampler.components == values.count, pointer, loc)
    for value, component in values
    {
        Swag.require(sampler.values[component] == 0 and sampler.values[values.count + component] == value, pointer, loc)
    }
}

// Every property the scene model animates is read from its JSON pointer.
#test
{
    requirePointer("/nodes/1/translation", .Translation, 1, [1, 2, 3])
    requirePointer("/nodes/1/rotation", .Rotation, 1, [0, 0, 0, 1])
    requirePointer("/nodes/1/scale", .Scale, 1, [1, 2, 3])
    requirePointer("/nodes/0/extensions/KHR_node_visibility/visible", .Visibility, 0, [1])

    requirePointer("/materials/1/pbrMetallicRoughness/baseColorFactor", .BaseColor, 1, [0.1, 0.2, 0.3, 0.4])
    requirePointer("/materials/1/pbrMetallicRoughness/metallicFactor", .Metallic, 1, [0.5])
    requirePointer("/materials/1/pbrMetallicRoughness/roughnessFactor", .Roughness, 1, [0.5])
    requirePointer("/materials/1/normalTexture/scale", .NormalScale, 1, [0.5])
    requirePointer("/materials/1/occlusionTexture/strength", .OcclusionStrength, 1, [0.5])
    requirePointer("/materials/1/emissiveFactor", .Emissive, 1, [0.1, 0.2, 0.3])
    requirePointer("/materials/1/alphaCutoff", .AlphaCutoff, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_emissive_strength/emissiveStrength", .EmissiveStrength, 1, [5])
    requirePointer("/materials/1/extensions/KHR_materials_ior/ior", .Ior, 1, [1.4])
    requirePointer("/materials/1/extensions/KHR_materials_specular/specularFactor", .Specular, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_specular/specularColorFactor", .SpecularColor, 1, [0.1, 0.2, 0.3])
    requirePointer("/materials/1/extensions/KHR_materials_clearcoat/clearcoatFactor", .Clearcoat, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_clearcoat/clearcoatRoughnessFactor", .ClearcoatRoughness, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_clearcoat/clearcoatNormalTexture/scale", .ClearcoatNormalScale, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_sheen/sheenColorFactor", .SheenColor, 1, [0.1, 0.2, 0.3])
    requirePointer("/materials/1/extensions/KHR_materials_sheen/sheenRoughnessFactor", .SheenRoughness, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_transmission/transmissionFactor", .Transmission, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_volume/thicknessFactor", .Thickness, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_volume/attenuationDistance", .AttenuationDistance, 1, [2])
    requirePointer("/materials/1/extensions/KHR_materials_volume/attenuationColor", .AttenuationColor, 1, [0.1, 0.2, 0.3])
    requirePointer("/materials/1/extensions/KHR_materials_iridescence/iridescenceFactor", .Iridescence, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_iridescence/iridescenceIor", .IridescenceIor, 1, [1.4])
    requirePointer("/materials/1/extensions/KHR_materials_iridescence/iridescenceThicknessMinimum", .IridescenceThicknessMinimum, 1, [100])
    requirePointer("/materials/1/extensions/KHR_materials_iridescence/iridescenceThicknessMaximum", .IridescenceThicknessMaximum, 1, [400])
    requirePointer("/materials/1/extensions/KHR_materials_anisotropy/anisotropyStrength", .AnisotropyStrength, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_anisotropy/anisotropyRotation", .AnisotropyRotation, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_dispersion/dispersion", .Dispersion, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_diffuse_transmission/diffuseTransmissionFactor", .DiffuseTransmission, 1, [0.5])
    requirePointer("/materials/1/extensions/KHR_materials_diffuse_transmission/diffuseTransmissionColorFactor", .DiffuseTransmissionColor, 1, [0.1, 0.2, 0.3])

    requirePointer("/materials/1/pbrMetallicRoughness/metallicRoughnessTexture/extensions/KHR_texture_transform/offset", .TextureOffset, 1, [0.1, 0.2], .MetallicRoughness)
    requirePointer("/materials/1/pbrMetallicRoughness/metallicRoughnessTexture/extensions/KHR_texture_transform/rotation", .TextureRotation, 1, [0.1], .MetallicRoughness)
    requirePointer("/materials/1/pbrMetallicRoughness/metallicRoughnessTexture/extensions/KHR_texture_transform/scale", .TextureScale, 1, [2, 3], .MetallicRoughness)
    requirePointer("/materials/1/extensions/KHR_materials_clearcoat/clearcoatNormalTexture/extensions/KHR_texture_transform/scale", .TextureScale, 1, [2, 3], .ClearcoatNormal)

    requirePointer("/extensions/KHR_lights_punctual/lights/1/color", .LightColor, 1, [0.1, 0.2, 0.3])
    requirePointer("/extensions/KHR_lights_punctual/lights/1/intensity", .LightIntensity, 1, [5])
    requirePointer("/extensions/KHR_lights_punctual/lights/1/range", .LightRange, 1, [5])
    requirePointer("/extensions/KHR_lights_punctual/lights/1/spot/innerConeAngle", .InnerConeAngle, 1, [0.2])
    requirePointer("/extensions/KHR_lights_punctual/lights/1/spot/outerConeAngle", .OuterConeAngle, 1, [0.4])

    requirePointer("/cameras/0/perspective/yfov", .VerticalFov, 0, [0.8])
    requirePointer("/cameras/0/perspective/aspectRatio", .CameraAspect, 0, [1.5])
    requirePointer("/cameras/0/perspective/znear", .NearPlane, 0, [0.2])
    requirePointer("/cameras/0/perspective/zfar", .FarPlane, 0, [20])
    requirePointer("/cameras/1/orthographic/xmag", .XMagnify, 1, [2])
    requirePointer("/cameras/1/orthographic/ymag", .YMagnify, 1, [2])
    requirePointer("/cameras/1/orthographic/znear", .NearPlane, 1, [0.2])
    requirePointer("/cameras/1/orthographic/zfar", .FarPlane, 1, [20])
}

// A pointer that names nothing the scene holds is reported and dropped: the rest is imported.
#test
{
    let unknown: [?] string = ["",
                               "/",
                               "/materials",
                               "/materials/",
                               "/materials/1",
                               "/materials/1/",
                               "/materials/x/alphaCutoff",
                               "/materials/2/alphaCutoff",
                               "/materials/99999999999/alphaCutoff",
                               "/materials/1/alphaCutoffs",
                               "/materials/1/extensions/KHR_materials_future/factor",
                               "/materials/0/normalTexture/extensions/KHR_texture_transform/offset",
                               "/materials/1/pbrMetallicRoughness/metallicRoughnessTexture/extensions/KHR_texture_transform/texCoord",
                               "/nodes/7/translation",
                               "/nodes/0/mesh",
                               "/extensions/KHR_lights_punctual/lights/2/color",
                               "/cameras/0/orthographic/xmag",
                               "/cameras/1/perspective/znear",
                               "/cameras/2/perspective/yfov"]
    for pointer in unknown
    {
        let scene = expect Scene.decode(pointerDocument(pointer, [1]), "")
        Swag.require(scene.animations[0].channels.isEmpty(), pointer)
        Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "KHR_animation_pointer", pointer)
        Swag.require(scene.meshes.count == 1)
    }
}

// The values of a channel have the shape of its property.
#test
{
    Swag.require(decodeFailure(pointerDocument("/materials/1/alphaCutoff", [1, 2])) == "glTF accessor 2 holds animated values of the wrong type")
    Swag.require(decodeFailure(pointerDocument("/nodes/0/weights", [1])) == "glTF animation 0 channel 0 animates the morph weights of a node without morph targets")
}
