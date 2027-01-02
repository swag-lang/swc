#global internal
#global namespace Viewers.Model

using Core, Core.Math, Gui, Pixel

// Describes the 3D model viewer to the host.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key            = "model"
        .staticName     = "3D model"
        .resolveName    = func()->string => texts().ui_Name
        .attach         = ref registerTexts
        .iconAtlas      = viewerIcons()
        .iconIndex      = cast(s32, ViewerIcons.Model)
        .create         = ref createViewer
        .realtime       = true
        .options        = ref addRendererOptions
        .viewOptions    = ref addViewOptions
        .endViewOptions = ref endViewOptions
        .thumbnail      = ref loadThumbnail
        .smokeFixture   = "glb/scene.glb"
        .addSelectors(Unreal.EditorPackages.extensions)
        for format in Prism.Scene.importableFormats()
        {
            result.addSelectors(format.extensions)
        }
    }

    return result
}

// Rendering and display settings for one open model.
//
// Every field is also a setting of the commands `prism.view.settings.get` and
// `prism.view.settings.set`, found by reflection: a new field reaches the lens and MCP as is.
struct ViewerSettings
{
    displayView:           Prism.ScreenSpaceDebugView = .None
    mode:                  Prism.RenderMode = .Lit     // What the model shows while `displayView` names no buffer.
    environmentBackground: bool = true     // Whether the selected sky is active.
    exposureStops:         f32
    environmentRotation:   f32
    solarSky:              bool = false     // Whether the active sky is procedural instead of a texture.
    solarMinute:           s32  = SolarTimeNoon
    gridVisible:           bool
    boundsVisible:         bool
    normalsVisible:        bool
    renderDebugView:       Prism.ProbeDebugView
}

// Show warnings, changes of mode, the log and the frame rate. Leave the memory
// readings to the renderer's Overlay options.
private const ScopeHud = Prism.ViewHud{memory: false}
var g_RendererDefaults = Prism.ViewOptions{options: {hud: ScopeHud}}

private var g_RendererDefaultsReady: bool

// What the model viewer keeps while Scope runs: the settings each model opens with, the sky
// that lights it, and the skies chosen lately, most recent first. Only the recent skies are saved
// between two runs: every run starts from the factory settings and the built-in sky.
//
// Every model opened writes its viewer settings back, so the next one opens as the reader left the last.
struct ModelMemory
{
    settings:    ViewerSettings
    sky:         String     // Panorama chosen in place of the built-in sky, or empty.
    recentSkies: Array!{String}
}

var g_ModelMemory: ModelMemory

// Skies the light options offer again.
const RecentSkyCount = 5

// Remembers `path` as the sky models open with, first of the recent skies.
func rememberSky(path: string)
{
    let recent = ref g_ModelMemory.recentSkies
    for index in reversed(recent.count) where Path.equals(recent[index], path)
    {
        recent.removeAtOrdered(index)
    }

    recent.insertAt(0, String.from(path))
    while recent.count > RecentSkyCount
    {
        recent.removeBack()
    }

    g_ModelMemory.sky = String.from(path)
}

/*
Text of the HUD over the model. Prism draws it with a font of its own, whose characters are
ASCII: like the rest of the HUD, it stays in English whatever the language of Scope.
*/
const HudTexts: Texts = {}

// Render settings the viewer derives from its own controls: the light, the exposure, the
// background and the diagnostics. Their rows stay out of the options, where a change would not
// show.
const HostRenderSettings: [?] string = [
    "mode", "exposure", "background", "environmentIntensity",
    "environmentRotation", "solarSky.enabled", "solarSky.hour", "screenSpace.debugView",
    "globalIllumination.debugView"]

// Hides the rows of the settings the viewer drives.
func hideHostSettings(options: *Prism.ViewOptions)
    where ends options
{
    for path in HostRenderSettings
    {
        catch options.hide(path)
    }
}

// Adds the renderer settings every model opens with to the central options page.
private func addRendererOptions(grid: *PropertiesCtrl, section: string)
{
    if not g_RendererDefaultsReady
    {
        hideHostSettings(ref g_RendererDefaults)
        g_RendererDefaultsReady = true
    }

    grid.addStruct(g_RendererDefaults, section)
}

// Adds the renderer settings of the model shown to the central options page.
private func addViewOptions(wnd: *Wnd, grid: *PropertiesCtrl)->string
{
    if wnd is ModelView as view where view.view
    {
        view.prismBefore = view.prism.options
        grid.addStruct(view.prism, texts().ui_ViewOptions)
        return texts().ui_ViewOptions
    }

    return ""
}

// Keeps the renderer settings of the model shown, or returns to the ones it had.
private func endViewOptions(wnd: *Wnd, kept: bool)
{
    if wnd is ModelView as view where not kept
    {
        view.prism.options = view.prismBefore
        view.prism.apply()
    }
}

enum LightingMode: u8
{
    Normal
    Neutral
}

enum MouseGesture: u8
{
    None
    Orbit
    Look
    Pan
}

enum PointerNavigationAction: u8
{
    Orbit
    Pan
    Zoom
    Drag
}

struct PointerNavigation
{
    pick:     u64
    action:   PointerNavigationAction
    position: Math.Point
    drag:     Math.Point
    gesture:  MouseGesture
    wheel:    f32
}

// A setting of the model viewer that is on or off: a toggle in the options and a command of the
// lens, worded by what it shows.
enum ViewSwitch: u8
{
    EnvironmentBackground
    Grid
    Bounds
    Normals
}

// Drawings over the model, in the order the options and the lens list them: the grid on
// the first page of the options, the bounds and the normals on the Inspect page.
const DisplaySwitches:    [?] ViewSwitch = [.Grid, .Bounds, .Normals]
const InspectionSwitches: [?] ViewSwitch = [.Bounds, .Normals]

/*
A page of the options sheet. The first page keeps to what a reader of a model changes: the
light, what the model shows, the grid, the playback and the quality. The
renderer diagnostics are available through the Prism view command surface, including
`prism.view.render.diagnostic.set`.
*/
enum OptionsPage: u8
{
    Light
    Inspect
    Camera
    Variant
    Animation
    Quality
}

impl ViewerSettings
{
    // Reports whether `option` is on.
    mtd const isOn(option: ViewSwitch)->bool
    {
        switch option
        {
        case .EnvironmentBackground: return .environmentBackground
        case .Grid:      return .gridVisible
        case .Bounds:    return .boundsVisible
        case .Normals:   return .normalsVisible
        }
    }

    // Turns `option` on or off.
    mtd setOn(option: ViewSwitch, on: bool)
    {
        switch option
        {
        case .EnvironmentBackground: .environmentBackground = on
        case .Grid:      .gridVisible = on
        case .Bounds:    .boundsVisible = on
        case .Normals:   .normalsVisible = on
        }
    }
}

// How a switch is named in the options and in the lens, and what flips it.
struct SwitchWording
{
    label:  string     // Name of the toggle in the options.
    show:   string     // Command of the lens that turns it on.
    hide:   string     // Command of the lens that turns it off.
    icon:   ThemeIcons
    key:    Input.Key     // Key that flips it, or `None`.
    bindId: WndId
}

// Returns the wording of `option` in the current language.
func switchWording(option: ViewSwitch)->SwitchWording
{
    let strings = texts()
    switch option
    {
    case .EnvironmentBackground: return {strings.ui_EnvironmentBackground, strings.cmd_ShowEnvironmentBackground, strings.cmd_HideEnvironmentBackground, .Appearance, .None, "prism.view.environment.background.toggle"}
    case .Grid:      return {strings.ui_Grid, strings.cmd_ShowGrid, strings.cmd_HideGrid, .GroundGrid, .G, ModelCommands.Grid}
    case .Bounds:    return {strings.ui_Bounds, strings.cmd_ShowBounds, strings.cmd_HideBounds, .FitView, .B, "prism.view.overlay.bounds.toggle"}
    case .Normals:   return {strings.ui_Normals, strings.cmd_ShowNormals, strings.cmd_HideNormals, .Whitespace, .N, "prism.view.overlay.normals.toggle"}
    }
}

// How a page of the options sheet is named on the first page.
struct PageWording
{
    label: string
    icon:  ThemeIcons
}

// Returns the wording of the page `option` in the current language.
func pageWording(option: OptionsPage)->PageWording
{
    let strings = texts()
    switch option
    {
    case .Light:     return {strings.ui_Light, .Appearance}
    case .Inspect:   return {strings.ui_Inspect, .Eye}
    case .Camera:    return {strings.ui_Camera, .FitView}
    case .Variant:   return {strings.ui_Variant, .Picker}
    case .Animation: return {strings.ui_Animation, .Play}
    case .Quality:   return {strings.ui_RenderQuality, .PlaybackSpeed}
    }
}

// The standard views, in the order the options and the lens list them.
const StandardViews: [?] Prism.CameraPreset = [.Front, .Back, .Left, .Right, .Top, .Bottom, .Isometric]

// Returns how the options and the lens name the standard view `preset`.
func standardViewLabel(preset: Prism.CameraPreset)->string
{
    let strings = texts()
    switch #complete preset
    {
    case .Front:     return strings.ui_ViewFront
    case .Back:      return strings.ui_ViewBack
    case .Left:      return strings.ui_ViewLeft
    case .Right:     return strings.ui_ViewRight
    case .Top:       return strings.ui_ViewTop
    case .Bottom:    return strings.ui_ViewBottom
    case .Isometric: return strings.ui_ViewIsometric
    }
}

// Returns an exposure compensation of `stops` as the options write it.
func exposureText(stops: f32)->String
{
    let strings = texts()
    return Format.toString(stops > 0 ? strings.ui_ExposureRaised : strings.ui_ExposureStops, stops)
}

// Steps of the exposure and environment rotation steppers, and their limits.
private const ExposureStep   = 0.5_f32
private const ExposureMax    = 6_f32
private const RotationStep   = 15_f32
private const SolarTimeStart = 6 * 60
private const SolarTimeNoon  = 12 * 60
private const SolarTimeEnd   = 18 * 60
private const SolarTimeStep  = 30

func solarTimeText(minute: s32)->String => Format.toString("%:%{02}", minute / 60, minute % 60)

private const RenderQualities: [?] Prism.RenderQuality = [.Low, .Medium, .High, .UltraHigh]

// One quality level, as `prism.view.render.set quality:` names it. It says how well the model is drawn,
// whatever the render mode shows of it.
struct QualityChoice
{
    name:    string
    quality: Prism.RenderQuality
}

const QualityChoices: [?] QualityChoice = [
    {"low",    .Low},
    {"medium", .Medium},
    {"high",   .High},
    {"ultra",  .UltraHigh}]

// One picture of the model, as `prism.view.render.mode.set mode:` names it. It says what is drawn, at the
// quality level of the options.
struct RenderModeChoice
{
    name: string
    mode: Prism.RenderMode
}

// How the frame of a model is split between cameras, rendered in one batch of the same scene.
enum ViewArrangement
{
    Single
    Split        // The camera and the top view.
    Quad         // The camera, then the top, front and right views.
}

struct ViewArrangementChoice
{
    name:        string     // Value of `layout:`.
    arrangement: ViewArrangement
}

const ViewArrangements: [?] ViewArrangementChoice = [
    {"single", .Single},
    {"split",  .Split},
    {"quad",   .Quad}]

private const SplitViews: [?] Prism.RenderViewConfig = [
    {region: {0, 0, 0.5, 1}, projection: .Camera},
    {region: {0.5, 0, 0.5, 1}, projection: .Top}]

private const QuadViews: [?] Prism.RenderViewConfig = [
    {region: {0, 0, 0.5, 0.5}, projection: .Top},
    {region: {0.5, 0, 0.5, 0.5}, projection: .Camera},
    {region: {0, 0.5, 0.5, 0.5}, projection: .Front},
    {region: {0.5, 0.5, 0.5, 0.5}, projection: .Right}]

func arrangementViews(arrangement: ViewArrangement)->[..] const Prism.RenderViewConfig
{
    switch arrangement
    {
    case .Split: return SplitViews
    case .Quad:  return QuadViews
    default:     return []
    }
}

func arrangementLabel(arrangement: ViewArrangement)->string
{
    let strings = texts()
    switch #complete arrangement
    {
    case .Single: return strings.cmd_SingleView
    case .Split:  return strings.cmd_SplitViews
    case .Quad:   return strings.cmd_QuadViews
    }
}

const RenderModes: [?] RenderModeChoice = [
    {"lit",              .Lit},
    {"neutral",          .Neutral},
    {"direct",           .DirectLight},
    {"directUntextured", .DirectLightUntextured},
    {"ao",               .AmbientOcclusion}]

private func lightingLabel(mode: LightingMode)->string
{
    let strings = texts()
    switch mode
    {
    case .Normal:  return strings.ui_NaturalLighting
    case .Neutral: return strings.ui_NeutralLighting
    }
}

private struct RenderViewChoice
{
    view:    Prism.ScreenSpaceDebugView
    key:     Input.Key
    id:      WndId = ""
    neutral: bool
}

// The two lightings that have a key, then what a reader inspects on a model, as a material
// inspector of a 3D viewer offers it: the shading normals, the roughness and the occlusion.
private const RenderViews: [?] RenderViewChoice = [
    {.None, .D1, "prism.view.lighting.natural"},
    {.None, .D0, "prism.view.lighting.neutral", true},
    {.Normals, .None, "prism.view.render.view.normals"},
    {.Roughness, .None, "prism.view.render.view.roughness"},
    {.Clusters, .None, "prism.view.render.view.clusters"},
    {.AmbientOcclusion, .None, "prism.view.render.view.ambientOcclusion"}]

// What the Inspect page offers, the shaded model first.
private const InspectionViews: [?] Prism.ScreenSpaceDebugView = [.None, .Normals, .Roughness, .AmbientOcclusion, .Clusters]

// A diagnostic of the renderer, as `prism.view.render.diagnostic.set view:` names it: a screen-space
// buffer, or a view of the probes or of the instance BVH.
struct RendererDiagnostic
{
    name:     string
    screen:   Prism.ScreenSpaceDebugView
    probe:    Prism.ProbeDebugView
}

const Diagnostics: [?] RendererDiagnostic = [
    {name: "normal"},
    {name: "shading-normals", screen: .Normals},
    {name: "roughness", screen: .Roughness},
    {name: "clusters", screen: .Clusters},
    {name: "ao", screen: .AmbientOcclusion},
    {name: "diffuse", screen: .IndirectDiffuse},
    {name: "reflections", screen: .Reflections},
    {name: "reflection-hits", screen: .ReflectionHits},
    {name: "bent-normals", screen: .BentNormals},
    {name: "motion", screen: .MotionVectors},
    {name: "probes", probe: .Probes},
    {name: "probe-state", probe: .ProbeState},
    {name: "probe-light", probe: .IrradianceAtlas},
    {name: "probe-depth", probe: .VisibilityAtlas},
    {name: "bvh", probe: .InstanceBvh}]

// Returns the diagnostic named `name`, or null.
func diagnosticNamed(name: string)->maybe *const RendererDiagnostic
{
    for ref entry in Diagnostics where entry.name == name
    {
        return entry
    }

    return null
}

private func renderViewNumpadKey(key: Input.Key)->Input.Key
{
    switch key
    {
    case .D0: return .NumPad0
    case .D1: return .NumPad1
    default:  return .None
    }
}

// Returns the command that shows `view`, one of the inspection views.
private func renderViewId(view: Prism.ScreenSpaceDebugView)->WndId
{
    for choice in RenderViews where choice.view == view and not choice.neutral
    {
        return choice.id
    }

    return ""
}

// Returns how the render-mode menu names `mode`.
func renderModeLabel(mode: Prism.RenderMode)->string
{
    let strings = texts()
    switch mode
    {
    case .Lit, .Overlays:        return strings.ui_Shaded
    case .Neutral:               return strings.ui_NeutralLighting
    case .DirectLight:           return strings.ui_DirectLight
    case .DirectLightUntextured: return strings.ui_DirectLightUntextured
    case .AmbientOcclusion:      return strings.ui_AmbientOcclusion
    }
}

private func renderViewLabel(view: Prism.ScreenSpaceDebugView, neutral = false)->string
{
    let strings = texts()
    if neutral
    {
        return strings.ui_NeutralLighting
    }

    switch view
    {
    case .None:             return strings.ui_NaturalLighting
    case .AmbientOcclusion: return strings.ui_AmbientOcclusion
    case .IndirectDiffuse:  return strings.ui_IndirectDiffuse
    case .Reflections:      return strings.ui_Reflections
    case .ReflectionHits:   return strings.ui_ReflectionHits
    case .Normals:          return strings.ui_ShadingNormals
    case .BentNormals:      return strings.ui_BentNormals
    case .Roughness:        return strings.ui_Roughness
    case .Clusters:         return strings.ui_Clusters
    case .MotionVectors:    return strings.ui_MotionVectors
    }
}

// Returns how the lens names `diagnostic`.
private func diagnosticLabel(diagnostic: RendererDiagnostic)->string
{
    return diagnostic.screen != .None ? renderViewLabel(diagnostic.screen) : renderDebugLabel(diagnostic.probe)
}

private func renderDebugLabel(view: Prism.ProbeDebugView)->string
{
    let strings = texts()
    switch view
    {
    case .None:            return strings.ui_Off
    case .ProbeState:      return strings.ui_ProbeState
    case .Probes:          return strings.ui_ProbeLight
    case .IrradianceAtlas: return strings.ui_ProbeIrradianceAtlas
    case .VisibilityAtlas: return strings.ui_ProbeVisibilityAtlas
    case .InstanceBvh:     return strings.ui_InstanceBvh
    }
}

// Returns the localized label of a quality preset.
func qualityLabel(quality: Prism.RenderQuality)->string
{
    let strings = texts()
    switch quality
    {
    case .Low:       return strings.ui_QualityLow
    case .Medium:    return strings.ui_QualityMedium
    case .High:      return strings.ui_QualityHigh
    case .UltraHigh: return strings.ui_QualityUltraHigh
    case .Reference: return strings.ui_QualityReference
    }
}

// Returns what Prism shows of the model when `displayView` is the buffer shown: the occlusion
// alone, the surfaces alone for the neutral lighting, the lights alone, or the lit model.
func renderMode(settings: *const ViewerSettings, displayView: Prism.ScreenSpaceDebugView)->Prism.RenderMode
{
    if displayView == .AmbientOcclusion
    {
        return .AmbientOcclusion
    }

    if displayView != .None
    {
        return .Lit
    }

    return settings.mode
}

// Returns how the render thread lights and exposes the frames.
//
// `base` holds the settings the reader chose in the renderer options; the viewer's own controls
// override the light, the exposure, the background and the diagnostics.
func renderSettings(base: Prism.RenderSettings, settings: *const ViewerSettings, hasSceneLights: bool, displayView: Prism.ScreenSpaceDebugView, customSky = false, sunlight = 0_f32)->Prism.RenderSettings
{
    var result = base
    let mode   = renderMode(settings, displayView)
    result.screenSpace.debugView = displayView
    switch displayView
    {
    case .AmbientOcclusion, .BentNormals: result.screenSpace.occlusion.enabled = true
    case .Reflections, .ReflectionHits:   result.screenSpace.reflections.enabled = true
    default: break
    }

    let sky = settings.environmentBackground
    result.background = sky ? .Environment : .Color
    result.exposure   = Prism.Exposure{}.compensated(settings.exposureStops)

    // In a model preview the bundled panorama lights the asset. Its visible
    // background can fill most of the window and overwhelm the subject.
    if sky and not settings.solarSky and not hasSceneLights and not customSky
    {
        result.autoExposure.meterSurfaces = true
    }

    result.environmentIntensity = sky ? 1 : 0
    if sky and not settings.solarSky and hasSceneLights and not customSky
    {
        // The bundled panorama has normalized radiance. Scale its fill with the authored
        // sunlight so a brighter sun does not leave the shaded surfaces in near darkness.
        result.environmentIntensity = Math.max(0.35, sunlight * 0.07)
    }

    let solar = sky and settings.solarSky
    result.solarSky = {solar, cast(f32, settings.solarMinute) / 60}
    if solar
    {
        result.background = .Environment
        result.environmentIntensity = 1
    }
    else if sky
    {
        result.environmentRotation = Angle.fromDegrees(settings.environmentRotation)
    }

    if mode == .Lit and displayView == .None
    {
        result.globalIllumination.debugView = settings.renderDebugView
    }

    return result.inMode(mode)
}

// The first scene of an import, handed by the worker to the window while the import goes on.
#[Swag.NoCopy]
private struct FirstModel
{
    mutex:  Swag.Mutex
    model:  maybe *LoadedModel
    closed: bool     // Whether the window no longer takes a scene.
}

private impl FirstModel
{
    mtd publish(model: *LoadedModel)
    {
        Sync.scopedLock(ref .mutex)
        if .closed
        {
            Memory.delete(model)
            return
        }

        .model = model
    }

    // Returns the scene that waits, which the caller owns.
    mtd take()->maybe *LoadedModel
    {
        Sync.scopedLock(ref .mutex)
        let model = .model
        .model = null
        return model
    }

    // Drops the scene that waits, and any that comes later.
    mtd close()
    {
        Sync.scopedLock(ref .mutex)
        .closed = true
        if .model
        {
            Memory.delete(.model)
            .model = null
        }
    }

    mtd opDrop()
    {
        .close()
    }
}

#[Swag.NoCopy]
private struct LoadedModel
{
    scene:                      Prism.Scene
    summary:                    Prism.SceneSummary
    notices:                    Array!{String}
    debug:                      maybe *Prism.DebugDraw.Overlay
    triangleCount:              u64
    sunlight:                   f32
    importedAt:                 u64
    missingUnrealMeshes:        u32
    substituteUnrealMeshes:     u32
    missingUnrealMaterials:     u32
    approximateUnrealMaterials: u32
    omittedUnrealComponents:    u32
    unrealReport:               Unreal.ImportReport
    unrealSkyAppearance:        Unreal.SkyAppearance
    unrealFog:                  bool
    unrealFixedExposure:        Prism.Exposure = {scale: 0}
    unrealColorGrade:           Unreal.ColorGrade
}

// What a worker needs to write the inspection drawings asked for.
private struct InspectionRequest
{
    fileName: String
    views:    DebugViews     // Attached to the overlay of the viewer, and holds no batch.
    radius:   f32
    settings: ViewerSettings
}

private impl LoadedModel
{
    // Takes what the viewer shows of an opened Unreal scene.
    mtd adopt(unreal: *Unreal.OpenedScene)
    {
        .scene                      = #move unreal.scene
        .missingUnrealMeshes        = unreal.missing
        .substituteUnrealMeshes     = unreal.substituteMeshes
        .missingUnrealMaterials     = unreal.missingMaterials
        .approximateUnrealMaterials = unreal.approximateMaterials
        .omittedUnrealComponents    = unreal.omittedComponents
        .unrealReport               = #move unreal.report
        .unrealSkyAppearance        = unreal.skyAppearance
        .unrealColorGrade           = #move unreal.colorGrade
        .unrealFog                  = .scene.fog.density > 0
        let meter = .scene.metering
        if meter.enabled and meter.minEv100 == meter.maxEv100
        {
            .unrealFixedExposure = Prism.Exposure.fromEv100(meter.minEv100).compensated(meter.compensation)
        }
    }

    // Prepares what the viewer remembers of the scene once the renderer owns it.
    mtd summarize()
    {
        .importedAt    = Time.monotonicTicks()
        .summary       = Prism.SceneSummary.of(ref .scene)
        .notices.add(.scene.ignoredExtensions.toSlice())
        .triangleCount = .scene.triangleCount()
        .unrealReport.placedTriangles = .triangleCount
        .sunlight      = directionalIlluminance(ref .scene)
        .debug         = Memory.new!{Prism.DebugDraw.Overlay}()
    }

    mtd opDrop()
    {
        Memory.delete(.debug)
    }
}

// The UI sees render completions on its own ticks. Sampling the camera with
// those raw intervals turns a steady pan into alternating short and long steps.
// Track the render interval and pay back the timing error over subsequent frames.
struct CameraCadence
{
    interval: f32
    lag:      f32
}

impl CameraCadence
{
    mtd advance(elapsed: f32)->f32
    {
        // After a stall, catch up once and measure the new cadence from scratch.
        if elapsed > 0.2
        {
            let step = elapsed + .lag
            .interval = 0
            .lag      = 0
            return Math.max(step, 0)
        }

        if .interval == 0
        {
            .interval = elapsed
            return elapsed
        }

        const Gain = 0.125_f32
        .interval += (elapsed - .interval) * Gain
        .lag      += elapsed - .interval
        let correction = Math.clamp(.lag * Gain, -0.5 * .interval, 0.5 * .interval)
        .lag -= correction
        return .interval + correction
    }
}

/*
A 3D scene shown as its own picture, after `scope.model`.

The file is imported in the background while `Prism` opens its renderer on a thread of its own.
The window shows each completed image at the density of the display and asks for the next
one, keeping animations and the frame rate display current. Dragging turns the camera around
the scene and the wheel brings it closer.
*/
#[Swag.ReflectPublic]
struct ModelView
{
    using wnd: Wnd

    late
    {
        info:          *Wnd
        modeButton:    *IconButton
        optionsButton: *IconButton
    }

    commandProvider:            Prism.ViewCommands
    summary:                    Prism.SceneSummary     // What the scene commands answer from; the view owns the scene.
    sceneStarted:               u64     // Origin of the water and material shader clock.
    commandPlayers:             Array!{Prism.AnimationPlayer}     // `player` as the animation commands see it.
    view:                       maybe *Prism.View
    settings:                   ViewerSettings                     // Controls of this model, from `g_ModelMemory`.
    prism:                      Prism.ViewOptions                  // Renderer settings of this view, from `g_RendererDefaults`.
    prismBefore:                Prism.RenderOptions                // Renderer settings when the options page opened.
    debug:                      maybe *Prism.DebugDraw.Overlay     // Debug drawing the view borrows until it closes.
    grid:                       maybe *Prism.DebugDraw.Grid        // Grid the debug drawing emits each frame.
    views:                      DebugViews                         // Bounds and normals over the scene.
    arrangement:                ViewArrangement                    // How the frame is split between cameras.
    load:                       Viewer.BackgroundLoad!{LoadedModel}
    importing:                  Unreal.ImportProgress              // Written by the worker while `load` runs.
    firstModel:                 FirstModel                         // Written by the worker while `load` runs.
    partial:                    bool     // Whether the view has the first scene of an import that goes on.
    partialCamera:              u64      // `cameraRevision` when the partial scene was framed.
    inspectionLoad:             Viewer.BackgroundLoad!{DebugViews}
    inspection:                 InspectionRequest                  // Read by the worker while `inspectionLoad` runs.
    inspectionFailed:           bool                               // The drawings could not be written; do not try again.
    skyLoad:                    Viewer.BackgroundLoad!{Pixel.Image}
    skyLoadDiscard:             bool
    skyPath:                    String
    openingSky:                 Pixel.Image     // Wait for the import to say whether the scene has its own lights.
    sceneSky:                   Pixel.Image     // Environment the model brings, in place of the built-in sky; empty without one.
    skyNotice:                  maybe *Toast
    skyRestoring:               bool     // The sky loading is the one `g_ModelMemory` kept.
    hudHover:                   Prism.DebugDraw.HudTarget     // Close mark or link of the HUD under the pointer.
    badges:                     Array!{Prism.DebugDraw.HudBadge}
    closing:                    Viewer.BackgroundOperation
    services:                   Viewer.HostServices
    failure:                    Viewer.FailureDiagnostic
    camera:                     Prism.OrbitCamera
    initialCamera:              Prism.OrbitCamera
    cameraPose:                 Prism.AnimationInstance
    selectedCamera:             u32     // One-based authored camera, or zero for free navigation.
    cpuFrames:                  bool
    requestedFrame:             u64
    collectedFrame:             u64
    displayedFrame:             u64
    displayedSize:              struct {width: u32, height: u32}
    commandTarget:              String
    timingNotice:               maybe *Toast
    profileNotice:              maybe *Toast
    profileReport:              String
    profileTimeline:            String
    noticedProfile:             String
    nextProfilePoll:            u64
    panDepth:                   f32
    orbitPivot:                 Math.Vector3
    flyVelocity:                Math.Vector3
    navigationClock:            Time.Stopwatch
    drawClock:                  Time.Stopwatch     // Runs from the last drawn frame.
    texture:                    Texture
    borrowedView:               bool
    borrowedFrame:              Prism.BorrowedViewFrame
    borrowedTexture:            Texture
    frameWidth:                 u32
    frameHeight:                u32
    captureWidth:               u32
    captureHeight:              u32
    captureRemaining:           u32
    captureIndex:               u32
    captureDirectory:           String
    capturePrefix:              String
    captureFile:                String
    hudDensity:                 f32     // Zero until the first frame applies the overlay, even on a 1× display.
    cameraRevision:             u64
    frameCameras:               [3] u64     // Two CPU readbacks and the one pending request, indexed by serial.
    frameCaptures:              [3] bool    // Whether each was asked for by a capture, in the same order: the window never shows those.
    requestedCamera:            u64
    collectedCamera:            u64
    displayedCamera:            u64
    paintedFrames:              u64
    preparing:                  bool     // The imported model has yet to produce a frame.
    sceneRequest:               u64      // Last frame requested before the scene was handed over; later ones show it.
    loadingPhase:               Viewer.LoadingPhase = .PreparingGraphics
    framesShown:                u64      // Frames that came back and were shown.
    inFlight:                   bool     // Whether a frame was asked for and has not come back yet.
    stale:                      bool                = true     // Whether the camera or the size changed since the last request.
    gesture:                    MouseGesture
    dragOrigin:                 Math.Point
    nodeCount:                  u64
    meshCount:                  u64
    triangleCount:              u64
    pointCount:                 u64
    lineCount:                  u64
    skippedCount:               u64     // Curves and surfaces left out of the scene.
    notices:                    Array!{String}     // What the importer says the scene lacks or replaces.
    missingUnrealMeshes:        u32
    substituteUnrealMeshes:     u32
    missingUnrealMaterials:     u32
    approximateUnrealMaterials: u32
    omittedUnrealComponents:    u32     // Unreal components the import could not place.
    unrealReport:               Unreal.ImportReport
    unrealSkyAppearance:        Unreal.SkyAppearance
    unrealFog:                  bool
    unrealFixedExposure:        Prism.Exposure      = {scale: 0}
    unrealColorGradeIntensity:  f32                 = -1
    unrealColorGrade:           Unreal.ColorGrade
    sceneRadius:                f32                 = 1
    hasSceneLights:             bool
    sunlight:                   f32

    pointerNavigation: Array!{PointerNavigation}

    // Playback of the scene's clips: the player the render thread poses the scene with, and the
    // clock that advances it.
    clipNames:          Array!{String}
    clipDurations:      Array!{f32}
    player:             Prism.AnimationPlayer
    animationClock:     Time.Stopwatch
    cameraCadence:      CameraCadence
}

impl ModelView
{
    // Degrees the camera turns for each pixel the pointer travels.
    const DragDegreesPerPixel = 0.4_f32

    // Factor applied to the camera distance by one wheel step.
    const WheelDolly = 0.85_f32

    // Starts the renderer and the import without waiting for either.
    func create(host: Viewer.Host)->*ModelView fail
    {
        let services = host.services()
        let opening  = services.openRequestedAt ? services.openRequestedAt : Time.monotonicTicks()
        let app      = host.contentParent().app()
        let backend  = app.vulkanDevice()
        var view: *Prism.View
        if let device = backend
        {
            view = try Prism.View.openBorrowed(device)
        }
        else
        {
            view = try Prism.View.start()
        }

        defer #fail Prism.View.close(view)
        view.recordOpening(.Requested, opening)
        var sky = try builtInSky()
        let grid = Memory.new!{Prism.DebugDraw.Grid}()
        defer #fail Memory.delete(grid)
        with let result = Wnd.create!{ModelView}(host.contentParent(), "scope.model")
        {
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .wndFlags        |= WndFlags.NoFocusRing
            .openingSky      = #move sky
            .view            = view
            .borrowedView    = backend != null
            .grid            = grid
            .services        = services
            .camera          = defaultCamera()
            .initialCamera   = .camera
            .settings        = g_ModelMemory.settings
            .commandTarget   = Guid128.random().toString()
            .prism.bind(view, g_RendererDefaults.options)
            hideHostSettings(ref .prism)
            .prism.sigChanged.add(func|owner = result|(_) { owner.rendererChanged() })
            .commandProvider = {view: view, camera: ref .camera, options: ref .prism,
                                cameraChanged: func|owner = result|()->Prism.CameraChange
            {
                return owner.submitCommandCamera()
            }, samplePresentedFrame: func|owner = result|(x, y, expected)->Prism.ViewPick
            {
                return owner.pickPresentedFrame(x, y, expected)
            }, cleaned: func|owner = result|()
            {
                owner.cleanViewerRendering()
            }, summary: ref .summary, players: ref .commandPlayers, acceptPlayers: func|owner = result|(players) fail
            {
                try owner.adoptCommandPlayers(players)
            }, variantChanged: func|owner = result|()->Prism.CameraChange
            {
                return owner.submitCommandFrame()
            }}
            .registerAction!{ModelCommands}()
            for option in ModelCommands.Switches
            {
                let wording = switchWording(option)
                if wording.key != .None
                {
                    .registerKeyShortcut(.None, wording.key, wording.bindId)
                }
            }

            let gap = .themeMetrics().action_Gap
            .info       = host.createInfoGroup(4 * Viewer.ReadingCellSize + 3 * gap)
            .info.owner = result
            .createReadingCommand(ModelCommands.Recenter)
            .createReadingCommand(ModelCommands.Grid)
            .modeButton    = .createReadingCommand(ModelCommands.RenderModes)
            .optionsButton = .createReadingCommand(ModelCommands.Options)
        }

        result.restoreSky()
        result.load.fileName = host.fileName()
        let importing        = ref result.importing
        let firstModel       = ref result.firstModel
        result.load.start(func|view = result, importing, firstModel|()->LoadedModel fail => try loadModel(view.load.fileName, importing, firstModel), result)
        result.app().registerFrameEvent(result)
        return result
    }

    // Reports whether the complete model has yet to be presented.
    mtd const isLoading()->bool => .load.isPending() or .preparing or .failure.kind != .None

    // Keeps the host's loading box over the view until it shows a frame, be it of a partial scene.
    mtd const needsLoadingOverlay()->bool => .isLoading() and (not .framesShown or .failure.kind != .None)

    // Reports whether the import has given nothing to show yet.
    mtd const awaitsScene()->bool => .load.isPending() and not .partial

    // Reports the latest renderer stage even when the first frame is still unavailable.
    mtd readLoadingProgress()->Viewer.LoadingProgress
    {
        if .awaitsScene()
        {
            return {phase: .ReadingModel, detail: .importDetail()}
        }

        if not .preparing or not .view
        {
            return {}
        }

        return .rendererLoadingProgress(.view.takeActivity(), .view.cookStats())
    }

    // Says what the importer is doing, or nothing for a format that does not report it.
    private mtd const importDetail()->String
    {
        let total = .importing.total.load()
        if not total
        {
            return ""
        }

        let wording = texts()
        let stage   = cast #bit (Unreal.ImportStage, .importing.stage.load())
        switch #complete stage
        {
        case .Opening:   return ""
        case .Actors:    return Format.toString(wording.ui_ReadingActors, .importing.actors.load(), total)
        case .Meshes:    return Format.toString(wording.ui_ReadingMeshes, .importing.meshes.load(), .importing.actors.load(), total)
        case .Finishing: return String.from(wording.ui_PreparingModel)
        }
    }

    mtd rendererLoadingProgress(activity: Prism.ViewActivity, cooks: Prism.ViewCookStats)->Viewer.LoadingProgress
    {
        if activity.has(.Upload) or cooks.pipelines.cooked or cooks.pipelines.failed
        {
            .loadingPhase = .PreparingFirstFrame
        }
        else if activity.has(.Shaders) and .loadingPhase == .PreparingGraphics
        {
            .loadingPhase = .PreparingShaders
        }

        if cooks.pipelines.cooking
        {
            .loadingPhase = .PreparingFirstFrame
            let wording = appStrings()
            let name    = cooks.pipelineName.toString()
            switch name
            {
            case "Probe trace (hardware)":
                return {phase: .PreparingShaders, detail: String.from(wording.ui_PreparingHardwareProbePipeline)}

            case "Probe trace (software)":
                return {phase: .PreparingShaders, detail: String.from(wording.ui_PreparingSoftwareProbePipeline)}

            case "Ray tracing acceleration structures":
                return {phase: .PreparingShaders, detail: String.from(wording.ui_PreparingAccelerationStructures)}

            case "Restore ray tracing acceleration structures":
                return {phase: .PreparingShaders, detail: String.from(wording.ui_RestoringAccelerationStructures)}

            default:
                if name.count
                {
                    return {phase: .PreparingShaders, detail: Format.toString(wording.ui_PreparingNamedPipeline, name)}
                }

                return {phase: .PreparingShaders}
            }
        }

        if cooks.environment.cooking
        {
            return {phase: .PreparingEnvironment}
        }

        if cooks.meshes.cooking
        {
            return {phase: .PreparingMeshes}
        }

        if cooks.textures.cooking
        {
            return {phase: .PreparingTextures}
        }

        return {phase: .loadingPhase}
    }

    // Stops unfinished opening. A presented view keeps its image until
    // destruction, so the host can use it during the transition to the next document.
    mtd retire()->bool
    {
        let importDone = .load.retire()
        let skyDone    = .skyLoad.retire()
        let drawnDone  = .inspectionLoad.retire()
        if let view = .view where not .framesShown
        {
            let rendererView: *Prism.View = view
            .app().unregisterFrameEvent(me)
            .clearBorrowedTexture()
            .view = null
            if .borrowedView
            {
                Prism.View.close(rendererView)
            }
            else
            {
                .closing.submit(func|rendererView|() { Prism.View.close(rendererView) }, me)
            }
        }

        return importDone and skyDone and drawnDone and (not .closing.isPending() or .closing.isDone())
    }

    // The host can replace a failed viewer once its workers have released it.
    private mtd reportFailure()
    {
        if .failure.kind != .None and .retire()
        {
            .services.failed(me, ref .failure)
        }
    }

    // Shows the inspection drawings the settings ask for. One asked for the first time is written on
    // a worker from the file, as the scene belongs to the renderer by then.
    private mtd showInspection()
    {
        if not .debug
        {
            return
        }

        .views.show(.settings)
        if .load.isPending() or .inspectionFailed or .inspectionLoad.started or not .views.isMissing(.settings)
        {
            return
        }

        .inspection.fileName = String.from(.load.fileName)
        .inspection.radius   = .sceneRadius
        .inspection.settings = .settings
        .inspection.views.attach(.debug)
        let request = ref .inspection
        .inspectionLoad.start(func|request|()->DebugViews fail => try loadInspection(request), me)
    }

    private mtd finishInspection()
    {
        var built: DebugViews
        .inspectionFailed = .inspectionLoad.finishDiagnostic(ref built).kind != .None
        .views.adopt(ref built)

        // Another drawing may have been asked for meanwhile.
        .showInspection()
        .stale = true
        .invalidate()
    }

    // Shows the first scene of the import when it has just come.
    private mtd showFirstScene()
    {
        if not .load.isPending() or not .view or .failure.kind != .None
        {
            return
        }

        if let first = .firstModel.take()
        {
            .showScene(#move deref first, partial: true)
            Memory.delete(first)
            .services.showDetails(me, .identity())
            .services.loadingChanged(me)
        }
    }

    // Hands the imported scene to the render thread and frames it.
    //
    // A `partial` scene comes first from an import that goes on. The complete one then replaces it
    // under the same camera when the user has moved it meanwhile.
    private mtd showScene(model: #move LoadedModel, partial = false)
    {
        let keepsCamera = .partial and .cameraRevision != .partialCamera
        if not keepsCamera
        {
            .cancelPointerNavigation()
        }

        .partial                    = partial
        .preparing                  = true
        .sceneRequest               = .requestedFrame
        .nodeCount                  = model.summary.counts.nodes
        .meshCount                  = model.summary.counts.meshes
        .triangleCount              = model.triangleCount
        .pointCount                 = model.summary.counts.points
        .lineCount                  = model.summary.counts.lines
        .skippedCount               = model.summary.counts.skippedPrimitives
        .missingUnrealMeshes        = model.missingUnrealMeshes
        .substituteUnrealMeshes     = model.substituteUnrealMeshes
        .missingUnrealMaterials     = model.missingUnrealMaterials
        .approximateUnrealMaterials = model.approximateUnrealMaterials
        .omittedUnrealComponents    = model.omittedUnrealComponents
        .unrealReport               = #move model.unrealReport
        .unrealSkyAppearance        = model.unrealSkyAppearance
        .unrealFog                  = model.unrealFog
        .unrealFixedExposure        = model.unrealFixedExposure
        .hasSceneLights             = model.summary.counts.lights != 0
        .sunlight                   = model.sunlight
        .summary                    = #move model.summary
        .notices                    = #move model.notices
        .sceneStarted               = Time.monotonicMilliseconds()
        if not .summary.cameras.items.isEmpty()
        {
            .cameraPose = .summary.cameras.createPose()
        }

        var framing = .camera
        if .summary.hasAuthored
        {
            framing = .summary.authored
        }
        else
        {
            framing.fit(.summary.bounds)
        }

        .initialCamera = framing
        .sceneRadius   = framing.sceneRadius
        if keepsCamera
        {
            .camera.sceneRadius = framing.sceneRadius
        }
        else
        {
            .camera         = framing
            .orbitPivot     = framing.target
            .selectedCamera = 0
        }

        // The view goes on borrowing the drawings it got with a partial scene.
        if not .debug
        {
            .debug      = model.debug
            model.debug = null
            .views.attach(unwrap .debug)
        }

        .showInspection()
        .prepareAnimation()

        let view = unwrap .view
        view.recordOpening(.Imported, model.importedAt)
        .sceneSky = #move model.scene.environment
        if .sceneSky.isValid() and .skyPath.isEmpty()
        {
            .openingSky = .sceneSky
        }

        if partial
        {
            // The complete scene may need the same sky.
            var sky = .openingSky
            view.setEnvironment(#move sky, extractSun: .usesPanoramaSun())
        }
        else
        {
            view.setEnvironment(#move .openingSky, extractSun: .usesPanoramaSun())
        }

        let hasGrade = model.unrealColorGrade.lut.size != 0
        if hasGrade or .unrealColorGradeIntensity >= 0
        {
            view.setColorLut(#move model.unrealColorGrade.lut)
        }

        .unrealColorGradeIntensity = hasGrade ? model.unrealColorGrade.intensity : -1
        .unrealColorGrade          = #move model.unrealColorGrade

        .applyOverlays()
        .applyArrangement()
        view.setRenderSettings(.frameSettings())
        view.setScene(#move model.scene)
        .partialCamera = .cameraRevision
        .stale         = true
        .invalidate()
    }

    // Returns the line the host shows about this file.
    mtd identity()->String
    {
        var result = Format.toString(texts().ui_Identity, shortCount(.triangleCount), shortCount(.meshCount), shortCount(.nodeCount))
        let parts: [8] struct {count: u64, text: string} = [{.pointCount, texts().ui_PointCount},
                                                     {.lineCount, texts().ui_LineCount},
                                                     {.skippedCount, texts().ui_SkippedPrimitives},
                                                     {.omittedUnrealComponents, texts().ui_OmittedUnrealComponents},
                                                     {.missingUnrealMeshes, texts().ui_MissingUnrealMeshes},
                                                     {.substituteUnrealMeshes, texts().ui_SubstituteUnrealMeshes},
                                                     {.missingUnrealMaterials, texts().ui_MissingUnrealMaterials},
                                                     {.notices.count, texts().ui_ImportNotices}]
        for part in parts where part.count
        {
            result += ", "
            result += Format.toString(part.text, shortCount(part.count))
        }

        return result
    }

    private mtd frameSettings()->Prism.RenderSettings
    {
        var result = renderSettings(.prism.render, ref .settings, .hasSceneLights, .renderView(), customSky: .hasOwnSky(), sunlight: .sunlight)
        result.useSceneEnvironmentIntensity = .settings.environmentBackground and not .settings.solarSky and .skyPath.isEmpty() and
                                              result.mode == .Lit and .renderView() == .None
        result.useSceneAtmosphere = result.useSceneEnvironmentIntensity
        if result.mode != .Neutral and .renderView() == .None
        {
            if result.useSceneEnvironmentIntensity
            {
                .unrealSkyAppearance.apply(ref result)
            }

            if .unrealFog and result.mode != .DirectLightUntextured
            {
                result.volumetricFog.enabled = true
            }

            .unrealColorGrade.apply(ref result)

            if .unrealColorGradeIntensity >= 0
            {
                result.colorLutIntensity *= .unrealColorGradeIntensity
            }

            if .unrealFixedExposure.scale > 0 and not .camera.metering.fixed
            {
                result.exposure = .unrealFixedExposure.compensated(.settings.exposureStops)
                result.autoExposure.enabled = false
            }
        }

        if .usesPanoramaSun() and result.shadows.enabled and not result.solarSky.enabled and result.environmentIntensity > 0
        {
            result.contactShadows.enabled = true
        }

        return result
    }

    // Asks the render thread for a frame once the import has been collected.
    mtd requestFrame(ahead: bool = false)
    {
        let rect    = .clientRect()
        let density = .surface ? .surface.dpiScale : 1
        let width   = .captureWidth ? .captureWidth : cast(u32, Math.round(rect.width * density))
        let height  = .captureHeight ? .captureHeight : cast(u32, Math.round(rect.height * density))
        if not .view or (.inFlight and not ahead) or .awaitsScene() or width < 1 or height < 1
        {
            return
        }

        let ground     = .themeColors().view_Bk
        let background = Vector4{ground.r / 255.0, ground.g / 255.0, ground.b / 255.0, 1}
        if density != .hudDensity
        {
            var hud = .prism.hud
            hud.scale = density
            .view.setHud(hud)
            .hudDensity = density
        }

        .grid!.set(.gridSettings())
        .showInspection()
        .collectBadges()
        .view.setBadges("", "", .badges.toSlice())
        .view.setQualityName(.prism.qualityName())
        if .approximateUnrealMaterials
        {
            // The HUD of the renderer speaks English only: its font has no accents.
            .view.setHudWarning("approximated-materials", Format.toString("% % partly supported", .approximateUnrealMaterials,
                                                                                .approximateUnrealMaterials == 1 ? "material" : "materials"), .Warning, .Materials)
        }
        else
        {
            .view.removeHudWarning("approximated-materials")
        }

        .view.setRenderSettings(.frameSettings())
        let camera    = .frameCamera()
        let sceneTime = cast(f64, Time.monotonicMilliseconds() - .sceneStarted) * 0.001
        // The requested target is brought near the eye; the renderedViews keep turning around the orbit's.
        .view.setRenderViewPivot(.camera.distance)
        let serial    = .view.request(camera, width, height, background, false, sceneTime)
        .frameCameras[serial % .frameCameras.count]   = .cameraRevision
        .frameCaptures[serial % .frameCaptures.count] = .captureActive()
        .requestedFrame  = serial
        .requestedCamera = .cameraRevision
        .stale           = false
        .inFlight        = true
    }

    mtd captureActive()->bool => .captureRemaining != 0

    mtd beginImageCapture(file: string, width, height: u32)
    {
        .captureFile      = String.from(file)
        .captureDirectory = ""
        .capturePrefix    = ""
        .captureWidth     = width
        .captureHeight    = height
        .captureIndex     = 0
        .captureRemaining = 1
        .requestFrame(ahead: true)
    }

    mtd beginFrameCapture(directory, prefix: string, width, height, frames: u32)
    {
        .captureFile      = ""
        .captureDirectory = String.from(directory)
        .capturePrefix    = String.from(prefix)
        .captureWidth     = width
        .captureHeight    = height
        .captureIndex     = 0
        .captureRemaining = frames
        .requestFrame(ahead: true)
    }

    private mtd saveCapturedFrame(image: *const Pixel.Image) fail
    {
        var path = String.from(.captureFile)
        if path == ""
        {
            let file = Format.toString("%-%.png", .capturePrefix, .captureIndex + 1)
            path = Path.combine(.captureDirectory.toString(), file.toString())
        }

        let bytes = try Pixel.Png.encodeToBytes(deref image)
        try File.writeAllBytesAtomic(path.toString(), bytes.toSlice())
        .captureIndex += 1
        .captureRemaining -= 1
        if not .captureRemaining
        {
            .captureWidth  = 0
            .captureHeight = 0
            .captureFile   = ""
            .capturePrefix = ""
            .captureDirectory = ""
        }
    }

    // Saves `image` if a capture still waits for one, and ends the capture when that fails.
    //
    // The image has the size of the capture: the window keeps the picture it shows, which this one would distort.
    private mtd finishCapture(image: *const Pixel.Image)
    {
        if not .captureActive()
        {
            return
        }

        discard catch .saveCapturedFrame(image) as error
        {
            .captureRemaining = 0
            .captureWidth     = 0
            .captureHeight    = 0
            .captureFile      = ""
            .capturePrefix    = ""
            .captureDirectory = ""
            .failure          = Viewer.FailureDiagnostic.fromRenderFailure(Errors.message(error))
            .reportFailure()
        }
    }

    // Prism reserves a readback slot before recording. With both slots
    // occupied only one more request fits. A fourth replaces its pose.
    // Keep two requests at rest and in manual navigation: the GPU then starts a frame as soon as
    // the last one ends, and the input latency stays low.
    // Match by serial because the worker can skip a superseded request.
    mtd tickFrame()
    {
        if .borrowedView
        {
            // Replace a pending preview request before the borrowed renderer extracts
            // the new scene. Its camera determines distance membership on that first frame.
            if .preparing and .sceneRequest == .requestedFrame and .inFlight
            {
                .requestFrame(ahead: true)
            }

            let drawn = catch .view!.drawBorrowedRequest() as error
            {
                .inFlight  = false
                .preparing = false
                .failure   = Viewer.FailureDiagnostic.fromRenderFailure(Errors.message(error))
                .reportFailure()
                return
            }

            .awaitFrame(drawn)
        }

        if .collectFrame()
        {
            // A frame requested before the scene was handed over still shows the one before.
            let first = .preparing and .collectedFrame > .sceneRequest
            .preparing       = .preparing and not first
            .inFlight        = .collectedFrame != .requestedFrame
            .framesShown     += 1
            .collectedCamera = .frameCameras[.collectedFrame % .frameCameras.count]
            .invalidate()

            if first
            {
                .services.loadingChanged(me)
            }
        }
        else
        {
            if .failure.kind != .None
            {
                .reportFailure()
                return
            }

            let reason = .view!.frameFailure()
            if not reason.isEmpty()
            {
                .inFlight  = false
                .preparing = false
                .failure   = Viewer.FailureDiagnostic.fromRenderFailure(reason)
                .reportFailure()
                return
            }
        }

        let playing = .isAnimationPlaying()
        let limit   = playing and .cpuFrames ? cast(u64, .frameCameras.count) : 2_u64
        if .inFlight and (.requestedFrame >= .collectedFrame + limit or .preparing)
        {
            return
        }

        if playing
        {
            .advanceAnimation()
        }

        .requestFrame(.inFlight)
    }

    // Comes back soon for a requested frame that waits for the GPU, and keeps the pace of a display between two draws.
    private mtd awaitFrame(drawn: bool)
    {
        const PollUs = 1_000_u64
        const PaceUs = 16_000_u64
        if drawn
        {
            .drawClock.restart()
        }
        else if .inFlight
        {
            let elapsed = .drawClock.elapsedMicroseconds()
            .app().wakeWithin(elapsed + PollUs < PaceUs ? PaceUs - elapsed : PollUs)
        }
    }

    // Takes the latest borrowed frame, or uploads a readback for offscreen use.
    mtd collectFrame()->bool
    {
        if .borrowedView
        {
            let collected = catch .collectBorrowedFrame() as error
            {
                .inFlight  = false
                .preparing = false
                .failure   = Viewer.FailureDiagnostic.fromRenderFailure(Errors.message(error))
                return false
            }

            return collected
        }

        var serial: u64
        let frame = .view!.takeFrame(ref serial)
        if frame.width == 0
        {
            return false
        }

        if .frameCaptures[serial % .frameCaptures.count]
        {
            .finishCapture(ref frame)
            .collectedFrame = serial
            return true
        }

        let renderer = .app().renderer
        if not .texture.isValid() or
           .texture.width != frame.width or
           .texture.height != frame.height or
           not renderer.updateTexture(.texture, frame.pixels.toSlice())
        {
            renderer.removeTexture(ref .texture)
            .texture = renderer.addImage(frame)
        }

        .cpuFrames      = true
        .collectedFrame = serial
        .frameWidth     = cast(u32, frame.width)
        .frameHeight    = cast(u32, frame.height)
        return true
    }

    mtd collectBorrowedFrame()->bool fail
    {
        let view  = unwrap .view
        let frame = view.takeBorrowedFrame()
        if not frame.lease.isValid()
        {
            return false
        }

        defer #fail discard view.releaseBorrowedFrame(frame.lease)
        if .frameCaptures[frame.serial % .frameCaptures.count]
        {
            let device: Gpu.IDevice = unwrap .app().vulkanDevice()
            let image = try Prism.readTarget(device, frame.target)
            .finishCapture(ref image)
            .collectedFrame = frame.serial
            discard view.releaseBorrowedFrame(frame.lease)
            return true
        }

        let renderer = try cast(*Pixel.RenderGpu, .app().renderer)
        let texture  = try renderer.borrowTargetColor(frame.target, bottomUp: true)
        .clearBorrowedTexture()
        .borrowedFrame   = frame
        .borrowedTexture = texture
        .cpuFrames       = false
        .collectedFrame  = frame.serial
        .frameWidth      = cast(u32, texture.width)
        .frameHeight     = cast(u32, texture.height)
        return true
    }

    mtd clearBorrowedTexture()
    {
        if not .borrowedFrame.lease.isValid()
        {
            return
        }

        let app = .app()
        app.renderer.removeTexture(ref .borrowedTexture)
        let backend = unwrap app.vulkanDevice()

        // Frame events and deferred destruction run between painter submissions on this thread.
        let lastUse = backend.graphicsTicket()
        Swag.require(.view!.releaseBorrowedFrame(.borrowedFrame.lease, lastUse))
        .borrowedFrame = {}
    }

    // Returns the grid the render thread draws, its cells following the size of the scene.
    mtd gridSettings()->Prism.DebugDraw.GridSettings
    {
        var result: #returntype
        result.visible  = .settings.isOn(.Grid)
        result.cellSize = .gridCellSize()
        return result
    }

    // Returns the size of a minor cell: the power of ten that cuts the scene radius into about
    // ten cells, as a viewer's floor grid follows the model it shows.
    mtd gridCellSize()->f32
    {
        let radius = Math.max(.sceneRadius, 1e-3)
        return cast(f32, Math.pow(10.0, Math.floor(Math.log10(cast(f64, radius) * 0.2))))
    }

    // Draws the scene again with the renderer settings the options changed. A setting read on
    // upload waits for the next scene: the scene is not loaded again.
    mtd rendererChanged()
    {
        .hudDensity = 0
        .gridChanged(remember: false)
    }

    mtd gridChanged(remember = true)
    {
        if remember
        {
            g_ModelMemory.settings = .settings
        }

        .grid?.set(.gridSettings())
        .info.updateCommandState()
        .stale = true
        .invalidate()
    }

    mtd applySwitchShortcut(evt: *const KeyEvent)->bool
    {
        if evt.kind != .Pressed
        {
            return false
        }

        if let id = .keyShortcut(evt.modifiers, evt.key) where ModelCommands.switchFor(id) != null
        {
            .sendCommandEvent(id)
            return true
        }

        return false
    }

    mtd stopNavigation()
    {
        .cancelPointerNavigation()
        if .gesture != .None
        {
            .gesture = .None
            if .mouseCapture() == me
            {
                .releaseMouse()
            }
        }

        .flyVelocity = {}
        .navigationClock.reset()
    }

    mtd tickNavigation()
    {
        .applyPointerNavigation()
        if not .hasFocus() or .awaitsScene() or not .pointerNavigation.isEmpty()
        {
            .flyVelocity = {}
            .navigationClock.reset()
            return
        }

        let seconds = Math.min(cast(f32, .navigationClock.elapsedMicroseconds()) * 1e-6, 0.1)
        .navigationClock.restart()
        .advanceNavigation(seconds)
    }

    mtd advanceNavigation(seconds: f32)
    {
        let keyboard  = ref .app().keyboard
        let modifiers = keyboard.pressedModifiers()
        let shifted   = modifiers == .Shift
        if shifted
        {
            let yaw   = cast(f32, keyboard.isKeyPressed(.Left)) - cast(f32, keyboard.isKeyPressed(.Right))
            let pitch = cast(f32, keyboard.isKeyPressed(.Up)) - cast(f32, keyboard.isKeyPressed(.Down))
            if yaw != 0 or pitch != 0
            {
                let degrees = 75 * seconds
                .lookFromEye(Angle.fromDegrees(yaw * degrees), Angle.fromDegrees(pitch * degrees))
                return
            }
        }

        let axes = .camera.axes()
        var direction: Math.Vector3
        if modifiers == .None or shifted
        {
            if keyboard.isKeyPressed(.W) or
               keyboard.isKeyPressed(.Z) or
               (not shifted and keyboard.isKeyPressed(.Up))
            {
                direction -= axes.back
            }

            if keyboard.isKeyPressed(.S) or (not shifted and keyboard.isKeyPressed(.Down))
            {
                direction += axes.back
            }

            if keyboard.isKeyPressed(.D) or (not shifted and keyboard.isKeyPressed(.Right))
            {
                direction += axes.right
            }

            if keyboard.isKeyPressed(.A) or
               keyboard.isKeyPressed(.Q) or
               (not shifted and keyboard.isKeyPressed(.Left))
            {
                direction -= axes.right
            }

            if keyboard.isKeyPressed(.Space) or keyboard.isKeyPressed(.PageUp)
            {
                direction.y += 1
            }

            if keyboard.isKeyPressed(.C) or keyboard.isKeyPressed(.PageDown)
            {
                direction.y -= 1
            }
        }

        let speed = Math.max(.sceneRadius * 0.3, 0.001)
        if direction.lengthSquared() < 1e-6 and .flyVelocity.lengthSquared() < speed * speed * 1e-6
        {
            .flyVelocity = {}
            return
        }

        let desired = direction.normalizedOrZero() * speed * (shifted ? 3 : 1)

        // Integrate the exponential change in speed over the whole frame, including when braking.
        let response   = 12_f32
        let decay      = Math.exp(-response * seconds)
        let difference = .flyVelocity - desired
        .translateCamera(desired * seconds + difference * ((1 - decay) / response))
        .flyVelocity = desired + difference * decay
    }

    mtd invalidateCamera()
    {
        // The frame callback requests the new camera and invalidates when its image arrives.
        .selectedCamera = 0
        .cameraRevision += 1
        .stale = true
    }

    mtd translateCamera(delta: Math.Vector3)
    {
        .camera.target += delta
        .orbitPivot    += delta
        .invalidateCamera()
    }

    mtd rotateAroundPivot(yaw, pitch: Angle)
    {
        // Keep the pivot at the same place in the viewport, including off-center pivots.
        .flyVelocity = {}
        let before = .camera.axes()
        let offset = .camera.position() - .orbitPivot
        .camera.orbit(yaw, pitch)
        let after = .camera.axes()
        let eye   = .orbitPivot + after.right * offset.dot(before.right) +
                    after.up * offset.dot(before.up) +
                    after.back * offset.dot(before.back)
        .camera.target = eye - after.back * .camera.distance
        .invalidateCamera()
    }

    private mtd lookFromEye(yaw, pitch: Angle)
    {
        .flyVelocity = {}
        let eye = .camera.position()
        .camera.orbit(yaw, pitch)
        .camera.target += eye - .camera.position()
        .orbitPivot    = .camera.target
        .invalidateCamera()
    }

    mtd turnCamera(gesture: MouseGesture, delta: Math.Point)
    {
        let yaw   = Angle.fromDegrees(-delta.x * DragDegreesPerPixel)
        let pitch = Angle.fromDegrees(delta.y * DragDegreesPerPixel)
        switch gesture
        {
        case .Orbit:
            .rotateAroundPivot(yaw, pitch)

        case .Look:
            .lookFromEye(yaw, pitch)

        case .Pan:
            let axes  = .camera.axes()
            let units = .unitsPerPixel(.panDepth)
            .translateCamera((axes.up * delta.y - axes.right * delta.x) * units)

        case .None:
            break
        }
    }

    private mtd unitsPerPixel(depth: f32)->f32
    {
        return .camera.halfHeightAt(depth) * 2 / Math.max(.clientRect().height, 1)
    }

    mtd pickPresentedFrame(x, y: u32, expected: u64 = 0)->Prism.ViewPick
        where ends any Prism.View
    {
        if let view = .view where .displayedFrame and (not expected or expected == .displayedFrame)
        {
            return view.pickFrame(x, y, .displayedFrame)
        }

        return {frameRequest: .displayedFrame, width: .displayedSize.width, height: .displayedSize.height}
    }

    mtd pickCoordinates(position: Math.Point)->struct {x: u32, y: u32, valid: bool}
    {
        let rect = .clientRect()
        let size = .displayedSize
        if not size.width or not size.height or not rect.contains(position)
        {
            return {0, 0, false}
        }

        return {cast(u32, (position.x - rect.x) * size.width / rect.width),
                cast(u32, (position.y - rect.y) * size.height / rect.height), true}
    }

    mtd cursorPivot(position: Math.Point, hit: Prism.PickingHit)->Math.Vector3
    {
        let axes = .camera.axes()
        let eye  = .camera.position()
        if hit.isValid() and (eye - hit.position).dot(axes.back) > 0
        {
            return hit.position
        }

        let rect  = .clientRect()
        let depth = Math.max((eye - .orbitPivot).dot(axes.back), .sceneRadius * 0.05)
        let units = .unitsPerPixel(depth)
        return eye - axes.back * depth + axes.right * ((position.x - rect.horzCenter()) * units) +
               axes.up * ((rect.vertCenter() - position.y) * units)
    }

    mtd zoomCamera(pivot: Math.Vector3, delta: f32)
    {
        .orbitPivot = pivot
        let eye      = .camera.position()
        let depth    = (eye - pivot).dot(.camera.axes().back)
        let distance = .camera.distance
        let height   = .camera.halfHeight
        .camera.dolly(Math.pow(WheelDolly, delta))
        var zoomedEye = pivot + (eye - pivot) * (.camera.distance / distance)
        if .camera.isOrthographic()
        {
            // The view narrows around the pivot, at the same depth.
            let back = .camera.axes().back
            let side = eye - pivot - back * depth
            zoomedEye = pivot + back * depth + side * (.camera.halfHeight / height)
        }

        .camera.target += zoomedEye - .camera.position()
        .invalidateCamera()
    }

    private mtd queueNavigationPick(action: PointerNavigationAction, position: Math.Point, wheel: f32 = 0)
    {
        var navigation = PointerNavigation{action: action, position: position, wheel: wheel}
        let pixel      = .pickCoordinates(position)
        if let view = .view where pixel.valid and .displayedFrame
        {
            navigation.pick = view.requestPick(pixel.x, pixel.y, .displayedFrame)
        }

        .pointerNavigation.add(navigation)
    }

    // Keep input order even if the button was released or another gesture started while the
    // picked frame was still on the render thread.
    private mtd applyPointerNavigation()
    {
        var applied = 0_u64
        for navigation in .pointerNavigation
        {
            var result: Prism.ViewPick
            if let view = .view where navigation.pick and not view.takePick(navigation.pick, ref result)
            {
                break
            }

            switch navigation.action
            {
            case .Orbit:
                .orbitPivot = .cursorPivot(navigation.position, result.surface)

            case .Pan:
                let pivot = .cursorPivot(navigation.position, result.surface)
                let depth = (.camera.position() - pivot).dot(.camera.axes().back)
                .panDepth = Math.max(depth, .frameCamera().depthRange().nearPlane)

            case .Zoom:
                .zoomCamera(.cursorPivot(navigation.position, result.surface), navigation.wheel)

            case .Drag:
                .turnCamera(navigation.gesture, navigation.drag)
            }

            applied += 1
        }

        .pointerNavigation.removeAtOrdered(0, applied)
    }

    private mtd cancelPointerNavigation()
    {
        if let view = .view
        {
            for navigation in .pointerNavigation where navigation.pick
            {
                view.cancelPick(navigation.pick)
            }
        }

        .pointerNavigation.clear()
    }

    mtd frameCamera()->Prism.OrbitCamera
    {
        // Both pointer modes and keyboard navigation can bring the camera close to a surface.
        var result = .camera
        let eye    = result.position()
        let travel = (eye - .initialCamera.position()).length()
        let reach  = .initialCamera.depthRange().farPlane + travel
        result.distance    = Math.min(result.distance, .sceneRadius * 0.25)
        result.target      += eye - result.position()
        result.sceneRadius = reach * 0.5
        if not .unrealReport.file.isEmpty() and not result.nearClip
        {
            // Unreal distances are in meters here. Keep close subjects visible even
            // when a landscape extends kilometers beyond the current viewpoint.
            result.nearClip = Unreal.previewNearClip(result.distance)
        }

        return result
    }

    #[Swag.Discardable]
    mtd createReadingCommand(id: WndId)->*IconButton
        where ends any Wnd.children => Viewer.createReadingCommandButton(.info, id)

    mtd resetCamera()
    {
        .stopNavigation()
        .selectedCamera = 0
        .camera         = .initialCamera
        .orbitPivot     = .camera.target
        .cameraRevision += 1
        .gridChanged()
    }

    // Returns the light, the inspection and the drawings to the factory settings, under the
    // built-in sky: the picture shows no badge then. The camera and the playback stay.
    mtd resetRendering(remember = true)
    {
        catch .resetSky(remember)
        .settings = {}
        .restore(RestoreGather)
        .restore(RestoreShadows)
        .restore(RestoreIndirect)
        .showInspection()
        .gridChanged(remember)
    }

    // Puts the viewer's own rendering settings back for a clean render, which keeps the grid.
    private mtd cleanViewerRendering()
    {
        let grid = .settings.gridVisible
        .resetRendering(remember: false)
        .settings.gridVisible = grid
        .gridChanged(false)
    }

    // Opens the rendering, inspection and playback options.
    mtd showOptions()
        where ends any IconButton
        where ends any SurfaceWnd
        where ends me
    {
        .createOptionsSheet().doModal(.optionsButton, autoDestroy: true)
    }

    mtd createOptionsSheet()->*OptionSheet.View
        where ends any IconButton
        where ends any SurfaceWnd
        where ends me
    {
        let sheet = OptionSheet.View.create(.optionsButton, func|view = me|(page) { view.describeOptions(page) }, owner: me)
        sheet.hookOnEvent = func|view = me, sheet|(_, evt)
        {
            if evt is KeyEvent as key where view.applyLightingShortcut(key) or view.applySwitchShortcut(key)
            {
                sheet.refresh()
                return true
            }

            return false
        }

        return sheet
    }

    // Fills the first page: the light and what the model shows behind links that say their
    // state, the grid, the playback when the scene has
    // clips, the quality, and the way back to the defaults.
    mtd describeOptions(page: *OptionSheet.Page)
    {
        .addPageLink(page, .Light)
        .addPageLink(page, .Inspect)
        .addSwitchRow(page, .Grid)
        .addPageLink(page, .Camera)
        if not .summary.variants.isEmpty()
        {
            .addPageLink(page, .Variant)
        }

        if not .clipNames.isEmpty()
        {
            .addPageLink(page, .Animation)
        }

        .addPageLink(page, .Quality)
        page.addAction(texts().ui_RendererOptions,
                       func|view = me|() { view.sendCommandEvent(Viewer.GeneralOptionsCommand) },
                       closesSheet: true,
                       icon: .theme().icon(.Options, themeRowIconSize(.themeMetrics())))
        let reset = .sendComputeCommandStateEvent(ModelCommands.CleanRender)
        page.addAction(reset.name,
                       func|view = me|() { view.sendCommandEvent(ModelCommands.CleanRender) },
                       disabled: reset.disabled,
                       closesSheet: true,
                       icon: reset.icon)
    }

    // Adds the link to the page `option`, with the summary of its state.
    mtd addPageLink(page: *OptionSheet.Page, option: OptionsPage)
    {
        let wording = pageWording(option)
        page.addLink(wording.label,
                     .pageSummary(option),
                     func|view = me, option|(opened) { view.describePage(opened, option) },
                     icon: .theme().icon(wording.icon, themeRowIconSize(.themeMetrics())))
    }

    // Fills the page `option` of the options sheet.
    mtd describePage(page: *OptionSheet.Page, option: OptionsPage)
    {
        switch option
        {
        case .Light:     .describeLightOptions(page)
        case .Inspect:   .describeInspectOptions(page)
        case .Camera:    .describeCameraOptions(page)
        case .Variant:   .describeVariantOptions(page)
        case .Animation: .describeAnimationOptions(page)
        case .Quality:   .describeQualityOptions(page)
        }
    }

    // Returns the state of the page `option`, written after its link on the first page.
    mtd pageSummary(option: OptionsPage)->String
    {
        let strings = texts()
        switch option
        {
        case .Light:
            let sky = not .settings.environmentBackground ? strings.ui_Off :
                      .settings.solarSky ? strings.ui_ProceduralSky : .skyName()
            return Format.toString("% · %", lightingLabel(.lightingMode()), sky)

        case .Inspect:
            let view = .renderView()
            if view != .None
            {
                return String.from(renderViewLabel(view))
            }

            var count: u32
            var last:  ViewSwitch
            for each in InspectionSwitches where .settings.isOn(each)
            {
                count += 1
                last  = each
            }

            switch count
            {
            case 0:  return String.from(strings.ui_Shaded)
            case 1:  return String.from(switchWording(last).label)
            default: return Format.toString(strings.ui_SwitchesOn, count)
            }

        case .Animation:
            return .clipLabel(.player.clip)

        case .Camera:
            return .cameraLabel(.selectedCamera)

        case .Variant:
            return .variantLabel(.selectedVariant())

        case .Quality:
            return String.from(qualityLabel(.prism.quality))
        }
    }

    mtd canShowRenderView(view: Prism.ScreenSpaceDebugView)->bool
    {
        return view == .None or (.view and .view.supportsScreenSpaceLighting())
    }

    mtd renderView()->Prism.ScreenSpaceDebugView
    {
        let view = .settings.displayView
        return not .showsNeutralLighting() and .canShowRenderView(view) ? view : .None
    }

    mtd showsNeutralLighting()->bool
    {
        return .settings.mode == .Neutral and .settings.displayView == .None
    }

    // Adds what the model shows, the shaded model or one property of its surfaces, then the
    // drawings that check its geometry.
    mtd describeInspectOptions(page: *OptionSheet.Page)
    {
        let selected = .renderView()
        for view in InspectionViews
        {
            let available = .canShowRenderView(view)
            let id        = view == .None ? "prism.view.lighting.natural" : renderViewId(view)
            page.addChoice(view == .None ? texts().ui_Shaded : renderViewLabel(view),
                           selected == view,
                           func|owner = me, id, view|()
                           {
                               owner.sendCommandEvent(view == .None and owner.showsNeutralLighting() ? "prism.view.lighting.neutral" : id)
                           },
                           detail: available ? null : texts().ui_GraphicsUnavailable,
                           disabled: not available)
        }

        for each in InspectionSwitches
        {
            .addSwitchRow(page, each)
        }
    }

    // Returns what the model shows. Another buffer of the renderer shows as the lit model.
    mtd showMode()->Prism.RenderMode => renderMode(ref .settings, .renderView())

    mtd isShown(mode: Prism.RenderMode)->bool => .showMode() == mode and (mode != .Lit or .renderView() == .None)

    // Shows one picture of the model from the next frame on, at the same quality level. The
    // other diagnostics of the renderer go with the choice, since the model shows one picture at a time.
    // Each view has its own mode.
    mtd setRenderMode(mode: Prism.RenderMode) fail
    {
        if mode == .AmbientOcclusion and not .canShowRenderView(.AmbientOcclusion)
        {
            fail Swag.SystemError{"The current graphics device does not offer that picture"}
        }

        .settings.renderDebugView = .None
        .settings.displayView     = mode == .AmbientOcclusion ? .AmbientOcclusion : .None
        .settings.mode            = mode == .AmbientOcclusion ? .Lit : mode
        .showInspection()
        .gridChanged()
    }

    // Offers what the model shows, then how well it is drawn: two choices, each with its own check. Their
    // entries are the Prism render-mode command and the Prism render settings command, as the lens
    // and automation run them.
    mtd showRenderModeMenu()
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        let menu = MenuCtrl.createPopup(me, owner: me)
        for choice in RenderModes
        {
            let unavailable = choice.mode == .AmbientOcclusion and not .canShowRenderView(.AmbientOcclusion)
            let argument    = Format.toString("mode: %", choice.name)
            menu.addItem(renderModeLabel(choice.mode), ModelCommands.RenderMode, disabled: unavailable, checked: .isShown(choice.mode)).setArguments([argument.toString()])
        }

        menu.addSeparator()
        for choice in QualityChoices
        {
            let label    = Format.toString(texts().ui_QualityLevel, qualityLabel(choice.quality))
            let argument = Format.toString("quality: %", choice.quality)
            menu.addItem(label.toString(), "prism.view.render.set", checked: choice.quality == .prism.quality).setArguments([argument.toString()])
        }

        discard menu.doModal(.modeButton, autoDestroy: true)
    }

    mtd setRenderView(view: Prism.ScreenSpaceDebugView, neutral = false)
    {
        let mode: Prism.RenderMode = neutral ? .Neutral : .Lit
        let shown = .renderView() == view and .settings.mode == mode
        if not .canShowRenderView(view) or shown
        {
            return
        }

        .settings.displayView = view
        .settings.mode        = mode
        .gridChanged()
    }

    mtd applyLightingShortcut(evt: *const KeyEvent)->bool
    {
        if evt.kind != .Pressed or (evt.modifiers != .None and evt.modifiers != .Shift)
        {
            return false
        }

        // The digits on layouts such as AZERTY are typed with Shift. The keypad also has its own keys.
        for choice in RenderViews where choice.key != .None
        {
            let digit  = evt.key == choice.key
            let numpad = evt.modifiers == .None and evt.key == renderViewNumpadKey(choice.key)
            if digit or numpad
            {
                let fallback = Input.formatKeyShortcut(.None, choice.key)
                if .keyShortcutName(choice.id, fallback) == fallback
                {
                    .sendCommandEvent(choice.id)
                    return true
                }
            }
        }

        return false
    }

    // Adds the quality presets of the model viewport.
    mtd describeQualityOptions(page: *OptionSheet.Page)
    {
        for quality in RenderQualities
        {
            page.addChoice(qualityLabel(quality),
                           quality == .prism.quality,
                           func|view = me, quality|() { view.sendCommand!{ModelTuningOptions}(ModelTuning, {quality: quality}) })
        }
    }

    mtd setRenderDebugView(mode: Prism.ProbeDebugView)
    {
        .settings.renderDebugView = mode
        .gridChanged()
    }

    // Chooses a Prism render-quality preset and draws the scene again.
    mtd setQuality(quality: Prism.RenderQuality)
    {
        .prism.select(quality)
        .gridChanged()
    }

    // Shows the renderer diagnostic `diagnostic`, or the shaded model for `normal`.
    mtd showDiagnostic(diagnostic: RendererDiagnostic) fail
    {
        if not .canShowRenderView(diagnostic.screen)
        {
            fail Swag.SystemError{"The current graphics device does not offer that diagnostic"}
        }

        .setRenderView(diagnostic.screen)
        .setRenderDebugView(diagnostic.probe)
        .cameraRevision += 1
    }

    // Returns the diagnostic shown, or the `normal` one.
    mtd diagnostic()->*const RendererDiagnostic
    {
        let screen = .renderView()
        for ref entry in Diagnostics where entry.screen == screen and
                                           entry.probe == .settings.renderDebugView
        {
            return entry
        }

        return ref Diagnostics[0]
    }

    mtd lightingMode()->LightingMode
    {
        return .showsNeutralLighting() ? .Neutral : .Normal
    }

    // Lists the lighting choices followed by the controls for the selected mode.
    mtd describeLightOptions(page: *OptionSheet.Page)
    {
        let strings  = texts()
        let stops    = .settings.exposureStops
        let rotation = .settings.environmentRotation
        let minute   = .settings.solarMinute
        let mode     = .lightingMode()
        page.addChoice(lightingLabel(.Normal), mode == .Normal, func|view = me|() { view.sendCommandEvent("prism.view.lighting.natural") })
        page.addChoice(lightingLabel(.Neutral), mode == .Neutral, func|view = me|() { view.sendCommandEvent("prism.view.lighting.neutral") })
        page.addHeading(strings.ui_Sky)
        page.addChoice(strings.ui_Off,
                       not .settings.environmentBackground,
                       func|view = me|() { view.sendCommandEvent(ModelCommands.DisableSky) })
        page.addChoice(strings.ui_ProceduralSky,
                       .settings.environmentBackground and .settings.solarSky,
                       func|view = me|() { view.sendCommandEvent("prism.view.environment.solarSky.enable") })
        page.addChoice(strings.ui_TextureSky,
                       .settings.environmentBackground and not .settings.solarSky,
                       func|view = me|() { view.sendCommandEvent(ModelCommands.TextureSky) })

        if .settings.environmentBackground and .settings.solarSky
        {
            page.addStepper(strings.ui_SolarTime,
                            solarTimeText(minute),
                            func|view = me|(step) { view.sendCommandEvent(step < 0 ? "prism.view.environment.solarTime.earlier" : "prism.view.environment.solarTime.later") },
                            minute > SolarTimeStart,
                            minute < SolarTimeEnd)
        }
        else if .settings.environmentBackground
        {
            page.addLink(strings.ui_Panorama,
                         .skyName(),
                         func|view = me|(opened) { view.describeSkyOptions(opened) },
                         icon: .theme().icon(.FileImage, themeRowIconSize(.themeMetrics())))
            page.addStepper(strings.ui_EnvironmentRotation,
                            Format.toString(strings.ui_Degrees, rotation),
                            func|view = me|(step) { view.sendCommandEvent(step < 0 ? "prism.view.environment.rotateRight" : "prism.view.environment.rotateLeft") })
        }

        if mode == .Normal
        {
            page.addStepper(strings.ui_Exposure,
                            exposureText(stops),
                            func|view = me|(step) { view.sendCommandEvent(step < 0 ? "prism.view.exposure.decrease" : "prism.view.exposure.increase") },
                            stops > -ExposureMax,
                            stops < ExposureMax)
        }
    }

    // Adds the toggle of `option` to the options.
    mtd addSwitchRow(page: *OptionSheet.Page, option: ViewSwitch)
    {
        let id    = switchWording(option).bindId
        let state = .sendComputeCommandStateEvent(id)
        page.addToggle(state.name,
                       state.checked,
                       func|view = me, id|(_) { view.sendCommandEvent(id) },
                       disabled: state.disabled,
                       icon: state.icon,
                       shortcut: state.shortcut)
    }

    // Hands the view what the whole frame draws over the scene.
    mtd applyOverlays()
    {
        var overlays: Array!{Prism.IRenderOverlay}
        overlays.add(unwrap .debug)
        overlays.add(unwrap .grid)
        let view = unwrap .view
        view.setOverlays(overlays.toSlice())
    }

    // Splits the frame between the cameras of the arrangement.
    mtd applyArrangement()
    {
        let view = unwrap .view
        view.setRenderedViews(arrangementViews(.arrangement))
    }

    mtd setArrangement(arrangement: ViewArrangement)
    {
        if arrangement == .arrangement
        {
            return
        }

        .arrangement = arrangement
        if .view
        {
            .applyArrangement()
        }

        .gridChanged()
    }

    // Turns `option` on or off, and draws the scene again.
    mtd setSwitch(option: ViewSwitch, on: bool)
    {
        .settings.setOn(option, on)
        .showInspection()
        .gridChanged()
    }

    // Brightens or darkens the frames by `step` half stops.
    mtd stepExposure(step: s32)
    {
        let stops = .settings.exposureStops + cast(f32, step) * ExposureStep
        .settings.exposureStops = Math.clamp(stops, -ExposureMax, ExposureMax)
        .gridChanged()
    }

    // Turns the environment by `step` increments, wrapping within half a turn either way.
    mtd stepEnvironmentRotation(step: s32)
    {
        var degrees = .settings.environmentRotation + cast(f32, step) * RotationStep
        if degrees > 180
        {
            degrees -= 360
        }
        else if degrees <= -180
        {
            degrees += 360
        }

        .settings.environmentRotation = degrees
        .gridChanged()
    }

    mtd setSolarTime(minute: s32)
    {
        let time = Math.clamp(minute, SolarTimeStart, SolarTimeEnd)
        if .settings.environmentBackground and .settings.solarSky and .settings.solarMinute == time
        {
            return
        }

        .settings.environmentBackground = true
        .settings.solarSky    = true
        .settings.solarMinute = time
        .gridChanged()
    }

    mtd setTextureSky()
    {
        if .settings.environmentBackground and not .settings.solarSky
        {
            return
        }

        .settings.environmentBackground = true
        .settings.solarSky = false
        .gridChanged()
    }

    mtd disableSky()
    {
        .setSwitch(.EnvironmentBackground, false)
    }

    // Selects normal lighting without changing the chosen sky.
    mtd useNormalLighting()
    {
        .setRenderView(.None)
    }

    mtd stepSolarTime(step: s32)
    {
        let minute = .settings.solarMinute
        .setSolarTime(.settings.solarSky ? minute + step * SolarTimeStep : minute)
    }

    // Gives the lens every option, in the order of the options sheet: a switch reads as the
    // command that flips it, a stepper as one command each way. The diagnostics of the renderer
    // appear once something is typed.
    mtd describeLens(entries: *Viewer.LensEntries)
        where entries keeps me
        where entries.invoke keeps me
        where entries.resolved.target keeps me
        where ends any Lens.Results.sections
        where ends any Lens.Section.entries
    {
        .describeTuningCommands(entries)
        if .view
        {
            entries.addCommand(ModelCommands.ToggleProfile, me)
            entries.addCommand(ModelCommands.OpenProfileTimeline, me)
            entries.addCommand(ModelCommands.RevealProfileTimeline, me)
            entries.addCommand(ModelCommands.OpenProfileReport, me)
        }

        let strings = texts()
        let stops   = .settings.exposureStops
        for id in [ModelCommands.Options, ModelCommands.CleanRender, ModelCommands.Recenter, ModelCommands.FrameTimings]
        {
            entries.addCommand(id, me)
        }

        for preset in StandardViews
        {
            let title = Format.toString("% · %", strings.ui_Camera, standardViewLabel(preset))
            entries.addInvocation(ModelCommands.SetPreset, [Format.toString("view: %", preset).toString()], title, .FitView, disabled: .paintedFrames == 0)
        }

        let orthographic = .camera.isOrthographic()
        entries.addInvocation(ModelCommands.SetProjection,
                              [orthographic ? "orthographic: false" : "orthographic: true"],
                              Format.toString("% · %", strings.ui_Camera, orthographic ? strings.ui_Perspective : strings.ui_Orthographic),
                              .FitView,
                              disabled: .paintedFrames == 0)

        if not .summary.cameras.items.isEmpty()
        {
            for index in .summary.cameras.items.count + 1
            {
                let id    = cast(u32, index)
                let title = Format.toString("% · %", strings.ui_Camera, .cameraLabel(id))
                entries.addOptionInvocation(ModelCommands.SelectCamera,
                                            "camera",
                                            Format.toString("%", id),
                                            title,
                                            .FitView,
                                            checked: .selectedCamera == id,
                                            disabled: .paintedFrames == 0)
            }
        }

        if not .summary.variants.isEmpty()
        {
            for index in .summary.variants.count + 1
            {
                let id = cast(u32, index)
                entries.addOptionInvocation(ModelCommands.SelectVariant,
                                            "variant",
                                            Format.toString("%", id),
                                            Format.toString("% · %", strings.ui_Variant, .variantLabel(id)),
                                            .Picker,
                                            checked: .selectedVariant() == id,
                                            disabled: .paintedFrames == 0)
            }
        }

        if .player.clip != Prism.NoAnimation
        {
            entries.addCommand(ModelCommands.ReplayAnimation, me)
        }

        for choice in ViewArrangements
        {
            entries.addOptionInvocation(ModelCommands.ViewLayout,
                                        "layout",
                                        String.from(choice.name),
                                        arrangementLabel(choice.arrangement),
                                        .FitView,
                                        checked: .arrangement == choice.arrangement,
                                        disabled: .paintedFrames == 0)
        }

        if entries.collectingCommands
        {
            for id in ModelCommands.Parameterized
            {
                entries.addCommand(id, me)
            }
        }

        let selected = .renderView()
        for choice in RenderViews
        {
            let view    = choice.view
            let neutral = choice.neutral
            if let entry = entries.add(renderViewLabel(view, neutral),
                                       .Options,
                                       func|owner = me, view, neutral|() { owner.setRenderView(view, neutral) },
                                       checked: selected == view and .showsNeutralLighting() == neutral,
                                       disabled: not .canShowRenderView(view),
                                       defaultKey: {key: choice.key},
                                       bindId: choice.id)
            {
                entry.alternateDefaultKey = {key: renderViewNumpadKey(choice.key)}
            }
        }

        let minute   = .settings.solarMinute
        let lighting = .lightingMode()
        let skyOn    = .settings.environmentBackground
        let solarSky = .settings.solarSky
        if not skyOn or not solarSky
        {
            entries.add(strings.cmd_EnableSolarSky, .Appearance, func|view = me|() { view.setSolarTime(view.settings.solarMinute) }, bindId: "prism.view.environment.solarSky.enable")
        }

        if not skyOn or solarSky
        {
            entries.add(strings.cmd_EnableTextureSky, .Appearance, func|view = me|() { view.setTextureSky() }, bindId: ModelCommands.TextureSky)
        }

        if skyOn
        {
            entries.add(strings.cmd_DisableSky, .Appearance, func|view = me|() { view.disableSky() }, bindId: ModelCommands.DisableSky)
        }

        entries.addCommand(ModelCommands.LoadSky, me)
        entries.addCommand(ModelCommands.ResetSky, me)
        if skyOn and not solarSky
        {
            entries.add(strings.cmd_TurnEnvironmentLeft, .Undo, func|view = me|() { view.stepEnvironmentRotation(1) }, bindId: "prism.view.environment.rotateLeft")
            entries.add(strings.cmd_TurnEnvironmentRight, .Redo, func|view = me|() { view.stepEnvironmentRotation(-1) }, bindId: "prism.view.environment.rotateRight")
        }
        else if skyOn and solarSky
        {
            entries.add(strings.cmd_EarlierSolarTime, .Minus, func|view = me|() { view.stepSolarTime(-1) }, disabled: minute <= SolarTimeStart, bindId: "prism.view.environment.solarTime.earlier")
            entries.add(strings.cmd_LaterSolarTime, .Plus, func|view = me|() { view.stepSolarTime(1) }, disabled: minute >= SolarTimeEnd, bindId: "prism.view.environment.solarTime.later")
        }

        if lighting != .Neutral
        {
            entries.add(strings.cmd_IncreaseExposure, .Plus, func|view = me|() { view.stepExposure(1) }, disabled: stops >= ExposureMax, bindId: "prism.view.exposure.increase")
            entries.add(strings.cmd_DecreaseExposure, .Minus, func|view = me|() { view.stepExposure(-1) }, disabled: stops <= -ExposureMax, bindId: "prism.view.exposure.decrease")
        }

        for option in DisplaySwitches
        {
            entries.addCommand(switchWording(option).bindId, me)
        }
    }
}

impl IWnd for ModelView
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = (Utf8.startsWith(evt.id, "scope.model.") or Utf8.startsWith(evt.id, "prism.view.")) and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        if .texture.isValid()
        {
            .app().renderer.removeTexture(ref .texture)
        }

        .clearBorrowedTexture()
        if let view = .view
        {
            Prism.View.close(view)
            .view = null
        }

        .closing.wait()
        .inspectionLoad.task.cancel()
        .inspectionLoad.task.wait()

        // The view released the debug drawings on its thread when it closed.
        if let debug = .debug
        {
            Memory.delete(debug)
            .debug = null
        }

        if let grid = .grid
        {
            Memory.delete(grid)
            .grid = null
        }
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .closing.claim(evt) or .failure.kind != .None
        {
            .reportFailure()
            return
        }

        if .skyLoad.claim(evt)
        {
            .finishSkyLoad()
            return
        }

        if .inspectionLoad.claim(evt)
        {
            .finishInspection()
            return
        }

        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        .firstModel.close()
        var model: LoadedModel
        .failure = .load.finishDiagnostic(ref model)
        if .failure.kind != .None
        {
            .reportFailure()
            return
        }

        .showScene(#move model)
        .services.showDetails(me, .identity())
        .services.loadingChanged(me)
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .stale = true
        .invalidate()
    }

    mtd impl onFrameEvent(_: *FrameEvent)
    {
        .pollProfile()
        .showFirstScene()
        if .view and
           (.isVisible() or .isLoading()) and
           .surface and
           not .surface.isMinimized and
           (not .surface.isHidden or not .app().usesNativeWindows())
        {
            .tickNavigation()
            .tickFrame()
        }
        else
        {
            .stopNavigation()
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        if .stale
        {
            .requestFrame()
        }

        let texture = .borrowedView ? .borrowedTexture : .texture
        if texture.isValid()
        {
            // Until the frame of a new size arrives, the previous one is stretched over the window.
            evt.paintContext.painter.drawTexture(.clientRect(), texture)
            if .displayedFrame != .collectedFrame and .view
            {
                .view.setPresentedFrame(.collectedFrame)
                if not .paintedFrames
                {
                    .view.recordOpening(.Presented, Time.monotonicTicks())
                }
            }

            .displayedCamera = .collectedCamera
            .displayedFrame  = .collectedFrame
            .displayedSize   = {.frameWidth, .frameHeight}
            .paintedFrames   = .framesShown
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = .applyLightingShortcut(evt) or .applySwitchShortcut(evt)
        if evt.accepted
        {
            return
        }

        if evt.kind == .Pressed and
           not .awaitsScene() and
           (evt.modifiers == .None or evt.modifiers == .Shift)
        {
            switch evt.key
            {
            case .W, .Z, .A, .Q, .S, .D, .Left, .Right, .Up, .Down, .Space, .PageUp, .C, .PageDown:
                .setFocus()
                evt.accepted = true
                return

            default:
                break
            }
        }
    }

    mtd impl onFocusEvent(evt: *FocusEvent)
    {
        if evt.kind == .Lost
        {
            .stopNavigation()
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if .awaitsScene()
        {
            evt.accepted = false
            return
        }

        let position = .surfaceToLocal(evt.surfacePos)

        // A close mark or a link of the HUD takes the click from the camera.
        if evt.kind == .Pressed and .gesture == .None and evt.button == .Left and .clickHud(position)
        {
            return
        }

        switch evt.kind
        {
        case .Pressed where .gesture == .None and (evt.button == .Left or evt.button == .Middle or evt.button == .Right):
            .leaveHud()
            .setFocus()
            .captureMouse()
            .dragOrigin  = position
            .flyVelocity = {}
            if evt.button == .Middle
            {
                .gesture = .Pan
                .queueNavigationPick(.Pan, position)
            }
            else if evt.button == .Right
            {
                .gesture = .Look
            }
            else
            {
                .gesture = .Orbit
                if not evt.modifiers.has(.Shift)
                {
                    .queueNavigationPick(.Orbit, position)
                }
            }

        case .Released where .gesture != .None and evt.button == (.gesture == .Pan ? .Middle : (.gesture == .Look ? .Right : .Left)):
            .releaseMouse()
            .gesture = .None

        case .Move where .gesture != .None:
            let delta = position - .dragOrigin
            if delta.x == 0 and delta.y == 0
            {
                return
            }

            .dragOrigin = position
            if .pointerNavigation.isEmpty()
            {
                .turnCamera(.gesture, delta)
            }
            else
            {
                .pointerNavigation.add(PointerNavigation{action: .Drag, gesture: .gesture, drag: delta})
            }

        case .Wheel where evt.delta.y != 0:
            .queueNavigationPick(.Zoom, position, evt.delta.y)

        case .Move:
            .pointHud(position)
            evt.accepted = false

        case .Leave:
            .leaveHud()
            evt.accepted = false

        default:
            evt.accepted = false
        }
    }
}

// Playback of the clips of the scene: the first one plays in a loop as soon as the scene shows,
// and the options sheet pauses it or picks another clip.
impl ModelView
{
    mtd cameraLabel(index: u32)->String
    {
        if index == 0
        {
            return String.from(texts().ui_FreeCamera)
        }

        let camera = ref .summary.cameras.items[index - 1]
        return camera.name.isEmpty() ? Format.toString(texts().ui_CameraNumber, index) : camera.name
    }

    // Lists the cameras of the file, then the standard views and the projection.
    mtd describeCameraOptions(page: *OptionSheet.Page)
    {
        if not .summary.cameras.items.isEmpty()
        {
            for index in .summary.cameras.items.count + 1
            {
                let id = cast(u32, index)
                page.addChoice(.cameraLabel(id), id == .selectedCamera, func|view = me, id|() { view.sendCommand!{SceneCameraRequest}(ModelCommands.SelectCamera, {camera: id}) })
            }
        }

        let disabled = .paintedFrames == 0
        page.addHeading(texts().ui_Views)
        for preset in StandardViews
        {
            page.addAction(standardViewLabel(preset),
                           func|view = me, preset|() { view.sendCommand!{Prism.PresetArguments}(ModelCommands.SetPreset, {view: preset}) },
                           disabled: disabled,
                           accented: false)
        }

        page.addToggle(texts().ui_Orthographic,
                       .camera.isOrthographic(),
                       func|view = me|(on) { view.sendCommand!{Prism.ProjectionArguments}(ModelCommands.SetProjection, {orthographic: on}) },
                       disabled: disabled)
    }

    // Returns the one-based material variant the view shows, or zero for the scene's own materials.
    mtd selectedVariant()->u32
    {
        if not .view
        {
            return 0
        }

        let shown = .view.currentVariant()
        return shown == Prism.NoVariant ? 0_u32 : shown + 1
    }

    mtd variantLabel(index: u32)->String
    {
        if index == 0
        {
            return String.from(texts().ui_OwnMaterials)
        }

        let name = ref .summary.variants[index - 1]
        return name.isEmpty() ? Format.toString(texts().ui_VariantNumber, index) : name
    }

    mtd describeVariantOptions(page: *OptionSheet.Page)
    {
        for index in .summary.variants.count + 1
        {
            let id = cast(u32, index)
            page.addChoice(.variantLabel(id), id == .selectedVariant(), func|view = me, id|() { view.sendCommand!{Prism.VariantArguments}(ModelCommands.SelectVariant, {variant: id}) })
        }
    }

    mtd selectCamera(index: u32)
        where ends .cameraPose.players
        where ends any Prism.View
    {
        .stopNavigation()
        .selectedCamera = index
        if index == 0
        {
            return
        }

        let clips = .summary.cameras.items[index - 1].clips.toSlice()
        if clips.count == 0
        {
            .sampleSceneCamera()
            .invalidate()
            return
        }

        let clip = Slice.contains(clips, .player.clip) ? .player.clip : clips[0]
        .player = {clip: clip, looping: false}
        .applyAnimation()
    }

    private mtd sampleSceneCamera()
    {
        if .selectedCamera == 0
        {
            return
        }

        .cameraPose.players.clear()
        if .player.isActive()
        {
            .cameraPose.players.add(.player)
        }

        .cameraPose.evaluateNodes()
        .camera         = .summary.cameras.frame(.selectedCamera - 1, ref .cameraPose)
        .orbitPivot     = .camera.target
        .cameraRevision += 1
        .stale          = true
    }

    // Remembers the prepared clips and starts playing the first one, if any.
    mtd prepareAnimation()
    {
        .clipNames.clear()
        .clipDurations.clear()
        for clip in .summary.clips
        {
            .clipNames.add(clip.name)
            .clipDurations.add(clip.duration)
        }

        .resetAnimation()
    }

    mtd resetAnimation()
        where ends .cameraPose.players
        where ends any Prism.View
    {
        .player = {}
        if not .clipNames.isEmpty()
        {
            .player.clip = 0
        }

        .applyAnimation()
    }

    // Takes over the players an animation command asks for: this viewer plays one clip at a time.
    mtd adoptCommandPlayers(players: [..] const Prism.AnimationPlayer) fail
        where ends .cameraPose.players
        where ends any Prism.View
    {
        if players.count > 1
        {
            fail Errors.BadParameterError{"This viewer plays one animation at a time"}
        }

        if players.count == 0
        {
            .player = {}
        }
        else
        {
            .player = players[0]
        }

        .applyAnimation()
    }

    // Reports whether a clip plays: each frame asked for then moves it.
    mtd isAnimationPlaying()->bool => .player.clip != Prism.NoAnimation and not .player.paused

    // Hands the player to the render thread, and keeps a clock running while it plays.
    mtd applyAnimation()
        where ends .cameraPose.players
        where ends any Prism.View
    {
        .cameraCadence = {}
        .sampleSceneCamera()
        .stale = true
        .invalidate()
        if .player.clip == Prism.NoAnimation
        {
            .view!.setAnimation([])
            .animationClock.stop()
            return
        }

        let players: [1] Prism.AnimationPlayer = [.player]
        .view!.setAnimation(players)
        if .player.paused
        {
            .animationClock.stop()
            return
        }

        .animationClock.restart()
    }

    // Moves the clip by the time elapsed since the last frame asked for, for the next one.
    mtd advanceAnimation()
        where ends .cameraPose.players
        where ends any Prism.View
    {
        let elapsed = cast(f32, .animationClock.elapsedMicroseconds()) / 1000000
        .animationClock.restart()
        let duration   = .clipDurations[.player.clip]
        let cameraClip = .selectedCamera != 0 and Slice.contains(.summary.cameras.items[.selectedCamera - 1].clips.toSlice(), .player.clip)
        let step       = cameraClip ? .cameraCadence.advance(elapsed) : elapsed
        .player.advance(step, duration)
        if .selectedCamera != 0 and
           not .player.looping and
           ((.player.speed > 0 and .player.time >= duration) or (.player.speed < 0 and .player.time <= 0))
        {
            .player.paused = true
            .animationClock.stop()
        }

        let players: [1] Prism.AnimationPlayer = [.player]
        .view!.setAnimation(players)
        if cameraClip
        {
            .sampleSceneCamera()
        }
    }

    // Plays or pauses the clip.
    mtd setAnimationPlaying(on: bool)
        where ends .cameraPose.players
        where ends any Prism.View
    {
        .player.paused = not on
        .applyAnimation()
    }

    // Plays clip `clip` from its start.
    mtd selectClip(clip: u32)
        where ends .cameraPose.players
        where ends any Prism.View
    {
        let cameraClip = .selectedCamera != 0 and Slice.contains(.summary.cameras.items[.selectedCamera - 1].clips.toSlice(), clip)
        .player = {clip: clip, looping: not cameraClip}
        .applyAnimation()
    }

    mtd replayAnimation()
        where ends .cameraPose.players
        where ends any Prism.View
    {
        .player.time   = .player.speed < 0 ? .clipDurations[.player.clip] : 0
        .player.paused = false
        .applyAnimation()
    }

    // Adds the playback rows to the options sheet when the scene has clips.
    mtd describeAnimationOptions(page: *OptionSheet.Page)
    {
        if .clipNames.isEmpty()
        {
            return
        }

        let strings = texts()
        let theme   = .theme()
        let size    = themeRowIconSize(.themeMetrics())
        page.addToggle(strings.ui_Play,
                       not .player.paused,
                       func|view = me|(on) { view.sendCommand!{ModelTuningOptions}(ModelTuning, {playing: on}) },
                       icon: theme.icon(.Play, size))
        if .clipNames.count <= 3
        {
            page.addHeading(strings.ui_Clip)
            .describeClips(page)
        }
        else
        {
            page.addLink(strings.ui_Clip, .clipLabel(.player.clip), func|view = me|(clips) { view.describeClips(clips) }, icon: theme.icon(.Rows, size))
        }

        if .player.clip != Prism.NoAnimation
        {
            page.addAction(strings.cmd_ReplayAnimation, func|view = me|() { view.sendCommandEvent(ModelCommands.ReplayAnimation) }, closesSheet: true, icon: theme.icon(.RepeatOne, size))
        }
    }

    // Lists the clips of the scene, the one playing checked.
    mtd describeClips(page: *OptionSheet.Page)
    {
        for index in .clipNames.count
        {
            let clip = cast(u32, index)
            page.addChoice(.clipLabel(clip), clip == .player.clip, func|view = me, clip|() { view.sendCommand!{ModelTuningOptions}(ModelTuning, {clip: clip + 1}) })
        }
    }

    // Returns the name of clip `clip`, or a numbered name when the file gives none.
    mtd clipLabel(clip: u32)->String
    {
        if clip >= .clipNames.count
        {
            return ""
        }

        if .clipNames[clip].isEmpty()
        {
            return Format.toString(texts().ui_ClipNumber, clip + 1)
        }

        return .clipNames[clip]
    }
}

// Keep the horizon in the upper third of the 45-degree view when the model has no camera.
func defaultCamera()->Prism.OrbitCamera => {yaw: Angle.fromDegrees(30), pitch: Angle.fromDegrees(8)}

// Writes the inspection drawings of `request` from its file.
private func loadInspection(request: *InspectionRequest)->DebugViews fail
{
    let model = try importModel(request.fileName)
    var result: DebugViews
    result.attach(request.views.overlay)
    if not Swag.isCancelled()
    {
        result.build(ref model.scene, request.radius, request.settings)
    }

    return #move result
}

// Imports a scene and prepares its view summary on the worker.
//
// `first` receives the first scene of a map that is long to import.
private func loadModel(fileName: string, importing: *Unreal.ImportProgress, first: *FirstModel)->LoadedModel fail
{
    var result = try importModel(fileName, importing, func|first|(opened)
    {
        let model = Memory.new!{LoadedModel}()
        model.adopt(opened)
        model.summarize()
        first.publish(model)
    })
    result.summarize()
    return #move result
}

private func importModel(fileName: string, importing: maybe *Unreal.ImportProgress = null, first: maybe Unreal.FirstScene = null)->LoadedModel fail
{
    // Keep the vertex inspection overlays immediately available on small models.
    const InlineSceneBytes = 32 * 1024 * 1024_u64
    let large   = (try File.info(fileName)).size > InlineSceneBytes
    let options = Prism.ImportOptions{deferMeshBuffers: large, deferImageFiles: large, deferExternalAboveBytes: InlineSceneBytes}
    var result: LoadedModel
    if Unreal.EditorPackages.matches(fileName)
    {
        var unreal = try Unreal.load(fileName, importing, first)
        result.adopt(ref unreal)
    }
    else
    {
        result.scene = try Prism.Scene.load(fileName, options)
    }

    return #move result
}

func createViewer(host: Viewer.Host)
{
    catch
    {
        let view = try ModelView.create(host)
        host.attachView(view)
        host.setLensSource(func|view|(entries) { view.describeLens(entries) })
        host.setCommandSource(func|view|(catalog, label) fail { try view.registerViewCommands(catalog, label) })
        let loading: Viewer.IsLoading = func|view|()->bool => view.isLoading()
        host.setLifecycle({isLoading: loading,
                           needsLoadingOverlay: func|view|()->bool => view.needsLoadingOverlay(),
                           readLoadingProgress: func|view|()->Viewer.LoadingProgress => view.readLoadingProgress(),
                           retire: func|view|()->bool => view.retire()})
    } as e
    {
        host.reject(Viewer.failureText(e))
    }
}

const ModelTuning = "prism.view.configure"

struct ModelTuningOptions
{
    #[CommandLine.ArgParams(help: "Quality of the picture.")]
    quality: Prism.RenderQuality

    #[CommandLine.ArgParams(help: "Diagnostic picture to show.")]
    diagnostic: String

    #[CommandLine.ArgParams(help: "Play the animation, or pause it.")]
    playing: bool

    #[CommandLine.ArgParams(help: "Number of the animation clip, from 1.")]
    clip: u32

    #[CommandLine.ArgParams(help: "Setting to return to its original value.")]
    restore: String     // A setting to return to its factory value, as `ModelView.restore` names it.
}

private impl ModelView
{
    mtd tune(arguments: [..] const string)
    {
        var options: ModelTuningOptions
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        if (parsed.isSet(ref options.clip) and (not options.clip or options.clip > .clipNames.count)) or
           (parsed.isSet(ref options.playing) and .clipNames.isEmpty())
        {
            return
        }

        if parsed.isSet(ref options.quality)
        {
            .setQuality(options.quality)
        }

        if parsed.isSet(ref options.diagnostic)
        {
            if let diagnostic = diagnosticNamed(options.diagnostic)
            {
                catch .showDiagnostic(deref diagnostic) {}
            }
        }

        if parsed.isSet(ref options.clip)
        {
            .selectClip(options.clip - 1)
        }

        if parsed.isSet(ref options.playing)
        {
            .setAnimationPlaying(options.playing)
        }

        if parsed.isSet(ref options.restore)
        {
            .restore(options.restore)
        }
    }

    mtd describeTuningCommands(entries: *Viewer.LensEntries)
    {
        let local = texts()
        entries.addArgumentCommand(ModelTuning, appStrings().cmd_Options, .Options, func|view = me|(args) { view.tune(args) }, list: false, argumentHelp: "Use quality, diagnostic, playing: true or false, clip: with a one-based clip number, or restore: with the name of a setting to bring back to its factory value.", argumentType: ModelTuningOptions)
        if entries.query.isEmpty() and entries.prefix == .None
        {
            return
        }

        for quality in RenderQualities
        {
            let title  = Format.toString("% · %", local.ui_RenderQuality, qualityLabel(quality))
            let option = Viewer.enumOption("quality", quality)
            entries.addInvocation(ModelTuning, [option.toString()], title, .Options, checked: .prism.quality == quality)
        }

        // A view of a renderer buffer that is not an inspection view, offered to whoever
        // searches for it, as `prism.view.render.diagnostic.set` offers it to automation.
        let shown = .diagnostic()
        for ref entry in Diagnostics where entry.screen == .None or not Slice.contains(InspectionViews, entry.screen)
        {
            let title = Format.toString("% · %", local.ui_Diagnostic, diagnosticLabel(deref entry))
            entries.addInvocation(ModelTuning,
                                  [Format.toString("diagnostic: %", entry.name).toString()],
                                  title,
                                  .Information,
                                  checked: shown.name == entry.name,
                                  disabled: not .canShowRenderView(entry.screen))
        }

        if not .clipNames.isEmpty()
        {
            let play = .player.paused
            entries.addInvocation(ModelTuning, [play ? "playing: true" : "playing: false"], play ? appStrings().cmd_Play : appStrings().cmd_Pause, play ? .Play : .Pause)
            for index in .clipNames.count
            {
                let title = Format.toString("% · %", local.ui_Clip, .clipLabel(cast(u32, index)))
                entries.addOptionInvocation(ModelTuning, "clip", Format.toString("%", index + 1), title, .Play, checked: .player.clip == index)
            }
        }
    }
}

impl Commands.IAdoptSettings for ModelView
{
    // Adopts settings a command changed, within the ranges the options sheet keeps, and draws the
    // scene with them.
    mtd impl adoptSettings(changed: any) fail
    {
        if changed is ViewerSettings as next
        {
            var adopted = deref next
            adopted.exposureStops       = Math.clamp(adopted.exposureStops, -ExposureMax, ExposureMax)
            adopted.environmentRotation = Math.clamp(adopted.environmentRotation, -180, 180)
            adopted.solarMinute         = Math.clamp(adopted.solarMinute, SolarTimeStart, SolarTimeEnd)
            .settings = adopted
            .showInspection()
            .gridChanged()
            return
        }

        fail Errors.BadParameterError{"Model settings expected"}
    }
}
