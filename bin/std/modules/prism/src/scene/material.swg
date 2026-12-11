#global public

using Core, Core.Math

// A texture index that names no texture.
const NoTexture = Swag.U32.Max

// Describes how a surface reflects light, after the glTF metallic-roughness model.
//
// Factors are linear. A texture index refers to [[Prism.Scene.images]] and every texture is read
// with the first texture coordinate set. Color textures (base color, emissive) hold sRGB values;
// the others hold linear data. A texture value multiplies its factor, except for the normal and
// occlusion textures, which `normalScale` and `occlusionStrength` weaken.
struct Material
{
    public
    {
        name:                     String                       // Name given by the source file, possibly empty.
        baseColor:                Vector4 = {1, 1, 1, 1}       // Linear base color and opacity.
        baseColorTexture:         u32 = NoTexture              // sRGB base color image, or `NoTexture`.
        metallic:                 f32 = 1                      // Metalness, from 0 (dielectric) to 1 (metal).
        roughness:                f32 = 1                      // Perceptual roughness, from 0 (mirror) to 1.
        metallicRoughnessTexture: u32 = NoTexture              // Linear image with roughness in green and metalness in blue, or `NoTexture`.
        normalTexture:            u32 = NoTexture              // Linear tangent-space normal image, or `NoTexture`.
        normalScale:              f32 = 1                      // Scale of the X and Y components of the sampled normals.
        occlusionTexture:         u32 = NoTexture              // Linear image with ambient occlusion in red, or `NoTexture`.
        occlusionStrength:        f32 = 1                      // Share of the occlusion applied, from 0 (none) to 1 (all).
        emissive:                 Vector3                      // Linear emitted color.
        emissiveTexture:          u32 = NoTexture              // sRGB emitted color image, or `NoTexture`.
        doubleSided:              bool                         // Whether back faces are drawn too.
    }
}
