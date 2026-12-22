#global namespace ThreeMf

using Core, Core.Math

// The shape of display properties, which tells the fields that count.
enum DisplayKind
{
    Metallic            // A metalness and a roughness.
    Specular            // A reflectance and a roughness.
    Translucent         // An attenuation, refractive indices and a roughness.
    MetallicTexture     // Images of the metalness and the roughness, with their factors.
    SpecularTexture     // Images of the reflectance and the glossiness, with their factors.
}

// Reflectance of a dielectric at normal incidence with the default index of refraction of a
// [[Prism.Material]], which its specular color multiplies.
private const DielectricReflectance = 0.04_f32

// How a screen shows one member of a property group, beside its color.
struct DisplayProperty
{
    kind:        DisplayKind
    name:        String
    metallic:    f32                        // Metalness, or the factor of its image.
    roughness:   f32     = 1                // Roughness, or the factor of its image: of the glossiness for a reflectance.
    reflectance: Vector3 = {1, 1, 1}        // Linear color reflected at normal incidence, or the factor of its image.
    attenuation: Vector3                    // Light lost per meter, for each color channel.
    refraction:  Vector3 = {1, 1, 1}        // Index of refraction of each color channel.
    baseColor:   Vector4 = {1, 1, 1, 1}     // Linear factor of the image the texture coordinates read.
    textures:    [2] u32                    // Identifiers of the images: metalness or reflectance, then roughness or glossiness.
    packed:      u32     = NoImage          // Scene image that holds the metalness and the roughness, once built.
}

impl DisplayProperty
{
    // Reports whether the properties describe texture coordinates rather than colors.
    mtd const isTextured()->bool => .kind == .MetallicTexture or .kind == .SpecularTexture

    // Gives `material` these properties, textures aside. `thickness` is how far light travels
    // through the object, in its units.
    mtd const applyTo(material: *Material, thickness: f32)
    {
        switch #complete .kind
        {
        case .Metallic, .MetallicTexture:
            material.metallic  = .metallic
            material.roughness = .roughness

        case .Specular, .SpecularTexture:
            material.metallic       = 0
            material.roughness      = .roughness
            material.specular.color = .reflectance * (1 / DielectricReflectance)

        case .Translucent:
            material.metallic         = 0
            material.roughness        = .roughness
            material.transmission     = 1
            material.volume.thickness = thickness

            // The color fades by `exp(-attenuation)` each meter. State it at the distance where the
            // channel that fades most keeps a share of 1/e, which stays within the range of floats.
            let most = Math.max(.attenuation.x, Math.max(.attenuation.y, .attenuation.z))
            if most > 0
            {
                material.volume.attenuationDistance = 1 / most
                material.volume.attenuationColor    = {Math.exp(-.attenuation.x / most),
                                                       Math.exp(-.attenuation.y / most),
                                                       Math.exp(-.attenuation.z / most)}
            }

            // The spread of the indices between red and blue is the dispersion glTF defines.
            material.ior = .refraction.y
            if .refraction.y > 1 and .refraction.z > .refraction.x
            {
                material.dispersion = 20 * (.refraction.z - .refraction.x) / (.refraction.y - 1)
            }
        }
    }
}
