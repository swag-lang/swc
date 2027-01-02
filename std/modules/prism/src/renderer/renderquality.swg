#global public

using Core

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
// The settings of a level fall into [[Prism.QualityGroup]]s, and [[Prism.RenderSettings.setGroupQuality]]
// sets one of them at another level than the rest.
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

// A part of a frame whose quality level can differ from the rest.
enum QualityGroup
{
    Resolution             // Most pixels the scene renders, how far adaptive resolution lowers them, and the sharpening of the upscaled frame.
    AntiAliasing           // Samples per pixel and temporal anti-aliasing.
    Geometry               // Levels of detail of the meshes, the visibility buffer and its compute rasterizer.
    Textures               // Anisotropic filtering and level of the material textures. The filtering applies when a scene is next loaded.
    Shadows                // Shadow maps, virtual shadow maps, contact shadows and levels of detail of the casters.
    GlobalIllumination     // Probes, diffuse light from the screen and ambient occlusion.
    Reflections            // Screen-space and traced reflections.
    Volumetrics            // Volumetric fog.
}

// The level of one [[Prism.QualityGroup]] beside a [[Prism.RenderQuality]].
enum GroupQuality
{
    Preset        // The level of the quality preset.
    Low           // The values of [[Prism.RenderQuality.Low]].
    Medium        // The values of [[Prism.RenderQuality.Medium]].
    High          // The values of [[Prism.RenderQuality.High]].
    UltraHigh     // The values of [[Prism.RenderQuality.UltraHigh]].
}

impl GroupQuality
{
    // Returns the level to apply to a group when the quality preset is `preset`.
    mtd const resolved(preset: RenderQuality)->RenderQuality
    {
        switch me
        {
        case .Preset:    return preset
        case .Low:       return .Low
        case .Medium:    return .Medium
        case .High:      return .High
        case .UltraHigh: return .UltraHigh
        }
    }
}

// The level of every [[Prism.QualityGroup]], each that of the quality preset by default.
struct QualityGroups
{
    public
    {
        resolution:         GroupQuality     // Level of [[Prism.QualityGroup.Resolution]].
        antiAliasing:       GroupQuality     // Level of [[Prism.QualityGroup.AntiAliasing]].
        geometry:           GroupQuality     // Level of [[Prism.QualityGroup.Geometry]].
        textures:           GroupQuality     // Level of [[Prism.QualityGroup.Textures]].
        shadows:            GroupQuality     // Level of [[Prism.QualityGroup.Shadows]].
        globalIllumination: GroupQuality     // Level of [[Prism.QualityGroup.GlobalIllumination]].
        reflections:        GroupQuality     // Level of [[Prism.QualityGroup.Reflections]].
        volumetrics:        GroupQuality     // Level of [[Prism.QualityGroup.Volumetrics]].
    }
}

impl QualityGroups
{
    // Returns the level of `group`.
    mtd const level(group: QualityGroup)->GroupQuality => deref .levelOf(group)

    // Returns whether a group has a level of its own.
    mtd const isCustom()->bool
    {
        for group in QualityGroup where .level(group) != .Preset
        {
            return true
        }

        return false
    }

    // Returns the address of the level of `group`.
    internal mtd const levelOf(group: QualityGroup)->*const GroupQuality
    {
        switch group
        {
        case .Resolution:         return ref .resolution
        case .AntiAliasing:       return ref .antiAliasing
        case .Geometry:           return ref .geometry
        case .Textures:           return ref .textures
        case .Shadows:            return ref .shadows
        case .GlobalIllumination: return ref .globalIllumination
        case .Reflections:        return ref .reflections
        case .Volumetrics:        return ref .volumetrics
        }
    }
}

impl RenderSettings
{
    // Sets the rendering and post-processing budgets of `quality`, for every [[Prism.QualityGroup]].
    //
    // It preserves the exposure, the background and [[Prism.RenderSettings.mode]]. It also preserves the
    // frame rate and the choice to adapt to it: [[Prism.RenderSettings.targetFps]] and
    // [[Prism.ResolutionSettings.dynamic]] mean the same at every level.
    //
    // Every level but `Reference` enables every technique that a scene or a device can make free
    // when it has no use for it: probe and screen-space diffuse global illumination, subtle bloom
    // at 0.025, metered exposure, volumetric scattering (which runs only where a medium exists,
    // [[Prism.VolumetricFogSettings.density]] or a [[Prism.FogVolume]]) and the GPU culling and light
    // clusters (which run only on a device with compute and indirect draws).
    //
    // `Reference` turns every effect that keeps a history, reads the clock or takes a different
    // path on the GPU off, so that a frame depends on the scene and the camera alone.
    //
    // Use this before uploading the scene so the renderer can build its traced geometry.
    // Callers may override a group or individual fields afterwards when a scene needs a different
    // tradeoff. Devices clamp multisampling to a supported count.
    mtd setQuality(quality: RenderQuality)
    {
        let isReference = quality == .Reference
        .bloom.intensity            = isReference ? 0 : 0.025
        .autoExposure.enabled       = not isReference
        .gpuLightClusters           = not isReference
        .gpuCulling                 = not isReference
        .screenSpace.enabled        = not isReference
        .screenSpace.temporal.blend = isReference ? RenderSettings{}.screenSpace.temporal.blend : 0.05

        // Emissive surfaces contribute via the probe and screen-space GI paths.
        .emissiveLights = false
        for group in QualityGroup
        {
            .setGroupQuality(group, quality)
        }
    }

    // Sets the values that `quality` gives to `group`, and leaves the other groups as they are.
    //
    // `Reference` leaves the screen-space passes off for the whole frame, so a group set above it
    // keeps only what does not need them.
    mtd setGroupQuality(group: QualityGroup, quality: RenderQuality)
    {
        switch group
        {
        case .Resolution:         .setResolutionQuality(quality)
        case .AntiAliasing:       .setAntiAliasingQuality(quality)
        case .Geometry:           .setGeometryQuality(quality)
        case .Textures:           .setTextureQuality(quality)
        case .Shadows:            .setShadowQuality(quality)
        case .GlobalIllumination: .setGlobalIlluminationQuality(quality)
        case .Reflections:        .setReflectionQuality(quality)
        case .Volumetrics:        .setVolumetricQuality(quality)
        }
    }
}

// Each method below sets one group. `Reference` takes the defaults of the settings, with every history, clock and
// GPU-only path off.
private impl RenderSettings
{
    // The largest size is a number of pixels, and the smallest a share of it per axis. Adaptive resolution moves between
    // both; `Reference` leaves it no room, since it follows the clock.
    mtd setResolutionQuality(quality: RenderQuality)
    {
        .resolution.maxScale  = 1
        .resolution.sharpness = quality == .Reference ? 0 : 0.25
        switch quality
        {
        case .Low:
            .resolution.maxPixels = 960 * 540
            .resolution.minScale  = 0.5

        case .Medium:
            .resolution.maxPixels = 1280 * 720
            .resolution.minScale  = 0.6

        case .High:
            .resolution.maxPixels = 1920 * 1080
            .resolution.minScale  = 0.5

        case .UltraHigh:
            .resolution.maxPixels = 2560 * 1440
            .resolution.minScale  = 0.6

        case .Reference:
            .resolution.maxPixels = ResolutionSettings{}.maxPixels
            .resolution.minScale  = 1
        }
    }

    // The temporal pass and the upscaler leave no work to multisampling. Temporal upscaling also uses the clipping threshold
    // when native anti-aliasing is off.
    mtd setAntiAliasingQuality(quality: RenderQuality)
    {
        let base = RenderSettings{}
        .samples = quality == .Reference ? base.samples : 1
        .screenSpace.antiAliasing.enabled   = quality != .Low and quality != .Reference
        .screenSpace.antiAliasing.clipGamma = quality == .UltraHigh ? 0.8 : base.screenSpace.antiAliasing.clipGamma
    }

    // Opaque surfaces are shaded once per pixel from a single-sampled visibility buffer, small triangles rasterized in
    // compute by the advanced levels. The camera draws the clusters of streamed meshes indexed.
    //
    // The error of a mesh is measured in pixels of the target. Low and Medium render fewer pixels than that, and do not show
    // the triangles that one of them would ask for.
    mtd setGeometryQuality(quality: RenderQuality)
    {
        .levelOfDetail.meshError = quality == .Low ? 2 : quality == .Medium ? 1.5 : 1
        .visibilityBuffer = quality != .Low and quality != .Reference
        .softwareRaster   = isAdvanced(quality)
        .meshShaders      = false
    }

    // Low halves the textures on each axis, which mostly saves the memory of streaming.
    mtd setTextureQuality(quality: RenderQuality)
    {
        .textures.maxAnisotropy = quality == .Low ? 4 : quality == .Medium ? 8 : 16
        .textures.mipBias       = quality == .Low ? 1 : 0
    }

    // The sun's shadow follows the distance through virtual shadow maps where the device can draw them; the cascades stay
    // its fallback. Shadow views, whose pages cull clusters, draw through the task and mesh stages. No level traces
    // the sun yet: a single ray per pixel is not steady enough.
    mtd setShadowQuality(quality: RenderQuality)
    {
        let advanced = isAdvanced(quality)
        let ultra    = quality == .UltraHigh
        .shadowMeshShaders         = advanced
        .levelOfDetail.shadowError = advanced or quality == .Reference ? 1 : 2
        .shadows.virtual.enabled   = advanced
        .contactShadows.enabled    = false
        .contactShadows.resolution = ultra ? .Full : .Half
        if quality == .Reference
        {
            let base = RenderSettings{}
            .shadows.enabled           = base.shadows.enabled
            .shadows.softShadows       = base.shadows.softShadows
            .shadows.atlasSize         = base.shadows.atlasSize
            .shadows.cascadeCount      = base.shadows.cascadeCount
            .shadows.cascadeSize       = base.shadows.cascadeSize
            .shadows.localMaxSize      = base.shadows.localMaxSize
            .shadows.localMinSize      = base.shadows.localMinSize
            .shadows.localViews        = base.shadows.localViews
            .shadows.maxPenumbra       = base.shadows.maxPenumbra
            .shadows.traced.enabled    = false
            .contactShadows.resolution = base.contactShadows.resolution
            .contactShadows.samples    = base.contactShadows.samples
            return
        }

        .shadows.enabled          = quality != .Low
        .shadows.softShadows      = true
        .shadows.atlasSize        = advanced ? 4096 : 2048
        .shadows.cascadeCount     = advanced ? 4 : 2
        .shadows.cascadeSize      = advanced ? 1024 : 512
        .shadows.localMaxSize     = advanced ? 1024 : 512
        .shadows.localMinSize     = advanced ? 128 : 64
        .shadows.localViews       = ultra ? 96 : advanced ? 48 : 24
        .shadows.maxPenumbra      = ultra ? 24 : advanced ? 16 : 8
        .shadows.virtual.poolSize = ultra ? 8192 : 4096
        .contactShadows.samples   = ultra ? 12 : advanced ? 8 : 6
    }

    // More rays reduce fluctuations as the receiver moves between probe neighborhoods. The ray budget scales with them to
    // keep the same number of probe updates per frame.
    mtd setGlobalIlluminationQuality(quality: RenderQuality)
    {
        if quality == .Reference
        {
            let base = RenderSettings{}
            .globalIllumination.enabled       = false
            .globalIllumination.raysPerProbe  = base.globalIllumination.raysPerProbe
            .globalIllumination.rayBudget     = base.globalIllumination.rayBudget
            .screenSpace.diffuse.enabled      = false
            .screenSpace.diffuse.finalGather  = .Off
            .screenSpace.diffuse.probeSpacing = base.screenSpace.diffuse.probeSpacing
            .screenSpace.diffuse.farTexels    = base.screenSpace.diffuse.farTexels
            .screenSpace.diffuse.farBudget    = base.screenSpace.diffuse.farBudget
            .screenSpace.diffuse.resolution   = base.screenSpace.diffuse.resolution
            .screenSpace.diffuse.iterations   = base.screenSpace.diffuse.iterations
            .screenSpace.diffuse.samples      = base.screenSpace.diffuse.samples
            .screenSpace.occlusion.enabled    = base.screenSpace.occlusion.enabled
            .screenSpace.occlusion.resolution = base.screenSpace.occlusion.resolution
            .screenSpace.occlusion.slices     = base.screenSpace.occlusion.slices
            .screenSpace.occlusion.steps      = base.screenSpace.occlusion.steps
            return
        }

        let low      = quality == .Low
        let advanced = isAdvanced(quality)
        .globalIllumination.enabled      = true
        .globalIllumination.raysPerProbe = advanced ? 128 : 64
        .screenSpace.diffuse.enabled     = true

        // The probes alone leave dark holes and blotches where walls hide them. Medium gathers too, so that the levels
        // light a room the same way.
        .screenSpace.diffuse.finalGather = low ? .Off : .Adaptive

        // Ultra places its probes twice as close as the other levels.
        .screenSpace.diffuse.probeSpacing = quality == .UltraHigh ? 16 : 32
        .screenSpace.diffuse.farTexels    = quality == .UltraHigh ? 32 : 16
        .screenSpace.diffuse.farBudget    = quality == .UltraHigh ? 150 : 100

        // Medium reads the probes for one pixel in four, which softens the relief of the normal maps.
        .screenSpace.diffuse.resolution  = advanced ? .Full : .Half
        .screenSpace.diffuse.iterations  = low ? 16 : 32

        // Low can still show the occlusion in the viewer's diagnostic views, with the budget of Medium.
        .screenSpace.occlusion.enabled    = not low
        .screenSpace.occlusion.resolution = quality == .UltraHigh ? .Full : .Half
        .screenSpace.occlusion.slices     = 1
        .screenSpace.occlusion.steps      = 4
        switch quality
        {
        case .Low:
            .globalIllumination.rayBudget = 16384
            .screenSpace.diffuse.samples  = 1

        case .Medium:
            .globalIllumination.rayBudget = 32768
            .screenSpace.diffuse.samples  = 2

        case .High:
            .globalIllumination.rayBudget = 131072
            .screenSpace.diffuse.samples  = 4
            .screenSpace.occlusion.slices = 2
            .screenSpace.occlusion.steps  = 6

        case .UltraHigh:
            .globalIllumination.rayBudget = 262144
            .screenSpace.diffuse.samples  = 8
            .screenSpace.occlusion.slices = 4
            .screenSpace.occlusion.steps  = 8

        case .Reference:
            break
        }
    }

    // The advanced levels raise the budget of opaque reflections. Low keeps the budget of Medium for the
    // viewer's diagnostic views.
    mtd setReflectionQuality(quality: RenderQuality)
    {
        let base = RenderSettings{}
        if quality == .Reference
        {
            .tracedReflections                    = base.tracedReflections
            .screenSpace.reflections.enabled      = base.screenSpace.reflections.enabled
            .screenSpace.reflections.resolution   = base.screenSpace.reflections.resolution
            .screenSpace.reflections.iterations   = base.screenSpace.reflections.iterations
            .screenSpace.reflections.samples      = base.screenSpace.reflections.samples
            .screenSpace.reflections.maxRoughness = base.screenSpace.reflections.maxRoughness
            .screenSpace.reflections.thickness    = base.screenSpace.reflections.thickness
            return
        }

        let advanced = isAdvanced(quality)
        let ultra    = quality == .UltraHigh
        .tracedReflections.enabled            = advanced
        .tracedReflections.resolution         = ultra ? .Full : .Half
        .tracedReflections.maxRoughness       = 0.4
        .tracedReflections.screenRoughness    = 0.4
        .tracedReflections.samples            = ultra ? 5 : 3
        .tracedReflections.minWeight          = ultra ? 0 : 1
        .tracedReflections.roughnessFade      = 0.1
        .tracedReflections.frontLayer         = false
        .screenSpace.reflections.enabled      = quality != .Low
        .screenSpace.reflections.resolution   = ultra ? .Full : .Half
        .screenSpace.reflections.iterations   = advanced ? 50 : 16
        .screenSpace.reflections.samples      = ultra ? 5 : advanced ? 3 : 1
        .screenSpace.reflections.maxRoughness = advanced ? 0.4 : 0.6
        .screenSpace.reflections.thickness    = advanced ? 0.005 : base.screenSpace.reflections.thickness
    }

    // Fog costs nothing without a medium: a density, or a fog volume in the world.
    mtd setVolumetricQuality(quality: RenderQuality)
    {
        .volumetricFog.enabled       = quality != .Reference
        .volumetricFog.temporalBlend = 0.08
        .volumetricFog.noiseStrength = 0.35
        .volumetricFog.tileSize      = 16
        .volumetricFog.localShadows  = quality != .Low
        switch quality
        {
        case .Low:
            .volumetricFog.noiseStrength = 0
            .volumetricFog.slices        = 32
            .volumetricFog.localLights   = 0

        case .Medium:
            .volumetricFog.slices      = 48
            .volumetricFog.localLights = 4

        case .High:
            .volumetricFog.slices      = 64
            .volumetricFog.localLights = 8

        case .UltraHigh:
            .volumetricFog.temporalBlend = 0.04
            .volumetricFog.tileSize      = 8
            .volumetricFog.slices        = 128
            .volumetricFog.localLights   = 16

        case .Reference:
            let base = VolumetricFogSettings{}
            .volumetricFog.temporalBlend = base.temporalBlend
            .volumetricFog.noiseStrength = base.noiseStrength
            .volumetricFog.tileSize      = base.tileSize
            .volumetricFog.slices        = base.slices
            .volumetricFog.localLights   = base.localLights
            .volumetricFog.localShadows  = base.localShadows
        }
    }

    func isAdvanced(quality: RenderQuality)->bool => quality == .High or quality == .UltraHigh
}
