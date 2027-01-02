#global #[Swag.StrictSafety]
#global public

using Core

// Resolution a screen-space technique traces or searches at.
enum ScreenSpaceResolution
{
    Half     // Half the width and height, rounded up. Non-reflection effects may keep a minimum sampling grid.
    Full     // The resolution of the frame.
}

// What a frame shows instead of its lit image, to inspect the screen-space lighting.
//
// The values are written to the display as they are, without tone mapping or sRGB encoding, so
// that a readback of the target measures them: a visibility of one half shows as code 128.
enum ScreenSpaceDebugView
{
    None                 // The lit frame.
    AmbientOcclusion     // Ambient visibility, after accumulation: white is unoccluded.
    BentNormals          // Mean unoccluded direction, in world space, mapped from -1..1 to 0..1.
    Reflections          // Screen-space reflected light, tone mapped by x / (1 + x), times the share of the lobe it covers.
    IndirectDiffuse      // Screen-space diffuse light, tone mapped the same way, times the share of the hemisphere it covers.
    ReflectionHits       // Share of each reflection lobe that screen-space hits cover: black falls back to the environment.
    MotionVectors        // Motion since the previous frame, X in red and Y in green, one half for none.
    Normals              // Shading normals of the G-buffer, in world space, mapped from -1..1 to 0..1.
    Roughness            // Perceptual roughness of the G-buffer.
    Clusters             // Packed geometry clusters in stable colors, conventional geometry in gray.
}

// Ground-truth ambient occlusion: how much of the hemisphere of each visible surface point the
// nearby geometry hides, and the mean direction of what it leaves open.
//
// It is measured by a horizon search in the depth of the frame, or, with `traced`, by rays through
// the traced scene, which also find occluders the screen does not show. The traced rays run in
// frames that trace the scene for another pass (traced reflections, the probe volume or emissive
// lighting); other frames keep the horizon search. Both share the temporal denoiser of the
// screen-space signals.
//
// It darkens the indirect diffuse light, with the light that bounces in the occluded crevices
// added back from the surface's color, and it occludes the indirect specular light by the cone
// left open around the bent normal.
struct AmbientOcclusionSettings
{
    public
    {
        enabled:    bool = true     // Whether frames compute it, where the device can.
        resolution: ScreenSpaceResolution = .Half     // Resolution of the horizon search.
        radius:     f32  = 1        // World distance searched for occluders, in meters.
        falloff:    f32  = 0.6      // Part of the radius over which occluders fade out, from 0 to 1.
        slices:     u32  = 2        // Directions searched per pixel and frame.
        steps:      u32  = 6        // Depth samples per side of each direction.
        power:      f32  = 1        // Exponent of the horizon search's visibility: above one darkens, one leaves it as measured.
        traced:     bool            // Whether rays through the traced scene replace the horizon search, in frames that trace the scene.
        rays:       u32  = 2        // Rays per pixel and frame of the traced occlusion, from 1 to 255.
    }
}

// Stochastic screen-space reflections: specular light gathered from what the screen shows along
// rays drawn from each surface's GGX lobe, reused between neighbors and accumulated over frames.
//
// Rays that miss, leave the screen, or start from a surface rougher than `maxRoughness` take the
// indirect specular light of the environment instead.
struct ReflectionSettings
{
    public
    {
        enabled:      bool = true     // Whether frames compute them, where the device can.
        resolution:   ScreenSpaceResolution = .Half     // Resolution of the traced rays; light is resolved at full resolution.
        maxRoughness: f32  = 0.6      // Roughest perceptual roughness that traces rays.
        thickness:    f32  = 0.05     // Depth behind a surface still counted as a hit, relative to its view depth.
        distance:     f32  = 50       // Longest ray, in meters.
        iterations:   u32  = 64       // Most steps of one ray through the hierarchical depth.
        samples:      u32  = 4        // Rays of neighboring pixels each pixel reuses, from 1 to 8.
    }
}

// Selects how opaque surfaces gather indirect diffuse light when ray-traced probes are available.
//
// Enable both screen-space lighting and its diffuse pass. Without a traced volume the renderer
// retains its screen-space diffuse rays. Diagnostic modes replace the displayed frame.
enum FinalGatherMode
{
    Off                 // Use the ordinary screen-space trace and the world probes.
    Adaptive            // Trace first hits from adaptive surface probes and reuse nearby intersections.
    Confidence          // Show reconstruction confidence, normalized weight and estimated visibility in RGB.
    VisibilityError     // Show absolute visibility error, estimated visibility and traced visibility in RGB.
}

impl FinalGatherMode
{
    // Returns the English name of a mode that replaces the displayed frame, as the HUD of a view shows it, or an
    // empty string for a mode that lights the scene.
    mtd const diagnosticName()->string
    {
        switch me
        {
        case .Off, .Adaptive:  return ""
        case .Confidence:      return "Probe confidence"
        case .VisibilityError: return "Probe visibility error"
        }
    }
}

// Gathers diffuse light from surfaces visible to the camera.
//
// The presets from `Medium` use adaptive gathering when the scene has a traced probe volume. Otherwise short screen rays gather the
// previous frame's light or shade hits with world probes. The screen trace uses `thickness`, `distance`, `iterations` and `samples`.
//
// With [[Prism.FinalGatherMode.Adaptive]], the screen has one surface probe each `probeSpacing` pixels, and up to three more in a tile
// whose surfaces the regular ones cannot light. Each probe traces 64 rays over the directions of the world. Those that its surface
// cannot see go to the directions that were the brightest in the previous frame. Three passes then share the light of each direction
// between neighboring probes, and each pixel reads the four probes around it with its own normal. Software rays test nearby screen
// surfaces before tracing missing or uncertain hits. Hardware rays trace the scene directly. Past a few meters, the
// rays take the light of far probes, which stand on a grid of the world, last from frame to frame and hold `farTexels` by `farTexels`
// directions. A surface cache reuses shaded hits
// across frames, and world probes supply indirect light at the hits. After seven sweeps with stable lighting, geometry and cascade
// placement, the volume can refresh with half the configured ray budget. A change restores the full budget. The `resolution`
// controls reconstruction before temporal upsampling. This path can run from the first frame and keeps a separate history of ten
// frames.
struct IndirectDiffuseSettings
{
    public
    {
        enabled:     bool     // Whether frames compute it, where the device can.
        resolution:  ScreenSpaceResolution = .Half     // Resolution of the traced rays, or of the pixels that read the probes of the final gather.
        thickness:   f32                   = 0.1       // Depth behind a surface still counted as a hit, relative to its view depth.
        distance:    f32                   = 3         // Longest ray, in meters.
        iterations:  u32                   = 32        // Most steps of one ray through the hierarchical depth.
        samples:     u32                   = 8         // Rays of neighboring pixels each pixel reuses, from 1 to 8.
        finalGather: FinalGatherMode       = .Off      // Optional surface probes or inspection of world probe visibility.
        probeSpacing: u32                  = 16        // Pixels between two surface probes, at least 8 and a multiple of 8.
        farTexels:   u32                   = 32        // Directions along each side of the map of a far probe, a power of two, or zero without them.
        farBudget:   u32                   = 150       // Far probes that a frame traces again.
    }
}

// Accumulation of the screen-space results over frames.
struct TemporalSettings
{
    public
    {
        jitter:         bool           // Whether the projection moves by a sub-pixel Halton offset each frame; it does whenever the anti-aliasing pass runs.
        blend:          f32 = 0.1      // Weight of the current frame in a steady state of motion, from 0 to 1; a still pixel averages up to 64 frames.
        depthTolerance: f32 = 0.05     // Relative change of depth past which a pixel's history is dropped.
        clipGamma:      f32 = 1.25     // Deviations of the current neighborhood a reflection's history may stay from its mean.
    }
}

// Temporal anti-aliasing: the projection moves by a sub-pixel Halton offset each frame, and a
// pass after the lighting, before post-processing, resolves the offsets over frames.
//
// It reprojects its history with the motion of the G-buffer, clips it to the neighborhood of the
// current frame in YCoCg so that moving objects do not leave trails, and reads it with a
// Catmull-Rom filter, which keeps the image sharp. Transparent surfaces, which the G-buffer does
// not hold, weigh the current frame more where they change the image and where they did in the
// previous frame (a reactive mask), and a camera cut, told from the depth history, drops the
// history. It runs with the screen-space passes, which draw the G-buffer, and works on the
// resolved scene color, whatever its samples.
struct AntiAliasingSettings
{
    public
    {
        enabled:   bool          // Whether frames are jittered and resolved over time; set by `High` and `UltraHigh`.
        blend:     f32 = 0.1     // Weight of the current frame in a steady state of slow motion, from 0 to 1, raised by an eighth per texel a pixel moves each frame up to 0.5; a still pixel averages up to 64 frames.
        clipGamma: f32 = 1       // Deviations of the current neighborhood the history may stay from its mean: lower ghosts less and flickers more.
        transparencyResponse: f32 = 4     // Gain from the change transparent surfaces make to a pixel's tone-mapped color to the weight of the current frame there; zero turns the reactive mask off.
    }
}

// The screen-space half of the renderer's global illumination (std.prism.023): ambient
// occlusion, reflections and diffuse light computed from a G-buffer of the opaque surfaces and
// from the previous frame's lit image.
//
// The techniques run on a device with compute, storage textures, sampled depth and several color
// images per target; elsewhere, and while `enabled` is false, frames are lit by the environment
// alone, as without them. They work at one sample per pixel whatever the samples of the scene
// color, and every multisampled pixel reads the result of its pixel; a single-sampled frame takes
// the depth of their G-buffer instead of drawing a depth prepass. They are on by default, with
// occlusion and reflections: their histories make each frame depend on the frames before it, and
// screen rays that need the lit image start on the second frame, so a program or a test
// that compares frames asks for [[Prism.RenderQuality.Reference]], which turns them off.
struct ScreenSpaceSettings
{
    public
    {
        enabled:      bool = true     // Whether frames compute the screen-space lighting at all, where the device can.
        occlusion:    AmbientOcclusionSettings
        reflections:  ReflectionSettings
        diffuse:      IndirectDiffuseSettings
        temporal:     TemporalSettings
        antiAliasing: AntiAliasingSettings             // Temporal anti-aliasing of the lit frame.
        debugView:    ScreenSpaceDebugView = .None     // What the frame shows instead of its lit image.
        motionRange:  f32  = 0.05     // Motion, in texture units, that the motion debug view shows at full intensity.
    }
}
