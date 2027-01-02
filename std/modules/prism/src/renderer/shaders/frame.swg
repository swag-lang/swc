#global internal
#global namespace Shading

const GlassExitPixelBudget = 40960_u32
const GlassExitFadePixels   = 8192_u32

// What a pass reads once.
//
// It sits in a buffer of the buffer table that the pass writes as it records, and its maps are table entries.
struct FrameConstants
{
    viewProjection:           Columns4x4
    inverseViewProjection:    Columns4x4
    cameraPosition:           F32x4
    lightDirection:           F32x4          // Unit direction toward the headlight.
    lightColor:               F32x4          // Radiance of the headlight, black for none.
    exposure:                 F32x4          // Exposure scale, neutral-lighting flag, reciprocal exposure, cluster inspection flag.
    viewport:                 F32x4          // Scene color width and height, mean extent of the transmission source, level bias of the material maps.
    screenTextures:           U32x4          // Screen-space occlusion, reflections and diffuse light, then a clamped sampler; zero for none.
    contactShadows:           U32x4          // Contact visibility texture, directional-light slot, traced-shadow flag, then the temporal state of the final gather.
    emissiveLighting:         U32x4          // Entry of the emissive radiance of each pixel, zero for none, then the grid width and height in 16 bits each.
    indirectOcclusion:        U32x4          // Transparent visibility texture, sampler and near-field reach in float bits.
    glassTextures:            U32x4          // Reflection texture, roughness limit in float bits (negative for temporal samples), packed origin and full grid size.
    glassExit:                U32x4          // Two exit textures, first packed origin, then second origin or single-region strength.
    transmissionDepth:        U32x4          // Opaque depth texture and sampler, then nearest pane depth and clip mode.
    transparentLayers:        U32x4          // Alpha storage buffer, second pane depth, filtered glass radiance and filtered glass depth.
    fogVolume:                U32x4          // Integrated volumetric fog texture, linear sampler, slices, far depth in float bits.
    fogView:                  F32x4          // Unit forward direction of the camera, then the near depth of the fog volume; zero without fog.
    unjitteredViewProjection: Columns4x4     // World to clip of this frame, without jitter, for the motion that the G-buffer pass writes.
    previousViewProjection:   Columns4x4     // World to clip of the previous frame, without jitter.
    environment:              EnvironmentConstants
    transmissionSource:       U32x4     // Transmission texture and sampler, then the linear backdrop RGB in UNORM16.
    previousTransforms:       U32x4     // Previous models, irradiance atlas bindings, local reflection captures and the baked light volume.
    fogProfile:               F32x4
    fogExtra:                 F32x4
    fogRadiance:              F32x4
    fogAmbient:               F32x4
    fogLights:                U32x4
    lens:                     F32x4     // Near plane and depth range of an orthographic camera, then those of the previous frame; zero ranges in perspective.
    wind:                     WindSample
    previousWind:             WindSample
    wetnessSources:           U32x4     // Table, count and clamped sampler of the projected wetness fields.
    imagePublications:        U32x4     // Previous and current material image revisions, low word first.
    virtualTextureFeedback:  u32       // Storage of this view's virtual texture page requests, zero for none.
    paneDepthOrigin:         u32       // Packed pane depth origin plus one, zero for a full image.
    shaderMaps:              u32       // Additional texture and sampler descriptors.
    previousMaterialTime:    f32       // Time used to place the last displayed vertices.
    materialTime:            f32       // Host-supplied scene animation time in seconds.
    gatherMirrored:          u32       // Light that the surfaces mirror in a wide lobe, from the final gather, zero for none.
}

// The push constants of a forward draw. The constants of the variants come after them.
//
// Everything that changes from draw to draw is an index, so another material or instance costs one push and no descriptor set.
struct ForwardPush
{
    lightData:      u32     // Buffer table entry of the light data.
    drawTable:      u32     // Buffer table entry of the draw records of the frame.
    materialTable:  u32     // Buffer table entry of the material records.
    draw:           u32     // Record of the draw in the draw table.
    material:       u32     // Record of the material of the draw in the material table.
    probeVolume:    u32     // Constants of the probe volume, zero when shading does not read it.
    probeData:      u32     // Data of its probes.
    levelFade:      f32     // Threshold of the dithered crossfade of a level of detail. Positive keeps the lower ranks, negative the ranks from its magnitude, zero every pixel.
    casterOffset:   f32     // World distance that a shadow caster moves away from the light: the error of the level that it draws.
    drawSlots:      u32     // Instances of an instanced draw, zero for one instance: `draw` is then the position of the first.
    frame:          u32     // Buffer table entry of the frame record of the pass.
    visibilityDraw: u32     // Position of the draw in the opaque draws of the frame, which the visibility pass stores. The constants of a deformation start on 16 bytes after it.
}

#assert(#sizeof(ForwardPush) == 48)

func frameAt(descriptor: u32)->*const FrameConstants => bufferAt!{FrameConstants}(descriptor)

impl FrameConstants
{
    // Reports whether the rays of the view are parallel.
    mtd const isOrthographic()->bool => .lens.y != 0

    // Whether the surfaces are plain and show the direct light of the scene alone.
    mtd const showsDirectLight()->bool => .lightDirection.w > 0

    // Returns the depth in front of the camera of a fragment at the position `at` on the screen, and its inverse, which is linear there.
    mtd const viewDepth(at: F32x4)->f32 => .isOrthographic() ? .lens.x + at.z * .lens.y : 1 / at.w
    mtd const nearness(at: F32x4)->f32  => .isOrthographic() ? 1 / (.lens.x + at.z * .lens.y) : at.w

    // Returns a vector from a world point toward the camera, of any length: the direction that all the points of an orthographic view
    // share, against the growth of its clip depth.
    mtd const towardCamera(position: F32x3)->F32x3
    {
        if .isOrthographic()
        {
            return [-.viewProjection[0].z, -.viewProjection[1].z, -.viewProjection[2].z]
        }

        return .cameraPosition.xyz - position
    }
}
