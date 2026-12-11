#global public

using Core, Core.Math

// A texture index that names no texture.
const NoTexture = Swag.U32.Max

// Describes how a surface reflects light, after the glTF metallic-roughness model.
//
// Factors are linear. A texture index refers to [[Prism.Scene.images]]; the texture value
// multiplies the factor.
struct Material
{
    public
    {
        name:             String                       // Name given by the source file, possibly empty.
        baseColor:        Vector4 = {1, 1, 1, 1}       // Linear base color and opacity.
        baseColorTexture: u32 = NoTexture              // sRGB base color image, or `NoTexture`.
        metallic:         f32 = 1                      // Metalness, from 0 (dielectric) to 1 (metal).
        roughness:        f32 = 1                      // Perceptual roughness, from 0 (mirror) to 1.
        emissive:         Vector3                      // Linear emitted color.
        doubleSided:      bool                         // Whether back faces are drawn too.
    }
}
