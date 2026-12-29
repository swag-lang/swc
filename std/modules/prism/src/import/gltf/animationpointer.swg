#global #[Swag.StrictSafety]
#global namespace Gltf
#global internal

using Core

// What a `KHR_animation_pointer` target names in the document: the property, and the index in the
// document of the node, material, light or camera that has it.
struct PointedProperty
{
    path:  AnimationPath
    index: u32
    slot:  TextureSlot
    known: bool = true     // Whether the importer knows the property.
}

// Pointer to a property the importer does not know.
const UnknownPointer = PointedProperty{known: false}

// A property of the JSON of a material, under its `/materials/<index>/` pointer.
private struct MaterialPointer
{
    name: string
    path: AnimationPath
}

private const MaterialPointers: [?] MaterialPointer = [
    {"pbrMetallicRoughness/baseColorFactor",                                         .BaseColor},
    {"pbrMetallicRoughness/metallicFactor",                                          .Metallic},
    {"pbrMetallicRoughness/roughnessFactor",                                         .Roughness},
    {"normalTexture/scale",                                                          .NormalScale},
    {"occlusionTexture/strength",                                                    .OcclusionStrength},
    {"emissiveFactor",                                                               .Emissive},
    {"alphaCutoff",                                                                  .AlphaCutoff},
    {"extensions/KHR_materials_emissive_strength/emissiveStrength",                  .EmissiveStrength},
    {"extensions/KHR_materials_ior/ior",                                             .Ior},
    {"extensions/KHR_materials_specular/specularFactor",                             .Specular},
    {"extensions/KHR_materials_specular/specularColorFactor",                        .SpecularColor},
    {"extensions/KHR_materials_clearcoat/clearcoatFactor",                           .Clearcoat},
    {"extensions/KHR_materials_clearcoat/clearcoatRoughnessFactor",                  .ClearcoatRoughness},
    {"extensions/KHR_materials_clearcoat/clearcoatNormalTexture/scale",              .ClearcoatNormalScale},
    {"extensions/KHR_materials_sheen/sheenColorFactor",                              .SheenColor},
    {"extensions/KHR_materials_sheen/sheenRoughnessFactor",                          .SheenRoughness},
    {"extensions/KHR_materials_transmission/transmissionFactor",                     .Transmission},
    {"extensions/KHR_materials_volume/thicknessFactor",                              .Thickness},
    {"extensions/KHR_materials_volume/attenuationDistance",                          .AttenuationDistance},
    {"extensions/KHR_materials_volume/attenuationColor",                             .AttenuationColor},
    {"extensions/KHR_materials_iridescence/iridescenceFactor",                       .Iridescence},
    {"extensions/KHR_materials_iridescence/iridescenceIor",                          .IridescenceIor},
    {"extensions/KHR_materials_iridescence/iridescenceThicknessMinimum",             .IridescenceThicknessMinimum},
    {"extensions/KHR_materials_iridescence/iridescenceThicknessMaximum",             .IridescenceThicknessMaximum},
    {"extensions/KHR_materials_anisotropy/anisotropyStrength",                       .AnisotropyStrength},
    {"extensions/KHR_materials_anisotropy/anisotropyRotation",                       .AnisotropyRotation},
    {"extensions/KHR_materials_dispersion/dispersion",                               .Dispersion},
    {"extensions/KHR_materials_diffuse_transmission/diffuseTransmissionFactor",      .DiffuseTransmission},
    {"extensions/KHR_materials_diffuse_transmission/diffuseTransmissionColorFactor", .DiffuseTransmissionColor}]

// A texture of the JSON of a material, and the slot the importer gives it.
private struct TexturePointer
{
    name: string
    slot: TextureSlot
}

private const TexturePointers: [?] TexturePointer = [
    {"pbrMetallicRoughness/baseColorTexture",                                         .BaseColor},
    {"pbrMetallicRoughness/metallicRoughnessTexture",                                 .MetallicRoughness},
    {"normalTexture",                                                                 .Normal},
    {"occlusionTexture",                                                              .Occlusion},
    {"emissiveTexture",                                                               .Emissive},
    {"extensions/KHR_materials_specular/specularTexture",                             .Specular},
    {"extensions/KHR_materials_specular/specularColorTexture",                        .SpecularColor},
    {"extensions/KHR_materials_clearcoat/clearcoatTexture",                           .Clearcoat},
    {"extensions/KHR_materials_clearcoat/clearcoatRoughnessTexture",                  .ClearcoatRoughness},
    {"extensions/KHR_materials_clearcoat/clearcoatNormalTexture",                     .ClearcoatNormal},
    {"extensions/KHR_materials_sheen/sheenColorTexture",                              .SheenColor},
    {"extensions/KHR_materials_sheen/sheenRoughnessTexture",                          .SheenRoughness},
    {"extensions/KHR_materials_transmission/transmissionTexture",                     .Transmission},
    {"extensions/KHR_materials_volume/thicknessTexture",                              .Thickness},
    {"extensions/KHR_materials_iridescence/iridescenceTexture",                       .Iridescence},
    {"extensions/KHR_materials_iridescence/iridescenceThicknessTexture",              .IridescenceThickness},
    {"extensions/KHR_materials_anisotropy/anisotropyTexture",                         .Anisotropy},
    {"extensions/KHR_materials_diffuse_transmission/diffuseTransmissionTexture",      .DiffuseTransmission},
    {"extensions/KHR_materials_diffuse_transmission/diffuseTransmissionColorTexture", .DiffuseTransmissionColor}]

private const TextureTransform = "/extensions/KHR_texture_transform/"

// Returns the property that the JSON pointer `pointer` names, or [[UnknownPointer]].
func parsePointer(pointer: string)->PointedProperty
{
    let node = indexedPointer(pointer, "/nodes/")
    if node.rest.count
    {
        switch node.rest
        {
        case "translation": return PointedProperty{.Translation, node.index}
        case "rotation":    return PointedProperty{.Rotation, node.index}
        case "scale":       return PointedProperty{.Scale, node.index}
        case "weights":     return PointedProperty{.Weights, node.index}
        case "extensions/KHR_node_visibility/visible": return PointedProperty{.Visibility, node.index}
        default:            return UnknownPointer
        }
    }

    let material = indexedPointer(pointer, "/materials/")
    if material.rest.count
    {
        return materialPointer(material.rest, material.index)
    }

    let light = indexedPointer(pointer, "/extensions/KHR_lights_punctual/lights/")
    if light.rest.count
    {
        switch light.rest
        {
        case "color":               return PointedProperty{.LightColor, light.index}
        case "intensity":           return PointedProperty{.LightIntensity, light.index}
        case "range":               return PointedProperty{.LightRange, light.index}
        case "spot/innerConeAngle": return PointedProperty{.InnerConeAngle, light.index}
        case "spot/outerConeAngle": return PointedProperty{.OuterConeAngle, light.index}
        default:                    return UnknownPointer
        }
    }

    let camera = indexedPointer(pointer, "/cameras/")
    if camera.rest.count
    {
        switch camera.rest
        {
        case "perspective/yfov":                        return PointedProperty{.VerticalFov, camera.index}
        case "perspective/aspectRatio":                 return PointedProperty{.CameraAspect, camera.index}
        case "perspective/znear", "orthographic/znear": return PointedProperty{.NearPlane, camera.index}
        case "perspective/zfar", "orthographic/zfar":   return PointedProperty{.FarPlane, camera.index}
        case "orthographic/xmag":                       return PointedProperty{.XMagnify, camera.index}
        case "orthographic/ymag":                       return PointedProperty{.YMagnify, camera.index}
        default: return UnknownPointer
        }
    }

    return UnknownPointer
}

// Returns the index that follows `collection` in `pointer` and what follows that index, empty
// when `pointer` does not start that way.
private func indexedPointer(pointer, collection: string)->struct {index: u32, rest: string}
{
    if not Utf8.startsWith(pointer, collection)
    {
        return {0, ""}
    }

    var index = 0_u64
    var at    = collection.count
    while at < pointer.count and pointer[at] >= '0'_u8 and pointer[at] <= '9'_u8
    {
        index = index * 10 + (pointer[at] - '0'_u8)
        if index >= Missing
        {
            return {0, ""}
        }

        at += 1
    }

    if at == collection.count or at + 1 >= pointer.count or pointer[at] != '/'_u8
    {
        return {0, ""}
    }

    return {cast(u32, index), pointer[at + 1 until pointer.count]}
}

private func materialPointer(name: string, index: u32)->PointedProperty
{
    for known in MaterialPointers where known.name == name
    {
        return PointedProperty{known.path, index}
    }

    for texture in TexturePointers where Utf8.startsWith(name, texture.name)
    {
        let rest = name[texture.name.count until name.count]
        if not Utf8.startsWith(rest, TextureTransform)
        {
            continue
        }

        switch rest[TextureTransform.count until rest.count]
        {
        case "offset":   return PointedProperty{.TextureOffset, index, texture.slot}
        case "rotation": return PointedProperty{.TextureRotation, index, texture.slot}
        case "scale":    return PointedProperty{.TextureScale, index, texture.slot}
        default:         return UnknownPointer
        }
    }

    return UnknownPointer
}
