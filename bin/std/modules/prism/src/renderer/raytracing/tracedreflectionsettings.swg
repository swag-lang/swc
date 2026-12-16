#global public

using Core

// Glossy reflections traced through the scene (std.prism.023): specular light
// gathered along rays drawn from each surface's GGX lobe, reused between neighbors and
// accumulated over frames, for the rough lobes and for the rays the screen-space reflections miss.
//
// A ray that hits a surface brings its emission, the punctual lights with traced shadows, and the
// probe volume's light for every further bounce; a ray that misses brings the environment. Where a
// surface traces rays, its reflection no longer falls back to the probes or the environment: up
// to `screenRoughness`, the screen-space reflections keep the share of the lobe their hits cover
// and the traced rays light the rest; above it, the traced rays light the whole lobe.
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
        enabled:         bool          // Whether frames trace them, where the device can; set by `High` and `UltraHigh`.
        resolution:      ScreenSpaceResolution = .Half     // Resolution of the traced rays and of their resolve; the accumulation upsamples it.
        maxRoughness:    f32 = 1       // Roughest perceptual roughness that traces rays; rougher surfaces keep the fallback.
        screenRoughness: f32 = 0.4     // Roughest perceptual roughness whose reflections keep the screen-space hits.
        distance:        f32 = 100     // Longest ray, in meters.
        samples:         u32 = 6       // Rays of neighboring pixels a mirror lobe reuses, from 1 to 8; rougher lobes reuse more, up to twelve.
    }
}
