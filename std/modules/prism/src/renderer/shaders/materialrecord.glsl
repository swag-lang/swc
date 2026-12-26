// One material record of the material table, as Prism.MaterialRecord packs it, followed by the
// table entries of its maps: the texture, then the sampler, of each texture slot.
struct MaterialRecord
{
    vec4  baseColor;              // Linear base color and opacity.
    vec4  emissive;               // Emitted radiance, strength applied.
    vec4  surface;                // Metallic, roughness, normal scale, occlusion strength.
    vec4  dielectric;             // Index of refraction, specular factor, alpha cutoff, transmission.
    vec4  specularColor;          // Dielectric specular color, parallax depth.
    vec4  clearcoat;              // Clearcoat factor, roughness, normal scale, diffuse transmission directionality.
    vec4  sheen;                  // Sheen color, sheen roughness.
    vec4  volume;                 // Thickness, attenuation distance (zero for none), dispersion, refraction plane flag.
    vec4  attenuationColor;       // Color white light takes after the attenuation distance.
    vec4  iridescence;            // Factor, film index of refraction, thickness range in nanometers.
    vec4  anisotropy;             // Strength and rotation, then the fiber cuticle angle plus one, or zero.
    vec4  diffuseTransmission;    // Diffuse transmission color, factor.
    vec4  subsurfaceRadius;       // World-space RGB lengths, then the share scattered.
    vec4  subsurfaceColor;        // Linear scattering albedo when W is set.
    vec4  textures[40];           // Two rows per texture slot: transform rows, coordinate set in the first W.
    uvec2 maps[20];               // Texture and sampler table entries of each texture slot.
    uvec4 terrainLayers;
    vec2  terrainParameters;
    float wetnessResponse;
    float terrainMacro;
    vec4  iris;                   // Inverse radius, axial center and limbus in radii, caustic weight.
};

PRISM_BUFFER(MaterialRecords) { MaterialRecord records[]; } PRISM_BUFFER_INSTANCE(prismMaterialTables);
