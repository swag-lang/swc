#global public

using Core, Core.Math

// Maps the high-dynamic-range scene colors of a frame to the range a display shows.
enum ToneMapper
{
    PbrNeutral     // Khronos PBR Neutral: base colors under neutral light show as authored, highlights roll off.
    Aces           // ACES filmic curve fitted by Stephen Hill, as the glTF Sample Viewer applies it.
    Clamp          // No curve: colors above one are clipped, for checking linear values.
    Agx            // AgX of Troy Sobotka, default look: bright saturated colors fade to white as on film, hues hold.
}

// The exposure of a camera: the factor that scene radiance is multiplied by before tone mapping.
//
// A scale of one shows scene values as they are, which suits the relative light units of the
// renderer's default lighting. [[Prism.Exposure.fromCamera]] and [[Prism.Exposure.fromEv100]]
// derive the scale from a physical camera, for scenes lit in photometric units, with the
// saturation-based sensitivity model of ISO 12232 used by Frostbite and Filament.
struct Exposure
{
    public scale: f32 = 1     // Factor applied to scene radiance, positive.
}

impl Exposure
{
    // Returns the exposure of a camera with an aperture of f-number `aperture`, a shutter open
    // for `shutterTime` seconds, and an ISO `sensitivity`.
    func fromCamera(aperture, shutterTime, sensitivity: f32)->Exposure
    {
        let ev100 = Math.log2(aperture * aperture / shutterTime * 100 / sensitivity)
        return fromEv100(ev100)
    }

    // Returns the exposure of a camera set to the exposure value `ev100`, at ISO 100.
    //
    // Bright sunlight takes about 15, an indoor scene about 7.
    func fromEv100(ev100: f32)->Exposure => {1 / (1.2 * Math.exp2(ev100))}

    // Returns the exposure value at ISO 100 that gives this scale.
    mtd const ev100()->f32 => Math.log2(1 / (1.2 * .scale))

    // Returns this exposure brightened by `stops`, or darkened when `stops` is negative.
    mtd const compensated(stops: f32)->Exposure => {.scale * Math.exp2(stops)}
}

// The glow that bright light spreads around itself in a camera, which lets emissive surfaces and
// highlights brighter than the display read as light.
//
// The frame is blurred by a chain of halvings and widening upsamples (Jimenez 2014, the bloom of
// Call of Duty: Advanced Warfare), every level of which keeps the average of its source, and the
// result replaces `intensity` of the frame: energy moves from bright pixels to their surroundings
// and none is added. Off by default, as in the reference glTF renderers.
struct BloomSettings
{
    public
    {
        intensity: f32          // Share of the frame replaced by its blur, from 0 (off) to 1; about 0.04 looks like a clean lens.
        levels:    u32 = 6      // Levels of the blur chain from half resolution down; each one doubles the glow's reach.
    }
}

// Exposure metered from the frame itself, as the eye or a camera adapts to the light of a scene.
//
// A center- and highlight-weighted histogram of the luminance of the frame, from 2^-16 to 2^16
// times the exposed value, is averaged in log space between two weighted percentiles, which ignore
// the darkest and brightest parts. Center weighting favors the subject, and highlight weighting
// protects bright areas from clipping.
// The average is mapped to the exposure that [[Prism.Exposure.fromEv100]] gives for its EV100,
// clamped and compensated, then approached at `adaptationSpeed`. The manual
// [[Prism.RenderSettings.exposure]] still scales radiance before it is stored, so it should stay
// within a few stops of the result. Off by default: frames of a still scene do not depend on the
// frames before them.
struct AutoExposure
{
    public
    {
        enabled:         bool                // Whether the frame's exposure is metered instead of `RenderSettings.exposure`.
        minEv100:        f32 = -4            // Darkest exposure value: scenes darker than it render darker.
        maxEv100:        f32 = 16            // Brightest exposure value: scenes brighter than it render brighter.
        compensation:    f32                 // Stops added to the metered exposure; positive brightens.
        localStrength:   f32 = 0.25          // Share of the local/global exposure difference applied before tone mapping, from 0 (off) to 1 (full).
        lowPercentile:   f32 = 0.1           // Share of the darkest pixels left out of the average.
        highPercentile:  f32 = 0.9           // Share of pixels, from the darkest, beyond which the brightest are left out.
        adaptationSpeed: f32 = 2             // Rate at which the exposure follows a change, per second; zero adapts at once.
        lockAfterFrames: u32                 // Meter this many frames after scene upload, then hold global exposure and omit local metering. Zero meters continuously.
    }
}

// How a [[Prism.Renderer]] brings a frame rendered below the size of its target up to that size
// ([[Prism.ResolutionSettings]]).
enum Upscaling
{
    Temporal    // Accumulates jittered frames into a history at the target's size, as FSR 2 and TSR do; needs the screen-space passes, and falls back to `Spatial` without them.
    Spatial     // Reconstructs each frame on its own with an edge-preserving Lanczos filter: no history, so nothing ghosts, but no detail beyond the rendered pixels.
}

// The resolution a [[Prism.Renderer]] renders its scene at, and how it reaches the size of its
// target.
//
// The scene passes, from the shadows' screen-space inputs to the transparent pass, run at a render
// size: the target's width and height times a render scale. The largest render size is a number
// of pixels, `maxPixels`, whatever the target's size, so that a frame for a large screen does not
// shade every one of its pixels: a target of 3840 by 2160 with the default budget of 2560 by 1440
// renders at two thirds of its width and height, a target of 1280 by 720 at its own size.
// `maxScale` may lower it further, as a share of the target's size. An upscaler
// ([[Prism.Upscaling]]) then reconstructs the frame at the target's size, a sharpening pass
// restores its contrast, and the passes after it, post-processing, tone mapping, the screen
// overlays of a HUD and the debug views, work at the target's size. A scale of one renders at the
// target's size, as without upscaling.
//
// With `dynamic`, the render scale follows the frame time between the largest render size and
// `minScale` times it ([[Prism.DynamicResolution]]), so that frames stay within `targetMs`;
// otherwise it stays where [[Prism.Renderer.setRenderScale]] puts it, the largest by default. The scale moves by steps of
// [[Prism.DynamicResolution.Step]], so that the render size, and with it the transient images and
// the histories of the scene passes, changes only when a step is crossed; the history of the
// temporal upscaler is at the target's size and survives the change.
//
// Temporal upscaling also biases the levels of the material textures by the logarithm of the
// render scale, so that they keep the detail of the target's size. Devices without compute and
// storage textures render at the target's size.
struct ResolutionSettings
{
    public
    {
        maxPixels: u32 = 2560 * 1440      // Most pixels the scene renders, whatever the target's size; zero for no limit: the quality level sets it.
        maxScale:  f32 = 1                // Largest share of the target's width and height the scene renders at, from 0.25 to 1.
        minScale:  f32 = 0.5              // Share of the largest render size's width and height dynamic resolution may lower it to, from 0 to 1.
        dynamic:   bool                   // Whether the render scale follows the frame time; off by default, so that frames do not depend on timing.
        targetMs:  f32 = 16.6             // Frame time, in milliseconds, that dynamic resolution aims for.
        upscaling: Upscaling = .Temporal  // How a frame rendered below the target's size is brought up to it.
        sharpness: f32                    // Strength of the contrast-adaptive sharpening of the upscaled or anti-aliased frame, from 0 (off) to 1.
    }
}

impl ResolutionSettings
{
    // Smallest render scale the renderer accepts.
    const MinScale = 0.25_f32

    // Returns `scale` clamped to what these settings allow: between `maxScale` and `minScale` times
    // it, both within 0.25 and 1. `maxPixels` does not enter: see
    // [[Prism.ResolutionSettings.forTarget]].
    mtd const clampScale(scale: f32)->f32
    {
        let high = Math.clamp(.maxScale, MinScale, 1)
        let low  = Math.clamp(high * .minScale, MinScale, high)
        return Math.clamp(scale, low, high)
    }

    // Returns these settings for a target of `width` by `height` pixels: `maxScale` lowered so that
    // the render size holds at most `maxPixels` pixels, though not below 0.25.
    mtd const forTarget(width, height: u32)->ResolutionSettings
    {
        var result = deref me
        let pixels = cast(f64, width) * height
        if .maxPixels and pixels > .maxPixels
        {
            let budget = cast(f32, Math.sqrt(.maxPixels / pixels))
            result.maxScale = Math.max(Math.min(Math.clamp(.maxScale, MinScale, 1), budget), MinScale)
        }

        return result
    }
}

// How a [[Prism.Renderer]] computes the light of a frame.
enum RenderMode
{
    Raster          // Rasterized passes at interactive rates: the default.
    PathTraced      // A progressive path tracer, the reference the raster lighting is judged against.
}

// A preset that trades frame time for image quality in raster rendering.
//
// [[Prism.RenderSettings.setQuality]] applies the preset to the largest render size, in pixels,
// which the upscaler brings to the target's size ([[Prism.ResolutionSettings]]), to multisampling,
// screen-space effects, temporal anti-aliasing and shadow budgets. The device may clamp
// unsupported sample counts.
enum RenderQuality
{
    Low         // At most 960 by 540 pixels, single-sampled, without contact shadows, screen-space AO or reflections.
    Medium      // At most 1280 by 720 pixels, reduced screen-space and shadow work at half resolution.
    High        // At most 1920 by 1080 pixels, full standard raster quality.
    UltraHigh   // At most 2560 by 1440 pixels, more samples, full-resolution screen-space effects and larger shadow budgets.
}

// The path tracer of [[Prism.RenderMode.PathTraced]].
//
// Each frame adds `samplesPerFrame` paths per pixel to an average kept while the camera, the
// world, its lights and environment and these settings stay the same, and restarts it when one
// changes, so a still view converges to the light transport of the scene: indirect light of any
// number of bounces, soft shadows of emissive surfaces and of the environment, glossy
// reflections. It traces the metallic-roughness core of the materials (base color, metallic and
// roughness, normal and emissive maps, alpha cutoff, unlit, the specular factor); other
// extensions render as that core. Devices without compute render the raster frame instead.
struct PathTracing
{
    public
    {
        bounces:         u32 = 8     // Surfaces a path may bounce off after the first; paths also end by Russian roulette.
        samplesPerFrame: u32 = 1     // Paths per pixel added each frame.
        maxSamples:      u32         // Paths per pixel after which the image stops changing; zero for no limit.
    }
}

// What a frame shows where no surface is drawn.
enum BackgroundMode
{
    Color           // The background color given to [[Prism.Renderer.render]].
    Environment     // The environment that lights the scene, as seen from the camera.
}

// How a [[Prism.Renderer]] lights a scene and turns its light into display colors.
//
// Surfaces are lit by the renderer's environment ([[Prism.Renderer.setEnvironment]], a neutral
// studio by default), scaled by `environmentIntensity` and turned about the vertical axis by
// `environmentRotation`, plus an optional headlight, a white directional light that comes from
// above and to the left of the viewer wherever the camera stands.
struct RenderSettings
{
    public
    {
        exposure:             Exposure                    // Camera exposure applied to scene radiance.
        toneMapper:           ToneMapper = .PbrNeutral    // Curve from exposed radiance to display range.
        samples:              u32 = 4                     // Samples per pixel of the scene color, for anti-aliasing.
        background:           BackgroundMode = .Color     // What shows where no surface is drawn.
        environmentIntensity: f32 = 1                     // Scale of the environment's radiance, linear.
        environmentRotation:  Angle                       // Counter-clockwise turn of the environment about +Y, seen from above.
        headlight:            f32                         // Irradiance of the headlight on a surface facing it; zero for none.
        neutralLighting:      bool                        // Inspects base colors with a bright, shadow-free camera light, independent of the scene and exposure.
        shadows:              ShadowSettings              // Shadows of the scene's punctual lights.
        globalIllumination:   GlobalIlluminationSettings  // Diffuse indirect light from ray-traced probe volumes.
        screenSpace:          ScreenSpaceSettings         // Ambient occlusion, reflections and diffuse light from the screen (std.prism.023).
        contactShadows:       ContactShadowSettings       // Short screen-space shadows for the brightest directional scene light.
        tracedReflections:    TracedReflectionSettings    // Glossy reflections traced through the scene, beside the screen-space ones (std.prism.023).
        resolution:           ResolutionSettings          // Render size below the target's, and how the frame is upscaled to it.
        bloom:                BloomSettings               // Glow around light brighter than the display.
        autoExposure:         AutoExposure                // Exposure metered from the frame, instead of `exposure`.
        mode:                 RenderMode = .Raster        // Rasterized frames, or the path traced reference; set before uploading the scene.
        pathTracing:          PathTracing                 // Paths of the path traced mode.
        emissiveLights:       bool                        // Whether emissive surfaces light the opaque surfaces of the raster frame, through shadow rays; set before uploading the scene.
        drawsPerList:         u32 = 2048                  // Fewest draws a part of a pass records when a pass of many draws is recorded and translated in parallel parts; zero records every pass whole.
    }
}

impl RenderSettings
{
    // Sets the rendering and post-processing budgets of `quality` while preserving exposure and background.
    //
    // The preset sets the largest render size, in pixels, and the share of it dynamic resolution
    // may lower it to, without turning dynamic resolution on, and the sharpening of the upscaled
    // frame. A target smaller than the largest render size renders at its own size.
    // All presets enable probe and screen-space diffuse global illumination, subtle bloom at 0.025 and metered
    // exposure; all but Low enable contact shadows.
    // Use this before uploading the scene so the renderer can build its traced geometry.
    // Callers may override individual fields afterwards when a scene needs a different tradeoff.
    // Devices clamp multisampling to a supported count.
    mtd setQuality(quality: RenderQuality)
    {
        .globalIllumination.enabled = true
        .globalIllumination.raysPerProbe = 64
        .screenSpace.enabled = true
        .screenSpace.diffuse.enabled = true
        .screenSpace.temporal.blend = 0.05
        .screenSpace.occlusion.enabled = quality != .Low
        .screenSpace.reflections.enabled = quality != .Low
        .screenSpace.diffuse.resolution = .Half
        .screenSpace.diffuse.iterations = 32
        .resolution.sharpness = 0.25
        .bloom.intensity = 0.025
        .autoExposure.enabled = true
        .contactShadows.enabled = quality != .Low
        .contactShadows.resolution = quality == .UltraHigh ? .Full : .Half
        .contactShadows.samples = 8

        switch quality
        {
        case .Low:
            .resolution.maxPixels = 960 * 540
            .resolution.maxScale  = 1
            .resolution.minScale  = 0.67
            .samples = 1
            .shadows.enabled      = false
            .globalIllumination.rayBudget = 16384
            .screenSpace.diffuse.iterations = 16
            .screenSpace.diffuse.samples = 1
            .screenSpace.antiAliasing.enabled = false

        case .Medium:
            .resolution.maxPixels = 1280 * 720
            .resolution.maxScale  = 1
            .resolution.minScale  = 0.67
            .samples = 2
            .shadows.enabled         = true
            .shadows.atlasSize       = 2048
            .shadows.cascadeCount    = 2
            .shadows.cascadeSize     = 512
            .shadows.localViews      = 24
            .shadows.localMaxSize    = 512
            .shadows.localMinSize    = 64
            .shadows.softShadows     = false
            .shadows.maxPenumbra     = 8
            .globalIllumination.rayBudget = 32768
            .screenSpace.diffuse.samples = 2
            .contactShadows.samples = 6
            .screenSpace.occlusion.resolution   = .Half
            .screenSpace.occlusion.slices       = 1
            .screenSpace.occlusion.steps        = 4
            .screenSpace.reflections.resolution = .Half
            .screenSpace.reflections.iterations = 32
            .screenSpace.reflections.samples    = 2
            .screenSpace.antiAliasing.enabled   = false
            .screenSpace.antiAliasing.clipGamma = 1

        case .High:
            .resolution.maxPixels = 1920 * 1080
            .resolution.maxScale  = 1
            .resolution.minScale  = 0.67
            .samples = 4
            .shadows.enabled         = true
            .shadows.atlasSize       = 4096
            .shadows.cascadeCount    = 4
            .shadows.cascadeSize     = 1024
            .shadows.localViews      = 48
            .shadows.localMaxSize    = 1024
            .shadows.localMinSize    = 128
            .shadows.softShadows     = true
            .shadows.maxPenumbra     = 16
            .globalIllumination.rayBudget = 65536
            .screenSpace.diffuse.samples = 4
            .screenSpace.occlusion.resolution   = .Half
            .screenSpace.occlusion.slices       = 2
            .screenSpace.occlusion.steps        = 6
            .screenSpace.reflections.resolution = .Half
            .screenSpace.reflections.iterations = 64
            .screenSpace.reflections.samples    = 4
            .screenSpace.antiAliasing.enabled   = true
            .screenSpace.antiAliasing.clipGamma = 1

        case .UltraHigh:
            .resolution.maxPixels = 2560 * 1440
            .resolution.maxScale  = 1
            .resolution.minScale  = 0.67
            .samples = 8
            .shadows.enabled         = true
            .shadows.atlasSize       = 4096
            .shadows.cascadeCount    = 4
            .shadows.cascadeSize     = 1024
            .shadows.localViews      = 96
            .shadows.localMaxSize    = 1024
            .shadows.localMinSize    = 128
            .shadows.softShadows     = true
            .shadows.maxPenumbra     = 24
            .globalIllumination.rayBudget = 131072
            .screenSpace.diffuse.samples = 8
            .screenSpace.occlusion.resolution   = .Full
            .screenSpace.occlusion.slices       = 4
            .screenSpace.occlusion.steps        = 8
            .screenSpace.reflections.resolution = .Full
            .screenSpace.reflections.iterations = 96
            .screenSpace.reflections.samples    = 8
            .contactShadows.samples             = 12
            .screenSpace.antiAliasing.enabled   = true
            .screenSpace.antiAliasing.clipGamma = 0.8
        }
    }
}
