// The constants of a forward pass, as Prism.FrameRecord packs them.
struct FrameRecord
{
    mat4 viewProjection;
    mat4 inverseViewProjection;
    vec4 cameraPosition;
    vec4 lightDirection;     // Unit direction toward the headlight.
    vec4 lightColor;         // Radiance of the headlight, black for none.
    vec4 exposure;           // Exposure scale in X, applied before the color is stored.
    vec4 viewport;           // Scene color width and height, mean extent of the transmission source, level bias of the material maps.
    uvec4 screenTextures;    // Screen-space occlusion, reflections and diffuse light, then a clamped sampler, in the tables; zero for none (std.prism.023).
    uvec4 contactShadows;    // Contact visibility texture, directional-light slot, traced-shadow flag, then the final gather's temporal state descriptor.
    uvec4 emissiveLighting;  // Entry of the emissive radiance of each pixel, zero for none, then the grid width and height in 16 bits each.
    uvec4 indirectOcclusion; // Transparent visibility texture, sampler and near-field reach in float bits.
    uvec4 glassTextures;     // Reflection texture, roughness limit in float bits, packed origin and full grid size.
    uvec4 glassExit;         // Refraction texture, sampler, packed origin and strength.
    uvec4 transmissionDepth; // Opaque depth texture and sampler, then nearest pane depth and clip mode.
    uvec4 transparentLayers; // Alpha storage buffer and second pane depth descriptors.
    uvec4 fogVolume;         // Integrated volumetric fog texture, linear sampler, slices, far depth in float bits.
    vec4  fogView;           // Unit forward direction of the camera, then the near depth of the fog volume; zero without fog.
    mat4  unjitteredViewProjection; // World to clip of this frame, without jitter (G-buffer pass).
    mat4  previousViewProjection;   // World to clip of the previous frame, without jitter.
    mat4  environmentRotation;      // The Prism.EnvironmentRecord of the environment (ibl.glsl).
    vec4  environmentParams;
    uvec4 environmentMaps;
    uvec4 environmentSamplers;
    uvec4 transmissionSource;       // Transmission texture and sampler, then the linear backdrop RGB in UNORM16.
    uvec4 previousTransforms;       // Previous model transform of each instance slot, for the G-buffer pass.
    vec4 fogProfile;
    vec4 fogExtra;
    vec4 fogRadiance;
    vec4 fogAmbient;
    uvec4 fogLights;
    vec4 lens;                      // Near plane and depth range of an orthographic camera, then those of the previous frame; zero ranges in perspective.
    WindSample wind;
    WindSample previousWind;
    uvec4 wetnessSources;
};

PRISM_BUFFER(FrameRecords) { FrameRecord frameRecord; } PRISM_BUFFER_INSTANCE(prismFrameRecords);
