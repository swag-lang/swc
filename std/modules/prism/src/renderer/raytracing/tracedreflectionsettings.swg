#global #[Swag.StrictSafety]
#global public

using Core

// Glossy reflections traced through the scene (std.prism.023): specular light
// gathered along rays drawn from each surface's GGX lobe, reused between neighbors and
// accumulated over frames. Screen-space tracing runs first and scene traversal fills its misses.
//
// A ray that hits a surface brings its emission, the punctual lights with traced shadows, and the
// probe volume's light for further bounces. A miss brings the environment. Up to
// [[Prism.TracedReflectionSettings.screenRoughness]], screen-space hits supply the portion of the
// lobe they cover. When scene rays also reach that roughness, they take over smoothly across up
// to 0.1 of perceptual roughness. The probe volume supplies rough lobes beyond the tracing limit
// where it has coverage.
//
// They read the G-buffer of the screen-space lighting, so they run in frames that run it
// ([[Prism.ScreenSpaceSettings.enabled]]) over a scene uploaded for tracing. Rays use hardware
// queries when available and walk the scene's BVH in compute otherwise.
// `High` and `UltraHigh` enable them: their history makes each frame depend on the frames
// before it, so `Reference` does not.
struct TracedReflectionSettings
{
    public
    {
        #[AppliesOnLoad, Gui.Properties.Description("Applies when a scene is next loaded.")]
        enabled:         bool            // Whether frames trace them, where the device can; set by `High` and `UltraHigh`.
        resolution:      ScreenSpaceResolution = .Half     // Resolution of the traced rays and of their resolve; the accumulation upsamples it.
        maxRoughness:    f32  = 1        // Roughest perceptual roughness that traces rays; rougher surfaces keep the fallback.
        screenRoughness: f32  = 0.4      // Roughest perceptual roughness whose reflections keep the screen-space hits.
        distance:        f32  = 100      // Longest ray, in meters.
        samples:         u32  = 6        // Maximum ray samples per texel in the spatial resolve, from 1 to 8.
        minWeight:       f32             // Minimum neighbor weight as a fraction of the center ray's weight.
        roughnessFade:   f32             // Perceptual roughness range below the cutoff that fades to probe reflections.
        frontLayer:      bool = true     // Whether transparent surfaces trace their own reflections.
    }
}
