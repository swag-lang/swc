#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

// Converts anisotropic highlights between glTF and OpenPBR.
//
// With `a` the square of the perceptual roughness, glTF keeps the lobe `a` wide across the stretch
// and makes it `mix(a, 1, strength^2)` wide along it. OpenPBR gives the ratio of the two widths as
// one minus its anisotropy, and changes both: along the stretch the lobe is
// `a * sqrt(2 / (1 + ratio^2))` wide.
struct AnisotropicLobe
{
    roughness:  f32
    anisotropy: f32     // Strength of glTF, or anisotropy of OpenPBR.
}

// Squared roughness that stands for a textured one, whose texels are not known: half of the factor.
private const TexturedShare = 0.25_f32

impl AnisotropicLobe
{
    // Returns the OpenPBR parameters of a glTF lobe. A textured roughness is not one number: it
    // keeps its value, and the anisotropy is the one of a middle texel.
    mtd const toOpenPbr(isTextured: bool)->AnisotropicLobe
    {
        let across = .across(isTextured)
        let along  = Math.lerp(across, 1.0, .anisotropy * .anisotropy)
        let ratio  = along > 0 ? across / along : 1
        let width  = along / Math.sqrt(2 / (1 + ratio * ratio))
        return {isTextured ? .roughness : Math.sqrt(width), 1 - ratio}
    }

    // Returns the glTF parameters of an OpenPBR lobe, the inverse of `toOpenPbr`.
    mtd const toGltf(isTextured: bool)->AnisotropicLobe
    {
        let ratio  = 1 - Math.saturate(.anisotropy)
        var across = .across(isTextured)
        var along  = ratio > 0 ? across / ratio : 1
        if not isTextured
        {
            along  = across * Math.sqrt(2 / (1 + ratio * ratio))
            across = along * ratio
        }

        let strength = across < 1 ? Math.sqrt(Math.saturate((along - across) / (1 - across))) : 0
        return {isTextured ? .roughness : Math.sqrt(across), strength}
    }

    private mtd const across(isTextured: bool)->f32
    {
        return .roughness * .roughness * (isTextured ? TexturedShare : 1)
    }
}
