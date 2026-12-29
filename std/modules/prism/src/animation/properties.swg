#global internal

using Core, Core.Math

// A property that clips of an [[Prism.AnimationRig]] animate besides the transforms and morph
// weights of nodes: its place among the numbers an instance blends.
struct RigTrack
{
    target:     u32     // Index of the node, or of the material, light or camera in the rig's list.
    path:       AnimationPath
    slot:       TextureSlot
    first:      u32     // First of its numbers in the rest values and in an instance's values.
    components: u32
    parameterIndex: u8
}

// A material that clips animate.
struct RigMaterial
{
    index:  u32             // Index in the scene's materials.
    rest:   Material        // Its values in the scene, without its name.
    meshes: Array!{u32}     // Meshes whose shadows change with it: none when it stays opaque.
}

// Returns the numbers of property `path` of `material`; `slot` completes a texture transform.
func materialNumbers(material: *Material, path: AnimationPath, slot: TextureSlot, parameterIndex = 0_u8)->[*] f32
{
    let transform = ref material.textures[cast(u32, slot)].transform
    switch path
    {
    case .BaseColor:                   return cast([*] f32, ref material.baseColor.x)
    case .Metallic:                    return cast([*] f32, ref material.metallic)
    case .Roughness:                   return cast([*] f32, ref material.roughness)
    case .NormalScale:                 return cast([*] f32, ref material.normalScale)
    case .OcclusionStrength:           return cast([*] f32, ref material.occlusionStrength)
    case .Emissive:                    return cast([*] f32, ref material.emissive.x)
    case .EmissiveStrength:            return cast([*] f32, ref material.emissiveStrength)
    case .AlphaCutoff:                 return cast([*] f32, ref material.alphaCutoff)
    case .Ior:                         return cast([*] f32, ref material.ior)
    case .Specular:                    return cast([*] f32, ref material.specular.factor)
    case .SpecularColor:               return cast([*] f32, ref material.specular.color.x)
    case .Clearcoat:                   return cast([*] f32, ref material.clearcoat.factor)
    case .ClearcoatRoughness:          return cast([*] f32, ref material.clearcoat.roughness)
    case .ClearcoatNormalScale:        return cast([*] f32, ref material.clearcoat.normalScale)
    case .SheenColor:                  return cast([*] f32, ref material.sheen.color.x)
    case .SheenRoughness:              return cast([*] f32, ref material.sheen.roughness)
    case .Transmission:                return cast([*] f32, ref material.transmission)
    case .Thickness:                   return cast([*] f32, ref material.volume.thickness)
    case .AttenuationDistance:         return cast([*] f32, ref material.volume.attenuationDistance)
    case .AttenuationColor:            return cast([*] f32, ref material.volume.attenuationColor.x)
    case .Iridescence:                 return cast([*] f32, ref material.iridescence.factor)
    case .IridescenceIor:              return cast([*] f32, ref material.iridescence.ior)
    case .IridescenceThicknessMinimum: return cast([*] f32, ref material.iridescence.thicknessMinimum)
    case .IridescenceThicknessMaximum: return cast([*] f32, ref material.iridescence.thicknessMaximum)
    case .AnisotropyStrength:          return cast([*] f32, ref material.anisotropy.strength)
    case .AnisotropyRotation:          return cast([*] f32, ref material.anisotropy.rotation)
    case .Dispersion:                  return cast([*] f32, ref material.dispersion)
    case .DiffuseTransmission:         return cast([*] f32, ref material.diffuseTransmission.factor)
    case .DiffuseTransmissionColor:    return cast([*] f32, ref material.diffuseTransmission.color.x)
    case .TextureOffset:               return cast([*] f32, ref transform.offset.x)
    case .TextureRotation:             return cast([*] f32, ref transform.rotation)
    case .TextureScale:                return cast([*] f32, ref transform.scale.x)
    case .MaterialShaderParameter:
        Swag.assert(parameterIndex < MaterialShaderParameterCount)
        if parameterIndex < 4
        {
            return cast([*] f32, ref material.materialShaderParameters.x) + parameterIndex
        }
        return cast([*] f32, ref material.extraShaderParameters.x) + (parameterIndex - 4)
    default:                           unreachable
    }
}

// Returns the numbers of property `path` of `light`.
func lightNumbers(light: *Light, path: AnimationPath)->[*] f32
{
    switch path
    {
    case .LightColor:      return cast([*] f32, ref light.color.x)
    case .LightIntensity:  return cast([*] f32, ref light.intensity)
    case .LightRange:      return cast([*] f32, ref light.range)
    case .InnerConeAngle:  return cast([*] f32, ref light.innerConeAngle)
    case .OuterConeAngle:  return cast([*] f32, ref light.outerConeAngle)
    case .LightRadius:     return cast([*] f32, ref light.radius)
    case .LightLength:     return cast([*] f32, ref light.length)
    case .LightWidth:      return cast([*] f32, ref light.width)
    case .LightHeight:     return cast([*] f32, ref light.height)
    case .AngularDiameter: return cast([*] f32, ref light.angularDiameter)
    default: unreachable
    }
}

// Returns the numbers of property `path` of `camera`.
func cameraNumbers(camera: *Camera, path: AnimationPath)->[*] f32
{
    switch path
    {
    case .VerticalFov:  return cast([*] f32, ref camera.verticalFov)
    case .CameraAspect: return cast([*] f32, ref camera.aspect)
    case .NearPlane:    return cast([*] f32, ref camera.nearPlane)
    case .FarPlane:     return cast([*] f32, ref camera.farPlane)
    case .XMagnify:     return cast([*] f32, ref camera.xMagnify)
    case .YMagnify:     return cast([*] f32, ref camera.yMagnify)
    case .XShift:       return cast([*] f32, ref camera.xShift)
    case .YShift:       return cast([*] f32, ref camera.yShift)
    default:            unreachable
    }
}

// Returns `value` brought into what property `path` accepts: a spline can pass its keyframes, and
// shading reads no negative color and no share above one.
func clampNumber(path: AnimationPath, value: f32)->f32
{
    switch path
    {
    case .Metallic, .Roughness, .OcclusionStrength, .Specular, .Clearcoat, .ClearcoatRoughness,
         .SheenRoughness, .Transmission, .Iridescence, .AnisotropyStrength, .DiffuseTransmission:
        return Math.clamp(value, 0, 1)

    case .NormalScale, .ClearcoatNormalScale, .AnisotropyRotation, .TextureOffset,
         .TextureRotation, .TextureScale, .XMagnify, .YMagnify, .XShift, .YShift, .MaterialShaderParameter:
        return value

    case .VerticalFov: return Math.clamp(value, 0.0001, Math.ConstF32.Pi - 0.0001)
    default: return Math.max(value, 0)
    }
}
