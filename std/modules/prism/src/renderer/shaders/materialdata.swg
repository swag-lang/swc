#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Slots of the textures of a material, with the values of [[Prism.TextureSlot]].
enum SurfaceMap: u32
{
    BaseColor
    MetallicRoughness
    Normal
    Occlusion
    Emissive
    Clearcoat
    ClearcoatRoughness
    ClearcoatNormal
    SheenColor
    SheenRoughness
    Transmission
    Thickness
    Specular
    SpecularColor
    Iridescence
    IridescenceThickness
    Anisotropy
    DiffuseTransmission
    DiffuseTransmissionColor
    Opacity
    Reflection
    ShaderColor0
    ShaderColor1
    ShaderData0
    ShaderData1
    ShaderColor2
    ShaderColor3
    ShaderData2
    ShaderData3
    ShaderData4
    ShaderData5
    ShaderData6
}

const MaterialTextureCount = cast(u32, SurfaceMap.ShaderData6) + 1
const FirstShaderTexture    = cast(u32, SurfaceMap.ShaderColor0)
const ShaderTextureCount    = MaterialTextureCount - FirstShaderTexture

// The material of a draw: one record of the material table, which a draw names in its push constants, so another material binds nothing.
struct MaterialConstants
{
    baseColor:           F32x4          // Linear color and opacity.
    emissive:            F32x4          // Emitted radiance, then the maps that show a view, a bit each: they hold display-encoded colors.
    surface:             F32x4          // Metallic, roughness, normal scale, occlusion strength.
    dielectric:          F32x4          // Index of refraction, specular factor, alpha cutoff, transmission.
    specularColor:       F32x4          // Dielectric specular color, parallax depth.
    clearcoat:           F32x4          // Clearcoat factor, roughness, normal scale, diffuse transmission directionality.
    sheen:               F32x4          // Color, roughness.
    volume:              F32x4          // Thickness, attenuation distance (zero for none), dispersion, refraction plane flag.
    attenuationColor:    F32x4          // Color of white light after the attenuation distance, then the table of the decals.
    iridescence:         F32x4          // Factor, film index of refraction, thickness range in nanometers.
    anisotropy:          F32x4          // Strength, cosine and sine of the rotation, then the angle of the cuticle of a fiber plus one, negated for an appearance color, or zero.
    diffuseTransmission: F32x4          // Color, factor.
    subsurfaceRadius:    F32x4          // World-space RGB lengths, then the share scattered.
    subsurfaceColor:     F32x4          // Scattering albedo, then one when the material gives it.
    mappings:            [FirstShaderTexture * 2] F32x4     // Two rows for each map: transform, then the set of coordinates in the first W and the texture of the cooked normal Z in the second one, zero for none.
    maps:                [MaterialTextureCount] U32x2     // Texture and sampler of each map.
    reflectionStrength:  f32            // Share of the reflected environment that comes from the material, negative for mirror-ball projection.
    surfaceFlags:        u32            // Vertex RGB and alpha in bits zero and one, two-sided foliage in bit two.
    terrainLayers:       U32x4          // Records of the layers of a terrain plus one. Zero ends them.
    terrainParameters:   F32x2          // Terrain height blend and projection scale.
    wetnessResponse:     f32            // How much the projected wetness changes the surface.
    terrainMacro:        f32            // Large variation that hides the tiles of a terrain.
    iris:                F32x4          // Inverse radius, axial center and limbus in radii, caustic weight.
    imagePublication:    U32x2          // Last change of an image binding, low word first.
    virtualBaseColor:    u32            // Page-table buffer of the virtual base-color map, zero for none.
    virtualFeedbackBase: u32            // First feedback ID of this material, even when it shares its table.
    shaderMaps:          U32x4          // First additional texture and number of entries, then two reserved words.
    shaderParameters:    F32x4          // First four authored values passed to the custom shader.
    extraShaderParameters: F32x4        // Next four authored values passed to the custom shader.
}
