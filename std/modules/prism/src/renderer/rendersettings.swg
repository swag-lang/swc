#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// Marks a setting that the renderer reads only when it uploads a scene, such as the probe volumes
// of global illumination or the traced geometry of reflections.
//
// Changing it never reloads a scene: the change applies when the next scene is handed over.
// [[Prism.ViewOptions]] tells it on the row of each such setting whose value differs from the
// one the shown scene was uploaded with.
attr AppliesOnLoad()

// Maps the high-dynamic-range scene colors of a frame to the range a display shows.
enum ToneMapper
{
    PbrNeutral     // Khronos PBR Neutral: base colors under neutral light show as authored, highlights roll off.
    Aces           // ACES filmic curve fitted by Stephen Hill, as the glTF Sample Viewer applies it.
    Clamp          // No curve: colors above one are clipped, for checking linear values.
    Agx            // AgX of Troy Sobotka, default look: bright saturated colors fade to white as on film, hues hold.
    AgxPunchy      // AgX with its Punchy look: the same curve with deeper shadows and stronger color, for natural scenes.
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
// and none is added. The spread set at 1080 lines is preserved as the view approaches 2160 lines.
// Zero in `Reference`, as in the reference glTF renderers; every other level
// sets a subtle 0.025.
struct BloomSettings
{
    public
    {
        intensity: f32         // Share of the frame replaced by its blur, from 0 (off) to 1; about 0.04 looks like a clean lens.
        levels:    u32 = 6     // Levels from half resolution down at 1080 lines. Each additional level doubles the glow's reach. Ignored with `lobes`.
        #[Gui.Properties.Description("Adds the glow to the frame instead of replacing a share of the frame by it")]
        adds:      bool        // Adds the blur to the frame, which then keeps its own light, instead of replacing a share of it.
        #[Gui.Properties.Hidden, Serialization.NoSerialize]
        lobes:     [..] const BloomLobe = []     // Shape of the glow as a sum of blurs. Empty weighs every level alike. The settings borrow the slice, and do not save it.
    }
}

// One blur of a glow.
struct BloomLobe
{
    public
    {
        radius: f32     // Standard deviation of the blur, in widths of the frame.
        weight: f32     // Weight of the blur beside the other lobes.
    }
}

// Optical defocus of a perspective view, applied to linear scene color before tone mapping.
//
// The vertical field of view and a 24 mm sensor height determine the focal length. The effect
// uses the nearest opaque depth, including masked surfaces. Transparent surfaces are blurred
// with the depth behind them. Orthographic and neutral views, and devices without compute and
// sampleable depth for the frame, keep the resolved image.
struct DepthOfFieldSettings
{
    public
    {
        enabled:       bool            // Whether the camera defocuses the image. Off by default.
        aperture:      f32 = 2.8       // Aperture as a finite, positive f-number. Lower values give more blur.
        focusDistance: f32 = 5         // Axial distance to the plane in focus, in meters. Must exceed the focal length.
    }
}

// Shutter blur of camera and surface motion, applied to linear scene color before tone mapping.
//
// The shutter interval is centered on the current pose and measured as a fraction of the interval
// between frames. Opaque and masked surfaces supply motion. Translucent pixels share the motion
// of the surface behind them. The filter uses the resolved image when the view has no previous
// frame or the device cannot draw the required motion and depth buffers.
struct MotionBlurSettings
{
    public
    {
        enabled:      bool            // Whether the camera records motion during its exposure. Off by default.
        shutterAngle: f32 = 180       // Shutter angle in degrees, from zero to 360. Zero closes the interval.
    }
}

// Participating media in the scene: height-shaped density, detail noise the wind carries, and
// light scattered from the scene's lights and the sky, held in a volume aligned with the camera
// frustum.
//
// The volume has one column of cells per `tileSize` by `tileSize` scene pixels and `slices` cells
// in depth, spaced exponentially up to `maxDistance`. Each frame lights every cell in front of the
// farthest visible depth of its column at a jittered point and blends it with the cell's
// reprojected history, integrates the columns front to back, and blends the result over the
// opaque scene with one filtered read at each pixel's depth, before transparent surfaces, which
// read it at their own depth; a surface that only transmits shows the fogged scene behind it.
// The cost follows the cell count, not the frame size, and drops where walls hide the distance.
// Requires compute, sampled-depth and volume-texture support; enabling it also asks Prism for the
// G-buffer when screen-space lighting is off.
//
// Every directional light scatters into each cell, occluded by its shadow cascades, or by the
// visible screen depth without them, where off-screen and translucent blockers do not shadow it.
// Up to `localLights` lights of the cell's cluster in the light grid scatter too, with their
// shadows when `localShadows` is set. Without lights in the world, the headlight stands in.
// The surroundings light each cell too: the probe volume's radiance where it covers the cell, so
// that walls and roofs shade the medium they enclose, and the sky's average radiance elsewhere.
// Light reaching a cell has crossed the height profile on its way, which dims a sun under a dense
// layer; the share it lost scatters once more, evenly in every direction, which keeps thick fog
// bright, as multiple scattering does. With `dimsSunlight`, surfaces receive the directional light
// the profile lets through, up to `maxDistance` toward the light; the light it scatters does not
// reach them, so a uniform medium, which no height bounds, darkens them.
//
// Past `maxDistance`, the medium goes on as its height profile up to each surface or to the
// `horizon`, whichever is nearer. The directional lights, headlight and sky light it there without
// shadows. A horizon inside the volume leaves the fog of the volume intact.
//
// [[Prism.FogVolume]] regions of a world add their density to the height profile, the nearest
// [[Prism.MaxFogVolumes]] that reach `maxDistance`.
struct VolumetricFogSettings
{
    public
    {
        enabled:              bool                        // Enables integration when the view has height fog, local fog or volumetric particles.
        density:              f32                         // Extinction per world unit at `baseHeight`; zero leaves the medium to the world's fog volumes.
        baseHeight:           f32                         // World-space height where the density is `density`.
        heightFalloff:        f32     = 0.08              // Density decay above `baseHeight`; zero keeps it uniform.
        albedo:               f32     = 0.9               // Share of the extinction that scatters light rather than absorbing it, from 0 to 1.
        anisotropy:           f32     = 0.65              // Henyey-Greenstein bias toward light, from -0.95 to 0.95.
        ambient:              f32     = 1                 // Scale of the surrounding light the medium scatters, from the probes or the sky.
        maxDistance:          f32     = 120               // Depth of the far end of the volume, in world units.
        horizon:              f32     = 4000              // Ray distance where the fog beyond the volume ends, in world units. Zero ends the fog at the volume.
        dimsSunlight:         bool                        // Whether directional light reaching surfaces is dimmed by the height profile it crosses, as the medium's own light is.
        tileSize:             u32     = 16                // Requested scene pixels per cell column, from 4 to 32. The grid budget can coarsen it.
        slices:               u32     = 64                // Cells along the depth of each column, from 16 to 128.
        gridMemoryBudget:     u64     = 256 * 1024 * 1024  // Logical bytes for one view's fog textures, including optional extinction. Keeps at least one column.
        temporalBlend:        f32     = 0.08              // Minimum current-frame share after reprojection, from 0 to 1.
        noiseStrength:        f32     = 0.35              // Density variation from world-space detail noise, from 0 to 1; zero skips the noise.
        wind:                 Vector3 = {0.6, 0, 0.3}     // World units per second the noise drifts by.
        localLights:          u32     = 8                 // Most point, spot and area lights each cell scatters, up to 32; zero for none.
        localShadows:         bool    = true              // Whether local lights read their shadow views in the medium.
        particleLimit:        u32     = 16                // Most visible volumetric particles per view, from 0 to 16.
        particleSelfShadows:  bool    = true              // Attenuates the dominant direct light through visible particle media.
        particleDepthSamples: u32     = 1                 // Stable samples through the depth of an occupied cell, one or two.
        inscattering:         FogInscattering             // Scene-authored light for the fog, when enabled.
    }
}

impl VolumetricFogSettings
{
    // Returns whether a frame has anything to integrate: the fog is enabled, and the height
    // profile holds a density or the world holds `volumes` fog volumes. A fog that is enabled
    // without a medium costs nothing.
    mtd const hasMedium(volumes: u64)->bool => .enabled and (.density > 0 or volumes != 0)
}

// Scene-authored fog light as linear RGB radiance.
//
// The ambient color replaces sky and probe lighting in the fog. The directional color
// replaces directional lighting there with a lobe toward the brightest directional light.
// The view applies both colors over the integrated fog, including its continuation beyond the grid.
// Local lights and particle emission still contribute to the volume.
struct FogInscattering
{
    public enabled:                  bool        // Uses these colors for fog inscattering.
    public color:                    Vector3     // Ambient light the medium scatters in every direction.
    public directionalColor:         Vector3     // Light scattered along the lobe toward the brightest directional light.
    public directionalExponent:      f32 = 4     // Cosine lobe exponent, clamped to 0.001 through 128.
    public directionalStartDistance: f32         // Distance along a view ray before it gathers directional light, in world units.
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
// within a few stops of the result. Every level but `Reference` meters it: the frames of a still
// scene then depend on the frames before them. Color gain, power, saturation, shadow grading and
// the film curve also apply to manually exposed frames.
struct AutoExposure
{
    public
    {
        enabled:         bool                    // Whether the frame's exposure is metered instead of `RenderSettings.exposure`.
        minEv100:        f32     = -4            // Darkest exposure value: scenes darker than it render darker.
        maxEv100:        f32     = 16            // Brightest exposure value: scenes brighter than it render brighter.
        compensation:    f32                     // Stops added to the metered exposure; positive brightens.
        middleGray:      f32     = 0.125 / 1.2   // Exposed luminance that the metered average takes, before `compensation`.
        localStrength:   f32     = 0.125         // Share of the local/global exposure difference applied before tone mapping, from 0 (off) to 1 (full).
        lowPercentile:   f32     = 0.1           // Share of the darkest pixels left out of the average.
        highPercentile:  f32     = 0.9           // Share of pixels, from the darkest, beyond which the brightest are left out.
        saturation:      f32     = 1             // Linear color saturation before tone mapping. Zero gives gray.
        colorGain:       Vector3 = {1, 1, 1}     // Linear RGB gains after exposure and before tone mapping.
        colorPower:      Vector3 = {1, 1, 1}     // Positive RGB exponents applied before the gains.
        shadowSaturation: f32    = 1             // Color saturation in the shadows, before the global saturation.
        shadowPower:     Vector3 = {1, 1, 1}     // RGB exponents at black, blended into the main correction.
        shadowGain:      Vector3 = {1, 1, 1}     // RGB gains of the shadow correction.
        localContrast:   Vector3                 // Local shadow, highlight and detail contrast about a gray of 18%, which `compensation` moves. Zero uses localStrength.
        shadowRange:     f32                     // Upper luminance of the shadow correction. Zero disables it.
        filmCurve:       Vector3                 // Optional log film slope, toe and shoulder for the neutral mapper. Zero keeps its standard curve.
        meterFocus:      f32     = 0.5           // Extra weight of the center of the frame, then of its highlights, in the average. Zero weighs all pixels alike.
        meterSurfaces:   bool                    // Meter pixels with geometry when the frame provides single-sample depth.
        adaptationSpeed: f32     = 2             // Rate at which the exposure follows a change, per second; zero adapts at once.
    }
}

internal impl AutoExposure
{
    mtd const adaptsLocally()->bool => .localStrength > 0 or .localContrast.z > 0
}

// How a [[Prism.Renderer]] brings a frame rendered below the size of its target up to that size
// ([[Prism.ResolutionSettings]]).
enum Upscaling
{
    Temporal     // Accumulates jittered frames into a history at the target's size, as FSR 2 and TSR do; needs the screen-space passes, and falls back to `Spatial` without them.
    Spatial      // Reconstructs each frame on its own with an edge-preserving Lanczos filter: no history, so nothing ghosts, but no detail beyond the rendered pixels.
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
// With `dynamic`, the render scale follows GPU timings between the largest render size and
// `minScale` times it ([[Prism.DynamicResolution]]), to hold [[Prism.RenderSettings.targetFps]]. The
// lower bound takes priority over the target when the GPU cannot meet both. A quality level sets
// both bounds and leaves `dynamic` to the caller. On an output resize,
// the renderer carries the previous scene pixel budget into the new bounds before using fresh
// timings. In fixed mode, [[Prism.Renderer.setRenderScale]] selects the scale, the largest by default.
// The scale moves by steps of [[Prism.DynamicResolution.Step]]. Across those steps the temporal
// upscaler keeps its target-sized history and reprojects using the previous depth grid, as do
// the temporal lighting passes. With temporal anti-aliasing and dynamic temporal upscaling, the
// same reconstruction also runs at full scale, preserving its history when the scale reaches one.
//
// Temporal upscaling also biases the levels of the material textures by the logarithm of the
// render scale, so that they keep the detail of the target's size. Devices without compute and
// storage textures render at the target's size.
struct ResolutionSettings
{
    public
    {
        maxPixels: u32       = 2560 * 1440     // Most pixels the scene renders, whatever the target's size; zero for no limit: the quality level sets it.
        maxScale:  f32       = 1               // Largest share of the target's width and height the scene renders at, from 0.25 to 1.
        minScale:  f32       = 1               // Share of the largest render size's width and height that adaptive resolution may lower it to, from 0 to 1. One keeps the size fixed: the quality level sets it.
        #[Gui.Properties.Name("Adaptive Resolution")]
        dynamic:   bool      = true            // Whether the render scale goes down to `minScale` when the GPU misses the target frame rate. No quality level changes it.
        upscaling: Upscaling = .Temporal       // How a frame rendered below the target's size is brought up to it.
        sharpness: f32                         // Strength of the contrast-adaptive sharpening of the upscaled or anti-aliased frame, from 0 (off) to 1.
    }
}

impl ResolutionSettings
{
    // Smallest render scale the renderer accepts.
    const MinScale = 0.25_f32

    // Returns whether the frame time may move the render scale: `dynamic` is on, and the bounds leave it room.
    mtd const isAdaptive()->bool => .dynamic and .clampScale(0) < .clampScale(1)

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
            result.maxScale = Math.clamp(Math.clamp(.maxScale, MinScale, 1), MinScale, budget)
        }

        return result
    }
}

// A preset that trades frame time for image quality, or that renders the same image every time.
//
// It says how well a frame is drawn. What the frame shows of the scene is a separate choice, its [[Prism.RenderMode]]: every
// mode can be drawn at every level.
//
// [[Prism.RenderSettings.setQuality]] applies the preset to the largest render size, in pixels,
// which the upscaler brings to the target's size ([[Prism.ResolutionSettings]]), to multisampling,
// screen-space effects, volumetric scattering, temporal anti-aliasing and shadow budgets. The
// device may clamp unsupported sample counts.
//
// A level turns a technique on whenever its budget allows it; whether the technique then costs
// anything follows the scene and the device. Fog runs only where a medium exists, emissive
// lighting only where a surface emits, traced passes only where the device traces rays.
// `Reference` is the one preset that is about repeatable frames rather than what they cost.
enum RenderQuality
{
    Low           // At most 960 by 540 pixels, single-sampled, without contact shadows, screen-space AO or reflections.
    Medium        // At most 1280 by 720 pixels, reduced screen-space and shadow work at half resolution.
    High          // At most 1920 by 1080 pixels, full standard quality, single-sampled through the visibility buffer with temporal anti-aliasing, and traced reflections.
    UltraHigh     // At most 2560 by 1440 pixels, as `High` with more effect samples, full-resolution screen-space effects and larger shadow budgets.
    Reference     // Four samples at the target's size, up to 2560 by 1440 pixels, with the direct lighting only: no effect keeps a history, nothing reads the clock, so a frame depends on the scene and the camera alone. For tests, goldens and captures.
}

impl RenderQuality
{
    // Returns the English name of the preset, as the HUD of a view shows it.
    mtd const displayName()->string
    {
        switch me
        {
        case .Low:       return "Low"
        case .Medium:    return "Medium"
        case .High:      return "High"
        case .UltraHigh: return "Ultra High"
        case .Reference: return "Reference"
        }
    }
}

// What a frame shows where no surface is drawn.
enum BackgroundMode
{
    Color           // The background color given to [[Prism.Renderer.render]].
    Environment     // The environment that lights the scene, as seen from the camera.
}

// Selects the atmospheric scattering profile of the procedural sky.
enum SolarAtmosphere
{
    Clear           // Thin air with little aerosol scattering.
    Terrestrial     // Earth-like air with moderate aerosol scattering.
    Hazy            // Dense aerosol scattering and a warmer horizon.
}

// Clear-sky daylight at the equinox at 20 degrees north, enabled by default at terrestrial noon.
// Noon follows the horizontal bearing of the first directional light, or +Z if none has a
// horizontal bearing. +Y is up.
struct SolarSkySettings
{
    public
    {
        enabled:    bool            = true             // Lights the scene with the sky. Replaces its first directional light, or adds one if needed.
        hour:       f32             = 12               // Local solar time in decimal hours, clamped to 6 through 18. Non-finite values use noon.
        atmosphere: SolarAtmosphere = .Terrestrial     // Scattering profile of the dome and direct sun.
        sunColor:   Vector3         = {1, 1, 1}        // Linear tint applied to the procedural direct light and dome.
    }
}

internal const MaxChromaticAberration = 8.0_f32

// How a [[Prism.Renderer]] lights a scene and turns its light into display colors.
//
// Surfaces are lit by a terrestrial solar atmosphere by default, or by the renderer's environment
// ([[Prism.Renderer.setEnvironment]]) when the solar sky is disabled. The environment is scaled by
// `environmentIntensity` and turned about +Y by `environmentRotation`. An optional white
// headlight comes from above and left of the viewer, wherever the camera stands. Scene directional
// lights are direct sources too; Prism evaluates the four brightest in lighting, shadows and
// global illumination.
struct RenderSettings
{
    public
    {
        #[Gui.Properties.Name("Render Mode")]
        mode: RenderMode = .Lit     // What the frame shows of the scene, at any quality level. Select it with [[Prism.RenderSettings.inMode]], which also turns off what the mode leaves out.
        #[Gui.Properties.Category("Camera")]
        exposure:   Exposure           // Camera exposure applied to scene radiance.
        toneMapper: ToneMapper = .PbrNeutral     // Curve from exposed radiance to display range.
        samples:    u32        = 4     // Requested samples per pixel for anti-aliasing, limited by the scene attachments.
        depthOfField: DepthOfFieldSettings     // Optional optical defocus using the camera's opaque depth.
        motionBlur:   MotionBlurSettings       // Optional shutter blur of camera and surface motion.
        vignetteStops: f32                      // Optical falloff at the sensor corners in stops, from 0 to 4. Zero disables it.
        chromaticAberration: f32                // Red and blue displacement from green at each corner, in output pixels from 0 to 8. Zero disables it.
        filmGrain:    f32                       // Strength of the animated monochrome grain on the tone-mapped scene, from 0 to 1. Zero disables it.
        #[Gui.Properties.Category("Environment")]
        background:           BackgroundMode = .Color     // What shows where no surface is drawn.
        environmentIntensity: f32 = 1     // Scale of the environment's radiance, linear.
        useSceneEnvironmentIntensity: bool = true        // Multiply by the scene's authored or animated environment intensity.
        useSceneAtmosphere: bool = true                   // Draw the visible sky from the scene's atmospheric directional lights.
        environmentBackgroundIntensity: f32 = -1         // Visible radiance of the background. Negative uses environmentIntensity.
        environmentBackgroundTint: Vector3 = Vector3.One  // Linear tint applied only to the visible environment.
        environmentRotation:  Angle       // Counter-clockwise turn of the environment about +Y, seen from above.
        headlight:            f32         // Irradiance of the headlight on a surface facing it; zero for none.
        #[Gui.Properties.Category("Lighting")]
        shadows:            ShadowSettings                 // Shadows of the scene's punctual lights.
        globalIllumination: GlobalIlluminationSettings     // Diffuse indirect light from ray-traced probe volumes.
        screenSpace:        ScreenSpaceSettings            // Ambient occlusion, reflections and diffuse light from the screen (std.prism.023).
        contactShadows:     ContactShadowSettings          // Short screen-space shadows for the brightest directional scene light.
        volumetricFog:      VolumetricFogSettings          // Height-shaped participating media in a camera-aligned volume, lit by the scene and its surroundings.
        tracedReflections:  TracedReflectionSettings       // Glossy reflections traced through the scene, beside the screen-space ones (std.prism.023).
        #[Gui.Properties.Category("Image")]
        targetFps:    f32 = 30               // Frames per second the renderer aims for. Adaptive resolution lowers the render scale to hold it, and streaming and shadow updates take shares of its frame time. It is not a limit, and no quality level changes it. Zero aims for none.
        resolution:   ResolutionSettings     // Render size below the target's, and how the frame is upscaled to it.
        bloom:        BloomSettings          // Glow around light brighter than the display.
        autoExposure: AutoExposure           // Exposure metered from the frame, instead of `exposure`.
        colorLutIntensity: f32 = 1            // Blend with the loaded SDR color LUT, from zero to one.
        #[AppliesOnLoad, Gui.Properties.After("tracedReflections"), Gui.Properties.Description("Applies when a scene is next loaded.")]
        emissiveLights: bool     // Whether emissive surfaces light the opaque surfaces of the raster frame, through shadow rays; set before uploading the scene.
        #[Gui.Properties.Category("Performance")]
        drawsPerList:      u32  = 2048     // Fewest draws a part of a pass records when a pass of many draws is recorded and translated in parallel parts; zero records every pass whole. With `balanceLists`, only until the pass is measured.
        balanceLists:      bool = true     // Whether a measured pass of many draws is cut into parts of equal measured cost, sized to the workers, instead of parts of `drawsPerList` draws.
        aliasTransients:   bool = true     // Whether the transient targets, textures and buffers of a frame whose lifetimes do not overlap share memory, leaving a transient undefined after its last pass; see [[Prism.TransientMemoryStats]].
        virtualTextureStreaming: bool     // Loads missing pages of bound virtual base-color maps before a view draws, within a renderer-wide budget. See [[Prism.Renderer.bindVirtualBaseColor]].
        gpuLightClusters:  bool            // Whether a compute pass lists the lights of each cluster on a device with compute, instead of the CPU; the lists are the same, but for a light that touches a cluster to within a rounding.
        gpuCulling:        bool            // Whether a compute pass culls the camera's opaque instances drawn at full detail against the view, on a device with compute and indirect draws, and the opaque passes draw them with one indirect draw per primitive, the shadow casters too with `gpuShadowCulling`; deformed, transparent and detail-level draws and picking stay on the CPU. While images stream, the pass also measures the instances it keeps for their streaming, read back a few frames later.
        gpuOcclusion:      bool = true     // Enables two-phase culling against the initial scene depth. A large, stable classic view that measures no hidden geometry uses the frustum pass until it changes or probes again. Both paths preserve current visible coverage. The pyramid needs readable, single-sampled screen-space depth or a supported scene depth sample count in the forward path.
        gpuShadowCulling:  bool = true     // Whether `gpuCulling` also culls the casters of the shadow views: one compute pass tests the instances against every shadow view that is drawn again, and each view draws the primitives the camera culls on the GPU with one indirect draw per primitive. The shadow maps are those of the CPU culling: the casters are those the view's frustum keeps; the thin casters that filter light stay on the CPU.
        visibilityBuffer:  bool            // Whether a single-sampled scene shades its opaque and masked draws that are not skinned or morphed from a buffer of their draw and triangle at each pixel, once per pixel, instead of drawing them again in the forward pass. Needs `DeviceFeatures.primitiveIds`; a frame without it, or with several samples, draws through the forward pass. With `gpuCulling`, the instances culled on the GPU are drawn into the buffer, in both phases of `gpuOcclusion`, and resolved like the others, and so are the clusters of streamed meshes the GPU cuts.
        softwareRaster:    bool            // Whether a frame through the `visibilityBuffer` rasterizes the groups of small triangles of its opaque and alpha-masked, undeformed draws in a compute pass into a 64-bit buffer of depth and triangle per pixel, testing a masked material's alpha at each pixel center, and draws the groups of larger triangles and the triangles that cross the view's edge through the hardware. A masked draw with vertex colors or a second set of coordinates stays on the hardware. Needs `DeviceFeatures.fragmentInt64Atomics`, `compute` and `indirect`; a frame without them draws every triangle through the hardware, and the images are those of the visibility buffer. With `gpuCulling`, the first lists of the instances and clusters the GPU culls or cuts are rasterized the same way, through an indirect dispatch.
        meshShaders:       bool            // Whether every pass of the camera that draws the opaque clusters of streamed meshes (the depth prepass, the `visibilityBuffer`, the G-buffer of the screen-space lighting and the forward pass) draws them through task and mesh stages instead of one indexed draw per cluster. A task invocation skips a cluster outside the view, one whose triangles all face away from the camera (its normal cone, where back faces are culled), and, in the forward pass of a frame that can reduce its depth to a pyramid (as `gpuOcclusion` does), one hidden behind what the frame drew first; with `gpuCulling`, the clusters the GPU cuts are drawn by one indirect mesh task draw per bucket of the cut, which tests the frustum and the pyramid itself. Needs `DeviceFeatures.meshShaders`; the images are those of the indexed draws. The shadow casters the GPU cuts take the same stages.
        shadowMeshShaders: bool            // Whether the shadow casters the GPU cuts draw through task and mesh stages without `meshShaders`: the task stage skips the clusters outside each page of the virtual shadow maps, which an indexed draw cannot. The camera then draws one indexed draw per cluster, whose vertices the hardware shades once.
        #[Gui.Properties.After("headlight")]
        solarSky: SolarSkySettings     // Procedural atmosphere and primary direct sun, enabled by default.
    }
}

impl RenderSettings
{
    // Time of a frame in milliseconds at the default [[Prism.RenderSettings.targetFps]].
    internal const DefaultTargetMs = 1000.0_f32 / 30

    // Returns the time of a frame in milliseconds at [[Prism.RenderSettings.targetFps]], or zero without a target.
    mtd const targetMs()->f32 => .targetFps > 0 and Math.isFinite(.targetFps) ? 1000 / .targetFps : 0

    // Sets the rendering and post-processing budgets of `quality` while preserving exposure, background and [[Prism.RenderSettings.mode]].
    //
    // It also preserves the frame rate and the choice to adapt to it: [[Prism.RenderSettings.targetFps]] and
    // [[Prism.ResolutionSettings.dynamic]] mean the same at every level.
    //
    // The preset sets a pixel budget, a minimum scale and the sharpening of the upscaled frame.
    // [[Prism.DynamicResolution]] starts at the largest size the target and budget allow.
    // The minimum on each axis is 50% of that size for `Low` and `High`, 60% for `Medium` and
    // `UltraHigh`. `Reference` stays at the largest size.
    //
    // Every level but `Reference` enables every technique that a scene or a device can make free
    // when it has no use for it: probe and screen-space diffuse global illumination, subtle bloom
    // at 0.025, metered exposure, volumetric scattering (which runs only where a medium exists,
    // [[Prism.VolumetricFogSettings.density]] or a [[Prism.FogVolume]]), emissive lighting (which
    // traces only where a surface emits) and the GPU culling and light clusters (which run only
    // on a device with compute and indirect draws). All but `Low` enable contact shadows and
    // temporal anti-aliasing, and draw a single-sampled scene through the `visibilityBuffer`, so
    // that a camera draws its triangles once. `High` and `UltraHigh` enable traced reflections and
    // [[Prism.FinalGatherMode.Adaptive]], use the `softwareRaster` of small triangles, and draw the
    // clusters of streamed shadow casters through the `shadowMeshShaders`. The temporal pass and the
    // upscaler leave no work to multisampling; a frame on a device without `DeviceFeatures.primitiveIds`,
    // `DeviceFeatures.fragmentInt64Atomics` or `DeviceFeatures.meshShaders` draws through the
    // forward pass, the hardware rasterizer or indexed draws instead. Each selects its own ray-march
    // resolution and sample budget.
    // `Reference` turns every effect that keeps a history, reads the clock or takes a different
    // path on the GPU off, so that a frame depends on the scene and the camera alone.
    // It leaves adaptive resolution no room, since that follows the clock. The traced sun shadow
    // ([[Prism.TracedShadowSettings]]) belongs to no level yet, and `Reference` turns it off: its
    // single ray per pixel is not yet steady enough. `Reference` also turns the
    // `visibilityBuffer`, the `softwareRaster`, the `meshShaders` and the `shadowMeshShaders` off. A caller that wants one sets it after the preset.
    // `High` and `UltraHigh` shadow the sun through virtual shadow maps ([[Prism.VirtualShadowSettings]]),
    // whose pages follow the depth of the frames before; `Reference` keeps the cascades.
    // Use this before uploading the scene so the renderer can build its traced geometry.
    // Callers may override individual fields afterwards when a scene needs a different tradeoff.
    // Devices clamp multisampling to a supported count.
    mtd setQuality(quality: RenderQuality)
    {
        if quality == .Reference
        {
            .setReference()
            return
        }

        let low      = quality == .Low
        let advanced = quality == .High or quality == .UltraHigh
        let ultra    = quality == .UltraHigh

        .resolution.maxScale  = 1
        .resolution.sharpness = 0.25
        .bloom.intensity      = 0.025
        .autoExposure.enabled = true

        // Emissive surfaces contribute via the probe and screen-space GI paths.
        .emissiveLights   = false
        .gpuLightClusters = true
        .gpuCulling       = true

        // Opaque surfaces are shaded once per pixel from a single-sampled visibility buffer, small
        // triangles rasterized in compute by the advanced levels; temporal anti-aliasing and the upscaler smooth the
        // edges. The camera draws the clusters of streamed meshes indexed, and the shadow views,
        // whose pages cull clusters, through the task and mesh stages.
        .visibilityBuffer  = not low
        .softwareRaster    = advanced
        .meshShaders       = false
        .shadowMeshShaders = advanced

        // More rays reduce fluctuations as the receiver moves between probe neighborhoods.
        // Scale the ray budget with them to keep the same number of probe updates per frame.
        .globalIllumination.enabled      = true
        .globalIllumination.raysPerProbe = advanced ? 128 : 64
        .screenSpace.enabled             = true
        .screenSpace.temporal.blend      = 0.05
        .screenSpace.diffuse.enabled     = true
        .screenSpace.diffuse.finalGather = advanced ? .Adaptive : .Off
        .screenSpace.diffuse.resolution  = .Half
        .screenSpace.diffuse.iterations  = low ? 16 : 32

        // Temporal upscaling also uses the clipping threshold when native TAA is off.
        .screenSpace.antiAliasing.enabled   = not low
        .screenSpace.antiAliasing.clipGamma = ultra ? 0.8 : 1

        // Low can still show individual effects in the viewer's diagnostic views.
        // Give these the same reduced budgets as Medium regardless of the previous preset.
        .screenSpace.occlusion.enabled      = not low
        .screenSpace.occlusion.resolution   = ultra ? .Full : .Half
        .screenSpace.reflections.enabled    = not low
        .screenSpace.reflections.resolution = ultra ? .Full : .Half
        .contactShadows.enabled             = false
        .contactShadows.resolution          = ultra ? .Full : .Half

        // Match Unreal 5.9's High and Epic opaque reflection budgets.
        .tracedReflections.enabled            = advanced
        .tracedReflections.resolution         = ultra ? .Full : .Half
        .tracedReflections.maxRoughness       = 0.4
        .tracedReflections.screenRoughness    = 0.4
        .tracedReflections.samples            = ultra ? 5 : 3
        .tracedReflections.minWeight          = ultra ? 0 : 1
        .tracedReflections.roughnessFade      = 0.1
        .tracedReflections.frontLayer         = false
        .screenSpace.reflections.maxRoughness = advanced ? 0.4 : 0.6
        .screenSpace.reflections.thickness    = advanced ? 0.005 : RenderSettings{}.screenSpace.reflections.thickness

        // Fog costs nothing without a medium: a density, or a fog volume in the world.
        .volumetricFog.enabled       = true
        .volumetricFog.temporalBlend = ultra ? 0.04 : 0.08
        .volumetricFog.noiseStrength = low ? 0 : 0.35
        .shadows.enabled             = not low
        .shadows.softShadows         = true
        .shadows.atlasSize           = advanced ? 4096 : 2048
        .shadows.cascadeCount        = advanced ? 4 : 2
        .shadows.cascadeSize         = advanced ? 1024 : 512
        .shadows.localMaxSize        = advanced ? 1024 : 512
        .shadows.localMinSize        = advanced ? 128 : 64

        // The sun's shadow follows the distance through virtual shadow maps where the device
        // can draw them; the cascades stay its fallback.
        .shadows.virtual.enabled  = advanced
        .shadows.virtual.poolSize = ultra ? 8192 : 4096

        switch quality
        {
        case .Low, .Medium:
            .resolution.maxPixels               = low ? 960 * 540 : 1280 * 720
            .resolution.minScale                = low ? 0.5 : 0.6
            .samples = 1
            .globalIllumination.rayBudget       = low ? 16384 : 32768
            .screenSpace.diffuse.samples        = low ? 1 : 2
            .screenSpace.occlusion.slices       = 1
            .screenSpace.occlusion.steps        = 4
            .screenSpace.reflections.iterations = 16
            .screenSpace.reflections.samples    = 1
            .contactShadows.samples             = 6
            .volumetricFog.tileSize             = 16
            .volumetricFog.slices               = low ? 32 : 48
            .volumetricFog.localLights          = low ? 0 : 4
            .volumetricFog.localShadows         = not low
            .shadows.localViews                 = 24
            .shadows.maxPenumbra                = 8

        case .High:
            .resolution.maxPixels               = 1920 * 1080
            .resolution.minScale                = 0.5
            .samples = 1
            .globalIllumination.rayBudget       = 131072
            .screenSpace.diffuse.samples        = 4
            .screenSpace.occlusion.slices       = 2
            .screenSpace.occlusion.steps        = 6
            .screenSpace.reflections.iterations = 50
            .screenSpace.reflections.samples    = 3
            .contactShadows.samples             = 8
            .volumetricFog.tileSize             = 16
            .volumetricFog.slices               = 64
            .volumetricFog.localLights          = 8
            .volumetricFog.localShadows         = true
            .shadows.localViews                 = 48
            .shadows.maxPenumbra                = 16

        case .UltraHigh:
            .resolution.maxPixels               = 2560 * 1440
            .resolution.minScale                = 0.6
            .samples = 1
            .globalIllumination.rayBudget       = 262144
            .screenSpace.diffuse.samples        = 8
            .screenSpace.occlusion.slices       = 4
            .screenSpace.occlusion.steps        = 8
            .screenSpace.reflections.iterations = 50
            .screenSpace.reflections.samples    = 5
            .contactShadows.samples             = 12
            .volumetricFog.tileSize             = 8
            .volumetricFog.slices               = 128
            .volumetricFog.localLights          = 16
            .volumetricFog.localShadows         = true
            .shadows.localViews                 = 96
            .shadows.maxPenumbra                = 24

        case .Reference:
            break
        }
    }

    // Sets the `Reference` preset: the budgets of the structs' own defaults, with every history,
    // clock and GPU-only path off, whatever the previous preset set.
    private mtd setReference()
    {
        var base: RenderSettings

        .samples              = base.samples
        .resolution.maxPixels = base.resolution.maxPixels
        .resolution.maxScale  = base.resolution.maxScale
        .resolution.minScale  = 1
        .resolution.sharpness = 0
        .bloom.intensity      = 0
        .autoExposure.enabled = false
        .emissiveLights       = false
        .gpuLightClusters     = false
        .gpuCulling           = false
        .visibilityBuffer     = false
        .softwareRaster       = false
        .meshShaders          = false
        .shadowMeshShaders    = false

        // No pass keeps a history: the screen-space lighting, with the upscaler, the temporal
        // anti-aliasing and the diffuse light that depend on it, goes with the probes and the rays.
        .screenSpace.enabled                  = false
        .screenSpace.temporal.blend           = base.screenSpace.temporal.blend
        .screenSpace.diffuse.enabled          = false
        .screenSpace.diffuse.finalGather      = .Off
        .screenSpace.diffuse.resolution       = base.screenSpace.diffuse.resolution
        .screenSpace.diffuse.iterations       = base.screenSpace.diffuse.iterations
        .screenSpace.diffuse.samples          = base.screenSpace.diffuse.samples
        .screenSpace.antiAliasing.enabled     = false
        .screenSpace.antiAliasing.clipGamma   = base.screenSpace.antiAliasing.clipGamma
        .screenSpace.occlusion.enabled        = base.screenSpace.occlusion.enabled
        .screenSpace.occlusion.resolution     = base.screenSpace.occlusion.resolution
        .screenSpace.occlusion.slices         = base.screenSpace.occlusion.slices
        .screenSpace.occlusion.steps          = base.screenSpace.occlusion.steps
        .screenSpace.reflections.enabled      = base.screenSpace.reflections.enabled
        .screenSpace.reflections.resolution   = base.screenSpace.reflections.resolution
        .screenSpace.reflections.iterations   = base.screenSpace.reflections.iterations
        .screenSpace.reflections.samples      = base.screenSpace.reflections.samples
        .screenSpace.reflections.maxRoughness = base.screenSpace.reflections.maxRoughness
        .screenSpace.reflections.thickness    = base.screenSpace.reflections.thickness
        .globalIllumination.enabled           = false
        .globalIllumination.raysPerProbe      = base.globalIllumination.raysPerProbe
        .globalIllumination.rayBudget         = base.globalIllumination.rayBudget
        .tracedReflections                    = base.tracedReflections
        .shadows.traced.enabled               = false
        .shadows.virtual.enabled              = false

        // Keep the default shadow maps and leave contact shadows disabled.
        .contactShadows.enabled      = base.contactShadows.enabled
        .contactShadows.resolution   = base.contactShadows.resolution
        .contactShadows.samples      = base.contactShadows.samples
        .volumetricFog.enabled       = false
        .volumetricFog.temporalBlend = base.volumetricFog.temporalBlend
        .volumetricFog.noiseStrength = base.volumetricFog.noiseStrength
        .volumetricFog.tileSize      = base.volumetricFog.tileSize
        .volumetricFog.slices        = base.volumetricFog.slices
        .volumetricFog.localLights   = base.volumetricFog.localLights
        .volumetricFog.localShadows  = base.volumetricFog.localShadows
        .shadows.enabled             = base.shadows.enabled
        .shadows.softShadows         = base.shadows.softShadows
        .shadows.atlasSize           = base.shadows.atlasSize
        .shadows.cascadeCount        = base.shadows.cascadeCount
        .shadows.cascadeSize         = base.shadows.cascadeSize
        .shadows.localMaxSize        = base.shadows.localMaxSize
        .shadows.localMinSize        = base.shadows.localMinSize
        .shadows.localViews          = base.shadows.localViews
        .shadows.maxPenumbra         = base.shadows.maxPenumbra
    }
}
