#global internal
#global namespace Viewers.Model

using Core, Core.Math, Gui, Pixel

// Describes the 3D model viewer to the host.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "model"
        .staticName   = "3D model"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Model)
        .create       = ref createViewer
        .options      = ref addViewerOptions
        .thumbnail    = ref loadThumbnail
        .smokeFixture = "glb/scene.glb"
        for format in Prism.Scene.importableFormats()
        {
            result.addSelectors(format.extensions)
        }
    }

    return result
}

// Rendering and display preferences of the 3D model viewer, persisted with the main window.
struct ViewerSettings
{
    #[Properties.Category("Rendering"), Properties.Name("Render Mode")]
    displayView: Prism.ScreenSpaceDebugView = .None
    #[Properties.Hidden]
    neutralLighting: bool
    #[Properties.Category("Performance"), Properties.Name("Render Engine")]
    renderMode: Prism.RenderMode = .Raster
    #[Properties.Category("Light"), Properties.Name("Environment Background"), Properties.Description("Shows the light around the scene instead of the theme color.")]
    environmentBackground: bool
    #[Properties.Category("Light"), Properties.Name("Exposure"), Properties.Description("Stops above or below the scene's own light."), Properties.MinMax(-6, 6)]
    exposureStops: f32
    #[Properties.Category("Light"), Properties.Name("Environment Rotation"), Properties.Description("Degrees, counter-clockwise seen from above."), Properties.MinMax(-180, 180)]
    environmentRotation: f32
    #[Properties.Hidden]
    solarMinute: s32                         // Zero follows the scene's lighting.
    #[Properties.Category("Inspection"), Properties.Name("Debug Display"), Properties.Description("Shows the selected inspection drawings and readings.")]
    debugDisplayVisible: bool = true
    #[Properties.Category("Grid"), Properties.Name("Grid")]
    gridVisible: bool = true
    #[Properties.Category("Grid"), Properties.Name("Grid Cell Size"), Properties.Description("Zero follows the size of the scene.")]
    gridCellSize: f32
    #[Properties.Category("Grid"), Properties.Name("Grid Cells per Major Cell"), Properties.MinMax(2, 100)]
    gridMajorEvery: u32 = 10
    #[Properties.Category("Inspection"), Properties.Name("Bounds"), Properties.Description("Draws the box of each placed mesh and of the whole scene.")]
    boundsVisible: bool
    #[Properties.Category("Inspection"), Properties.Name("Normals"), Properties.Description("Draws a short line along the normal of the vertices.")]
    normalsVisible: bool
    #[Properties.Category("Inspection"), Properties.Name("Wireframe"), Properties.Description("Draws the outline and the creases of each placed mesh.")]
    wireframeVisible: bool
    #[Properties.Category("Display"), Properties.Name("Frame Rate"), Properties.Description("Shows the frame rate and the CPU and GPU times.")]
    frameRateVisible: bool = true
    #[Properties.Category("Inspection"), Properties.Name("Mode Label")]
    modeVisible: bool
    #[Properties.Category("Inspection"), Properties.Name("Debug Log")]
    logVisible: bool
    #[Properties.Category("Performance"), Properties.Name("Render Quality"), Properties.Description("Trades frame rate for anti-aliasing, screen-space effects and shadow detail.")]
    quality: Prism.RenderQuality = .High
    #[Properties.Category("Inspection"), Properties.Name("Render Diagnostics")]
    renderDebugView: Prism.ProbeDebugView
}

// A setting of the model viewer that is on or off: a toggle in the options and a command of the
// lens, worded by what it shows.
enum ViewSwitch: u8
{
    EnvironmentBackground
    Grid
    Bounds
    Normals
    Wireframe
    FrameRate
    Mode
    Log
    DebugDisplay
}

// Switches listed together in the lens, in the same order as in the options.
const DisplaySwitches: [?] ViewSwitch = [.FrameRate, .Grid, .Bounds, .Normals, .Wireframe, .Mode, .Log]

// A page of the options sheet. The first page links to each one with a summary of its state, so
// a new option joins the page it belongs to and the first page keeps its length.
enum OptionsPage: u8
{
    RenderMode
    Light
    Display
    Grid
    Performance
    Debug
    Animation
}

// Pages of the options sheet, in the order the first page links to them.
const OptionsPages: [?] OptionsPage = [.RenderMode, .Light, .Display, .Performance, .Debug, .Animation]

// Returns the page of the options sheet that holds the toggle of `option`.
func pageOf(option: ViewSwitch)->OptionsPage
{
    switch option
    {
    case .EnvironmentBackground:        return .Light
    case .Grid: return .Grid
    case .DebugDisplay, .Bounds, .Normals, .Wireframe, .Mode, .Log: return .Debug
    case .FrameRate: return .Display
    }
}

impl ViewerSettings
{
    // Reports whether `option` is on.
    mtd const isOn(option: ViewSwitch)->bool
    {
        switch option
        {
        case .EnvironmentBackground: return .environmentBackground
        case .Grid:       return .gridVisible
        case .Bounds:     return .boundsVisible
        case .Normals:    return .normalsVisible
        case .Wireframe:  return .wireframeVisible
        case .FrameRate:  return .frameRateVisible
        case .Mode:       return .modeVisible
        case .Log:        return .logVisible
        case .DebugDisplay: return .debugDisplayVisible
        }
    }

    // Reports whether this drawing is visible with the current debug display setting.
    mtd const shows(option: ViewSwitch)->bool
    {
        return (pageOf(option) != .Debug or .debugDisplayVisible) and .isOn(option)
    }

    // Turns `option` on or off.
    mtd setOn(option: ViewSwitch, on: bool)
    {
        switch option
        {
        case .EnvironmentBackground: .environmentBackground = on
        case .Grid:       .gridVisible = on
        case .Bounds:     .boundsVisible = on
        case .Normals:    .normalsVisible = on
        case .Wireframe:  .wireframeVisible = on
        case .FrameRate:  .frameRateVisible = on
        case .Mode:       .modeVisible = on
        case .Log:        .logVisible = on
        case .DebugDisplay: .debugDisplayVisible = on
        }
    }

    // Brings values read from an older or edited profile back within what the options offer.
    mtd sanitize()
    {
        .exposureStops       = Math.clamp(.exposureStops, -ExposureMax, ExposureMax)
        .environmentRotation = Math.clamp(.environmentRotation, -180, 180)
        if .solarMinute != 0
        {
            .solarMinute = Math.clamp(.solarMinute, SolarTimeStart, SolarTimeEnd)
        }
        .gridCellSize        = Math.max(.gridCellSize, 0)
        .gridMajorEvery      = Math.clamp(.gridMajorEvery, 2, 100)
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
    case .EnvironmentBackground: return {strings.ui_EnvironmentBackground, strings.cmd_ShowEnvironmentBackground, strings.cmd_HideEnvironmentBackground, .Appearance, .None, "scope.model.environmentBackground"}
    case .Grid:       return {strings.ui_Grid, strings.cmd_ShowGrid, strings.cmd_HideGrid, .Grid, .G, "scope.model.grid"}
    case .Bounds:     return {strings.ui_Bounds, strings.cmd_ShowBounds, strings.cmd_HideBounds, .FitView, .B, "scope.model.bounds"}
    case .Normals:    return {strings.ui_Normals, strings.cmd_ShowNormals, strings.cmd_HideNormals, .Whitespace, .N, "scope.model.normals"}
    case .Wireframe:  return {strings.ui_Wireframe, strings.cmd_ShowWireframe, strings.cmd_HideWireframe, .Outline, .W, "scope.model.wireframe"}
    case .FrameRate:  return {strings.ui_FrameRate, strings.cmd_ShowFrameRate, strings.cmd_HideFrameRate, .PlaybackSpeed, .F, "scope.model.frameRate"}
    case .Mode:       return {strings.ui_ModeLabel, strings.cmd_ShowModeLabel, strings.cmd_HideModeLabel, .Eye, .None, "scope.model.modeLabel"}
    case .Log:        return {strings.ui_DebugLog, strings.cmd_ShowDebugLog, strings.cmd_HideDebugLog, .Histogram, .None, "scope.model.debugLog"}
    case .DebugDisplay: return {strings.ui_DebugDisplay, strings.cmd_ShowDebugDisplay, strings.cmd_HideDebugDisplay, .Eye, .None, "scope.model.debugDisplay"}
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
    case .RenderMode:  return {strings.ui_RenderMode, .Options}
    case .Light:       return {strings.ui_Light, .Appearance}
    case .Display:     return {strings.ui_Display, .Eye}
    case .Grid:        return {strings.ui_Grid, .Grid}
    case .Debug:       return {strings.ui_Debug, .Eye}
    case .Performance: return {strings.ui_Performance, .PlaybackSpeed}
    case .Animation:   return {strings.ui_Animation, .Play}
    }
}

// Returns an exposure compensation of `stops` as the options write it.
func exposureText(stops: f32)->String
{
    let strings = texts()
    return Format.toString(stops > 0 ? strings.ui_ExposureRaised : strings.ui_ExposureStops, stops)
}

var g_ViewerSettings: ViewerSettings

private func addViewerOptions(grid: *PropertiesCtrl, section: string) => grid.addStruct(g_ViewerSettings, section)

// Sizes a grid cell steps through, a 1-2-5 series; zero follows the scene.
private const CellSizes: [?] f32 = [0, 0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500, 1000]

// Steps of the exposure and environment rotation steppers, and their limits.
private const ExposureStep = 0.5_f32
private const ExposureMax  = 6_f32
private const RotationStep = 15_f32
private const SolarTimeStart = 6 * 60
private const SolarTimeNoon  = 12 * 60
private const SolarTimeEnd   = 18 * 60
private const SolarTimeStep  = 30

private func solarTimeText(minute: s32)->String
{
    return minute == 0 ? String.from(texts().ui_SceneLighting) : Format.toString("%:%{02}", minute / 60, minute % 60)
}

// Minor cells along the side of a major cell the stepper offers.
private const MajorSteps: [?] u32 = [2, 4, 5, 8, 10, 16, 20, 25, 50, 100]
private const RenderEngines: [?] Prism.RenderMode = [.Raster, .PathTraced]
private const RenderQualities: [?] Prism.RenderQuality = [.Low, .Medium, .High, .UltraHigh]
private const RenderDebugViews: [?] Prism.ProbeDebugView = [.None, .ProbeState, .Probes, .IrradianceAtlas, .VisibilityAtlas, .InstanceBvh]

private struct RenderViewChoice
{
    view: Prism.ScreenSpaceDebugView
    key: Input.Key
    id: WndId = ""
    neutral: bool
}

private const RenderViews: [?] RenderViewChoice = [
    {.None,             .D1, "scope.model.naturalLighting"},
    {.None,             .D0, "scope.model.neutralLighting", true},
    {.AmbientOcclusion},
    {.IndirectDiffuse},
    {.Reflections},
    {.ReflectionHits},
    {.Normals},
    {.BentNormals},
    {.Roughness},
    {.MotionVectors}]

private func renderViewNumpadKey(key: Input.Key)->Input.Key
{
    switch key
    {
    case .D0: return .NumPad0
    case .D1: return .NumPad1
    default:  return .None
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
    case .MotionVectors:    return strings.ui_MotionVectors
    }
}

private func renderEngineLabel(mode: Prism.RenderMode)->string
{
    let strings = texts()
    return mode == .PathTraced ? strings.ui_PathTraced : strings.ui_Raster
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
private func qualityLabel(quality: Prism.RenderQuality)->string
{
    let strings = texts()
    switch quality
    {
    case .Low:       return strings.ui_QualityLow
    case .Medium:    return strings.ui_QualityMedium
    case .High:      return strings.ui_QualityHigh
    case .UltraHigh: return strings.ui_QualityUltraHigh
    }
}

// Returns how the render thread lights and exposes the frames, from the persisted settings.
func renderSettings(hasSceneLights: bool, mode: Prism.RenderMode, displayView: Prism.ScreenSpaceDebugView)->Prism.RenderSettings
{
    var result: #returntype
    result.setQuality(g_ViewerSettings.quality)
    result.mode = mode
    result.neutralLighting = mode == .Raster and displayView == .None and g_ViewerSettings.neutralLighting
    result.screenSpace.debugView = displayView
    switch displayView
    {
    case .AmbientOcclusion, .BentNormals:
        result.screenSpace.occlusion.enabled = true
    case .Reflections, .ReflectionHits:
        result.screenSpace.reflections.enabled = true
    default:
        break
    }
    result.background          = g_ViewerSettings.environmentBackground ? .Environment : .Color
    result.exposure            = Prism.Exposure{}.compensated(g_ViewerSettings.exposureStops)
    // The studio previews models without a lighting rig. Authored lights supply all radiance
    // for a lit scene, including the input to both indirect-lighting passes.
    result.environmentIntensity = hasSceneLights ? 0 : 1
    // Meter the initial framing and keep the result while judging the model from other angles.
    result.autoExposure.lockAfterFrames = 16
    result.environmentRotation = Angle.fromDegrees(g_ViewerSettings.environmentRotation)
    let solar = g_ViewerSettings.solarMinute != 0 and not result.neutralLighting
    if solar
    {
        result.solarSky = {true, cast(f32, g_ViewerSettings.solarMinute) / 60}
        result.background = .Environment
        result.environmentIntensity = 1
    }
    if g_ViewerSettings.debugDisplayVisible and not result.neutralLighting and displayView == .None
    {
        result.globalIllumination.debugView = g_ViewerSettings.renderDebugView
    }

    // Keep detail and hue in the highlights of a naturally lit scene.
    if (hasSceneLights or solar) and mode == .Raster and not result.neutralLighting and displayView == .None and result.globalIllumination.debugView == .None
    {
        result.toneMapper = .Agx
        // Deep unlit recesses can fill much of the opening view. Meter the visible lit
        // surfaces as well, including daylight that enters through a small opening.
        result.autoExposure.lowPercentile = 0.30
        result.autoExposure.highPercentile = 0.98
    }

    return result
}

// Returns the index of the entry of `values` nearest to `value`.
private func nearestStep!{T}(values: [..] const T, value: T)->u32
{
    var result: u32
    for entry, index in values
    {
        if Math.abs(cast(f64, entry) - cast(f64, value)) < Math.abs(cast(f64, values[result]) - cast(f64, value))
        {
            result = cast(u32, index)
        }
    }

    return result
}

/*
A 3D scene shown as its own picture, after `scope.model`.

The file is imported in the background, then the scene is rendered by `Prism` on a thread of its
own. The window shows each completed image at the density of the display and asks for the next
one, keeping animations and the frame rate display current. Dragging turns the camera around
the scene and the wheel brings it closer.
*/
struct ModelView
{
    using wnd: Wnd

    late
    {
        info: *Wnd
        optionsButton: *IconButton
    }

    view:          maybe *Prism.View
    debug:         maybe *Prism.DebugDraw.Overlay     // Debug drawing the view borrows until it closes.
    grid:          maybe *Prism.DebugDraw.Grid        // Grid the debug drawing emits each frame.
    views:         DebugViews     // Bounds, normals, wireframe and frame rate over the scene.
    load:          Viewer.BackgroundLoad!{Prism.Scene}
    services:      Viewer.HostServices
    failure:       Viewer.FailureDiagnostic
    camera:        Prism.OrbitCamera
    texture:       Texture
    sharedTextures: [2] Texture
    sharedSlot:    u32             // Texture held by OpenGL until its replacement arrives.
    framesRegistered: bool         // Whether the window participates in the application frame clock.
    frameWidth:    u32
    frameHeight:   u32
    framesShown:   u64             // Frames that came back and were shown.
    nextTimingAt:  u64             // Monotonic milliseconds before reading Prism's next timing sample.
    timing:       String           // Frame timings painted locally over the scene.
    activityLog:  DebugLog         // Preparation and cooking lines visible before a frame arrives.
    preparedAt:   u64              // Monotonic time at which the imported scene was handed to the renderer.
    preparing:    bool            // The imported model has yet to produce a frame.
    inFlight:      bool            // Whether a frame was asked for and has not come back yet.
    stale:         bool = true     // Whether the camera or the size changed since the last request.
    dragging:      bool
    dragOrigin:    Math.Point
    nodeCount:     u64
    meshCount:     u64
    triangleCount: u64
    sceneRadius:   f32  = 1
    hasSceneLights: bool

    // Playback of the scene's clips: the player the render thread poses the scene with, and the
    // clock that advances it.
    clipNames:      Array!{String}
    clipDurations:  Array!{f32}
    player:         Prism.AnimationPlayer
    animationClock: Time.Stopwatch
    orbitPreview:   bool
    dragPreview:    bool
    orbitClock:     Time.Stopwatch
    profilePreview: bool
    authoredView:   bool
    previewProbes:  Prism.ProbeDebugView
    previewScreen:  Prism.ScreenSpaceDebugView
    previewDirect:  bool
    previewUnshadowed: bool
}

// A repeatable camera path for comparing live recordings. Translation is relative to the
// initial framing, so it remains useful for fixtures of different sizes.
private func previewCamera(start: Prism.OrbitCamera, milliseconds: u64, authored, drag: bool)->Prism.OrbitCamera
{
    if drag
    {
        // A left drag changes the angles around the fixed pivot, including for authored views.
        // Hold the initial pose briefly, then sweep in both directions before returning to it.
        let time = cast(f32, milliseconds % 6_000)
        let phase = Math.max(time - 750, 0) / 5_250 * (2 * Math.ConstF32.Pi)
        var result = start
        result.orbit(Angle.fromDegrees(9 * Math.sin(phase)), Angle.fromDegrees(3 * Math.sin(phase * 2)))
        return result
    }

    const poses: [?] {time, yaw, pitch, right, forward: f32} = [
        {0, 0, 0, 0, 0}, {3, 0, 0, 0, 0},
        {5, 28, 6, 0, 0}, {7, 28, 6, 0, 0},
        {10, 36, 4, 0, 0.24}, {12, 14, -5, 0.14, 0.24},
        {14, 0, 0, 0.08, -0.15}, {16, -24, -6, -0.12, -0.15},
        {18, -24, -6, -0.12, -0.15}, {21, 0, 0, 0, 0}, {24, 0, 0, 0, 0}
    ]
    let seconds = cast(f32, milliseconds % 24_000) * 0.001
    for next in 1 until poses.count where seconds < poses[next].time
    {
        let a = poses[next - 1]
        let b = poses[next]
        let t = (seconds - a.time) / (b.time - a.time)
        let back  = (start.position() - start.target).normalized()
        let right = Vector3{0, 1, 0}.cross(back).normalized()
        var result = start
        result.orbit(Angle.fromDegrees(Math.lerp(a.yaw, b.yaw, t)), Angle.fromDegrees(Math.lerp(a.pitch, b.pitch, t)))
        if authored
        {
            // An authored indoor camera turns in place. Orbiting its distant target can
            // put the eye beyond the room before the planned translation even begins.
            result.target += start.position() - result.position()
        }

        let forward = Math.lerp(a.forward, b.forward, t)
        let travel  = authored ? Math.max(forward, -0.06) : forward
        result.target += (right * Math.lerp(a.right, b.right, t) - back * travel) * start.distance
        return result
    }

    return start
}

impl ModelView
{
    // Degrees the camera turns for each pixel the pointer travels.
    const DragDegreesPerPixel = 0.4_f32

    // Degrees the camera turns for one shifted arrow press.
    const KeyTurnDegrees = 5_f32

    // Fraction of the scene radius moved by one arrow press.
    const KeyMoveFraction = 0.08_f32

    // Factor applied to the camera distance by one wheel step.
    const WheelDolly = 0.85_f32

    // Opens the render thread and starts importing the file in the background.
    func create(host: Viewer.Host)->*ModelView fail
    {
        let view = try Prism.View.open(sharedFrames: host.contentParent().app().renderer.needsNativeWindow())
        defer #fail Prism.View.close(view)
        let grid = Memory.new!{Prism.DebugDraw.Grid}()
        defer #fail Memory.delete(grid)
        let debug = Memory.new!{Prism.DebugDraw.Overlay}()
        defer #fail Memory.delete(debug)
        let overlays: [2] Prism.IRenderOverlay = [debug, grid]
        view.setOverlays(overlays)

        with let result = Wnd.create!{ModelView}(host.contentParent(), "scope.model")
        {
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .wndFlags        |= WndFlags.NoFocusRing
            .view            = view
            .debug           = debug
            .grid            = grid
            .services        = host.services()
            .camera          = defaultCamera()
            .orbitPreview    = Env.hasArgument("--orbit-preview")
            .dragPreview     = .orbitPreview and Env.hasArgument("--drag-preview")
            .profilePreview  = .orbitPreview and Env.hasArgument("--profile-preview")
            .info            = host.createInfoGroup(Viewer.InfoOptionsWidth)
        }

        for argument in Env.arguments() where result.orbitPreview
        {
            switch argument
            {
            case "--model-debug=probes":        result.previewProbes = .Probes
            case "--model-debug=probe-state":   result.previewProbes = .ProbeState
            case "--model-debug=probe-light":   result.previewProbes = .IrradianceAtlas
            case "--model-debug=probe-depth":   result.previewProbes = .VisibilityAtlas
            case "--model-debug=bvh":           result.previewProbes = .InstanceBvh
            case "--model-debug=diffuse":       result.previewScreen = .IndirectDiffuse
            case "--model-debug=ao":            result.previewScreen = .AmbientOcclusion
            case "--model-debug=reflections":   result.previewScreen = .Reflections
            case "--model-debug=motion":        result.previewScreen = .MotionVectors
            case "--model-debug=direct":        result.previewDirect = true
            case "--model-debug=unshadowed":    result.previewUnshadowed = true
            }
        }

        with result.optionsButton = Viewer.createInfoOptionsButton(result.info)
        {
            .sigPressed += func|view = result|(_) { view.showOptions() }
        }

        result.views.attach(debug)
        result.load.start(host.fileName(), ref loadScene, result)
        return result
    }

    // Asks the background import to stop; true once the worker has let go of the view.
    mtd retire()->bool => .load.retire()

    // Hands the imported scene to the render thread and frames it.
    mtd showScene(scene: #move Prism.Scene)
    {
        .preparing = true
        .preparedAt = Time.monotonicMilliseconds()
        .activityLog.post(texts().log_PreparingModel, .preparedAt)
        .nodeCount     = scene.nodes.count
        .meshCount     = scene.meshes.count
        .triangleCount = scene.triangleCount()
        .hasSceneLights = not scene.lights.isEmpty()
        .authoredView = .camera.fitScene(ref scene)
        .orbitClock.reset()
        .sceneRadius = .camera.sceneRadius
        .views.build(scene, .sceneRadius, g_ViewerSettings)
        .prepareAnimation(scene)
        .view!.setRenderSettings(.frameSettings())
        .view.setScene(#move scene)
        .stale = true
        .invalidate()
    }

    // Returns the line the host shows about this file.
    mtd identity()->String => Format.toString(texts().ui_Identity, .triangleCount, .meshCount, .nodeCount)

    private mtd frameSettings()->Prism.RenderSettings
    {
        if not .orbitPreview
        {
            return renderSettings(.hasSceneLights, .renderMode(), .renderView())
        }

        var result = renderSettings(.hasSceneLights, .Raster, .previewScreen)
        result.neutralLighting = false
        result.globalIllumination.debugView = .previewProbes
        if .previewDirect
        {
            result.globalIllumination.enabled       = false
            result.screenSpace.diffuse.enabled      = false
            result.screenSpace.occlusion.enabled    = false
            result.screenSpace.reflections.enabled  = false
        }

        if .previewUnshadowed
        {
            result.shadows.enabled        = false
            result.contactShadows.enabled = false
        }

        return result
    }

    // Asks the render thread for a frame and joins the application frame clock on first use.
    mtd requestFrame()
    {
        let rect    = .clientRect()
        let density = .surface ? .surface.dpiScale : 1
        let width   = cast(u32, Math.round(rect.width * density))
        let height  = cast(u32, Math.round(rect.height * density))
        if .inFlight or .load.isPending() or width < 1 or height < 1
        {
            return
        }

        let ground     = .themeColors().view_Bk
        let background = Vector4{ground.r / 255.0, ground.g / 255.0, ground.b / 255.0, 1}
        .grid!.set(.gridSettings())
        .views.show(g_ViewerSettings)
        .updateFrameTiming(width, height)
        .updateDebugDisplay(density)
        .view!.setRenderSettings(.frameSettings())
        let camera = .orbitPreview ? previewCamera(.camera, .orbitClock.elapsedMilliseconds(), .authoredView, .dragPreview) : .camera
        .view.request(camera, width, height, background)
        .stale    = false
        .inFlight = true
        if not .framesRegistered
        {
            .app().registerFrameEvent(me)
            .framesRegistered = true
        }
    }

    // Shows the frame that came back, if any, then asks for the next one once none is on its way,
    // with the clip moved by the time elapsed.
    mtd tickFrame()
    {
        .collectActivity()
        if .collectFrame()
        {
            if .preparing
            {
                .preparing = false
                if .orbitPreview
                {
                    .orbitClock.start()
                    Console.println("Swag Scope preview ready")
                }

                let now = Time.monotonicMilliseconds()
                .activityLog.post(texts().log_ModelReady, now)
                .views.display.post(.TopRight, Format.toString(texts().log_PreparationTime, now - .preparedAt))
            }

            .inFlight    = false
            .framesShown += 1
            .invalidate()
        }
        else if .inFlight
        {
            let reason = .view!.frameFailure()
            if not reason.isEmpty()
            {
                .inFlight = false
                .preparing = false
                if .orbitPreview
                {
                    Console.printf("Swag Scope preview failed: %\n", reason)
                }

                .services.failed(me, reason)
                return
            }
        }

        if .inFlight
        {
            return
        }

        if .isAnimationPlaying()
        {
            .advanceAnimation()
        }

        .requestFrame()
    }

    private mtd collectActivity()
    {
        let activity = .view!.takeActivity()
        let now      = Time.monotonicMilliseconds()
        let previous = .activityLog.lines.count
        .activityLog.expire(now)
        if activity != .None
        {
            let strings = texts()
            if activity.has(.Upload)      { .activityLog.refresh(strings.log_PreparingModel, now) }
            if activity.has(.Shaders)     { .activityLog.refresh(strings.log_CompilingShaders, now) }
            if activity.has(.Environment) { .activityLog.refresh(strings.log_BakingEnvironment, now) }
            if activity.has(.Meshes)      { .activityLog.refresh(strings.log_CookingMeshes, now) }
            if activity.has(.Textures)    { .activityLog.refresh(strings.log_CookingTextures, now) }
        }

        if activity != .None or previous != .activityLog.lines.count
        {
            .invalidate()
        }
    }

    // The renderer may still be busy with its first frame, so the interface paints the log.
    private mtd paintActivity(painter: *Painter)
    {
        if .activityLog.lines.isEmpty()
        {
            return
        }

        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let font    = unwrap .theme().res.fontDefaultFs.regular
        let padding = metrics.keycap_Padding
        let gap     = metrics.toast_Gap
        let height  = font.height + padding * 2
        let rect    = .clientRect()
        var y       = rect.bottom() - gap - height
        for index in reversed(.activityLog.lines.count)
        {
            let text  = .activityLog.lines[index].text
            let width = Painter.measureString(text, font).width + padding * 2
            let x     = rect.right() - gap - width
            painter.fillRoundRect({x, y, width, height}, metrics.corner_Chip, metrics.corner_Chip, colors.surface)
            painter.drawString(x + padding, y + padding, text, font, colors.text)
            y -= height + padding
        }
    }

    mtd updateFrameTiming(width, height: u32)
    {
        let showTiming = g_ViewerSettings.shows(.FrameRate)
        let view = unwrap .view
        view.setProfiling(showTiming or .profilePreview)
        if showTiming or .profilePreview
        {
            let now = Time.monotonicMilliseconds()
            if now >= .nextTimingAt
            {
                let stats = view.frameStats()
                if showTiming
                {
                    .timing = frameRateText(stats)
                }

                if .profilePreview and stats.gpuTimed
                {
                    var line = Format.toString("preview-profile\t%\t%\t%\t%\t%{f3}\t%{f3}", .orbitClock.elapsedMilliseconds(),
                                               stats.frameIndex, width, height, stats.frameMs, stats.gpuMs)
                    for pass in stats.passes
                    {
                        line += Format.toString("\t%=%{f3}", pass.name, pass.gpuMs)
                    }

                    Console.println(line)
                }

                .nextTimingAt = now + 250
            }
        }
        else
        {
            .nextTimingAt = 0
        }
    }

    mtd updateDebugDisplay(density: f32)
    {
        if not g_ViewerSettings.debugDisplayVisible
        {
            return
        }

        let colors = .themeColors()
        let metrics = .themeMetrics()
        let style = Prism.DebugDraw.TextStyle{size: cast(f32, metrics.defaultFixedFontSize) * density,
                                              color: colors.text.toVector4(), background: colors.surface.toVector4(),
                                              padding: metrics.keycap_Padding * density}
        .views.display.setLayout(style, metrics.toast_Gap * density, .modeLabel())
    }

    mtd modeLabel()->string
    {
        let strings = texts()
        switch
        {
        case .dragging: return strings.mode_Orbit
        case g_ViewerSettings.wireframeVisible: return strings.mode_Wireframe
        case g_ViewerSettings.normalsVisible: return strings.ui_Normals
        case g_ViewerSettings.boundsVisible: return strings.mode_Bounds
        case .player.clip != Prism.NoAnimation: return .isAnimationPlaying() ? strings.ui_Animation : strings.mode_Paused
        default: return strings.mode_Orbit
        }
    }

    // Draws the frame statistics over the presented image in either render mode.
    mtd paintTiming(painter: *Painter)
    {
        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let font    = unwrap .theme().res.fontDefaultFs.regular
        let margin  = metrics.toast_Gap
        let padding = metrics.keycap_Padding
        let width   = Painter.measureString(.timing, font).width + padding * 2
        let height  = font.height + padding * 2
        let y       = .clientRect().bottom() - margin - height
        painter.fillRect({margin, y, width, height}, colors.surface)
        painter.drawString(margin + padding, y + padding, .timing, font, colors.text)
    }

    // Presents the newest frame through a shared texture, or uploads a CPU frame when needed.
    mtd collectFrame()->bool
    {
        let shared = .view!.takeSharedFrame()
        if shared.slot
        {
            catch
            {
                try .showSharedFrame(shared)
                return true
            }
            {
                .view.useCpuFrames()
                .clearSharedTextures()
                .inFlight = false
            }
        }

        let frame = .view.takeFrame()
        if frame.width == 0
        {
            return false
        }

        let renderer = .app().renderer
        if not .texture.isValid() or .texture.width != frame.width or .texture.height != frame.height or
           not renderer.updateTexture(.texture, frame.pixels.storage())
        {
            renderer.removeTexture(ref .texture)
            .texture = renderer.addImage(frame)
        }
        .frameWidth  = cast(u32, frame.width)
        .frameHeight = cast(u32, frame.height)
        return true
    }

    mtd showSharedFrame(frame: Prism.SharedViewFrame) fail
    {
        let renderer = .app().renderer
        let upcoming = ref .sharedTextures[frame.slot - 1]
        if frame.image.memoryHandle
        {
            renderer.removeTexture(upcoming)
            deref upcoming = try renderer.importExternalImage(frame.image)
        }

        try renderer.acquireExternalImage(deref upcoming, hold: true)
        defer #fail catch renderer.releaseExternalImage(deref upcoming)
        if .sharedSlot
        {
            try renderer.releaseExternalImage(.sharedTextures[.sharedSlot - 1])
            .view!.releaseSharedFrame(.sharedSlot)
        }

        .sharedSlot = frame.slot
        .frameWidth = cast(u32, upcoming.width)
        .frameHeight = cast(u32, upcoming.height)
    }

    mtd clearSharedTextures()
    {
        let renderer = .app().renderer
        if .sharedSlot
        {
            catch renderer.releaseExternalImage(.sharedTextures[.sharedSlot - 1])
            .sharedSlot = 0
        }

        for ref texture in .sharedTextures
        {
            renderer.removeTexture(texture)
        }
    }

    // Returns the grid the render thread draws: the persisted settings, with a cell that
    // follows the scene when none is chosen.
    mtd gridSettings()->Prism.DebugDraw.GridSettings
    {
        var result: #returntype
        result.visible    = g_ViewerSettings.shows(.Grid)
        result.cellSize   = .gridCellSize()
        result.majorEvery = Math.max(g_ViewerSettings.gridMajorEvery, 2)
        return result
    }

    // Returns the size of a minor cell: the chosen one, or the power of ten that cuts the
    // scene radius into about ten cells.
    mtd gridCellSize()->f32
    {
        if g_ViewerSettings.gridCellSize > 0
        {
            return g_ViewerSettings.gridCellSize
        }

        let radius = Math.max(.sceneRadius, 1e-3)
        return cast(f32, Math.pow(10.0, Math.floor(Math.log10(cast(f64, radius) * 0.2))))
    }

    // Moves the cell size `step` entries along the 1-2-5 series, where the first entry follows the scene.
    mtd stepGridCellSize(step: s32)
    {
        let index = cast(s32, nearestStep(CellSizes, g_ViewerSettings.gridCellSize)) + step
        g_ViewerSettings.gridCellSize = CellSizes[Math.clamp(index, 0, cast(s32, CellSizes.count) - 1)]
        .gridChanged()
    }

    // Moves the number of cells per major cell `step` entries along the offered counts.
    mtd stepGridMajor(step: s32)
    {
        let index = cast(s32, nearestStep(MajorSteps, g_ViewerSettings.gridMajorEvery)) + step
        g_ViewerSettings.gridMajorEvery = MajorSteps[Math.clamp(index, 0, cast(s32, MajorSteps.count) - 1)]
        .gridChanged()
    }

    mtd gridChanged()
    {
        .stale = true
        .invalidate()
    }

    // Opens the rendering, inspection and playback options.
    mtd showOptions()
    {
        .createOptionsSheet().doModal(.optionsButton, autoDestroy: true)
    }

    mtd createOptionsSheet()->*OptionSheet.View
    {
        let sheet = OptionSheet.View.create(.optionsButton, func|view = me|(page) { view.describeOptions(page) }, owner: me)
        sheet.hookOnEvent = func|view = me, sheet|(_, evt)
        {
            if evt is KeyEvent as key where view.applyLightingShortcut(key)
            {
                sheet.refresh()
                return true
            }

            return false
        }

        return sheet
    }

    mtd describeOptions(page: *OptionSheet.Page)
    {
        let size = themeRowIconSize(.themeMetrics())
        let pathTraced = .renderMode() == .PathTraced
        for option in OptionsPages
        {
            if option == .Animation and .clipNames.isEmpty()
            {
                continue
            }

            let wording = pageWording(option)
            let disabled = pathTraced and option == .Debug
            page.addLink(wording.label,
                         .pageSummary(option),
                         func|view = me, option|(opened) { view.describePage(opened, option) },
                         icon: .theme().icon(wording.icon, size),
                         disabled: disabled)
        }
    }

    // Fills the page `option` of the options sheet.
    mtd describePage(page: *OptionSheet.Page, option: OptionsPage)
    {
        switch option
        {
        case .RenderMode:   .describeRenderViews(page)
        case .Light:        .describeLightOptions(page)
        case .Display:      .describeDisplayOptions(page)
        case .Grid:         .describeGridOptions(page)
        case .Performance: .describePerformanceOptions(page)
        case .Debug:        .describeDebugOptions(page)
        case .Animation:    .describeAnimationOptions(page)
        }
    }

    // Returns the state of the page `option`, written after its link on the first page.
    mtd pageSummary(option: OptionsPage)->String
    {
        let strings = texts()
        if .renderMode() == .PathTraced and (option == .Grid or option == .Debug)
        {
            return String.from(strings.ui_RasterOnly)
        }

        switch option
        {
        case .RenderMode:
            return String.from(renderViewLabel(.renderView(), .showsNeutralLighting()))

        case .Light:
            return g_ViewerSettings.solarMinute != 0 ? solarTimeText(g_ViewerSettings.solarMinute) : exposureText(g_ViewerSettings.exposureStops)

        case .Display:
            return String.from(g_ViewerSettings.shows(.FrameRate) ? strings.ui_FrameRate : "")

        case .Grid:
            return g_ViewerSettings.shows(.Grid) ? .gridCellText() : String.from(strings.ui_Off)

        case .Performance:
            let mode = .renderMode()
            return String.from(mode == .Raster ? .qualityLabel(g_ViewerSettings.quality) : renderEngineLabel(mode))

        case .Animation:
            return .clipLabel(.player.clip)

        case .Debug:
            if not g_ViewerSettings.debugDisplayVisible
            {
                return String.from(strings.ui_Off)
            }

            if g_ViewerSettings.renderDebugView != .None
            {
                return String.from(renderDebugLabel(g_ViewerSettings.renderDebugView))
            }

            var count: u32
            var last:  ViewSwitch
            for each in DisplaySwitches where pageOf(each) == option and g_ViewerSettings.shows(each)
            {
                count += 1
                last  = each
            }

            switch count
            {
            case 0:  return String.from(strings.ui_Off)
            case 1:  return String.from(switchWording(last).label)
            default: return Format.toString(strings.ui_SwitchesOn, count)
            }
        }
    }

    // Adds the toggles of the page `option`, in the order the lens lists them.
    mtd addSwitchRows(page: *OptionSheet.Page, option: OptionsPage)
    {
        for each in DisplaySwitches where pageOf(each) == option
        {
            .addSwitchRow(page, each)
        }
    }

    // Reports the mode this view will use with its current device.
    mtd renderMode()->Prism.RenderMode
    {
        return g_ViewerSettings.renderMode == .PathTraced and .canPathTrace() ? .PathTraced : .Raster
    }

    mtd canPathTrace()->bool => .view and .view.supportsPathTracing()

    mtd canShowRenderView(view: Prism.ScreenSpaceDebugView)->bool
    {
        return view == .None or (.view and .view.supportsScreenSpaceLighting())
    }

    mtd renderView()->Prism.ScreenSpaceDebugView
    {
        let view = g_ViewerSettings.displayView
        return .renderMode() == .Raster and not .showsNeutralLighting() and .canShowRenderView(view) ? view : .None
    }

    mtd showsNeutralLighting()->bool
    {
        return .renderMode() == .Raster and g_ViewerSettings.neutralLighting and g_ViewerSettings.displayView == .None
    }

    mtd describeRenderViews(page: *OptionSheet.Page)
    {
        let selected = .renderView()
        for entry in RenderViews
        {
            let view      = entry.view
            let neutral   = entry.neutral
            let available = .canShowRenderView(view)
            let shortcut  = entry.key == .None ? String{} : .keyShortcutName(entry.id, Input.formatKeyShortcut(.None, entry.key))
            page.addChoice(renderViewLabel(view, neutral),
                           selected == view and .showsNeutralLighting() == neutral,
                           func|owner = me, view, neutral|() { owner.setRenderView(view, neutral) },
                           detail: available ? null : texts().ui_GraphicsUnavailable,
                           disabled: not available,
                           shortcut: shortcut)
        }
    }

    mtd setRenderView(view: Prism.ScreenSpaceDebugView, neutral = false)
    {
        if not .canShowRenderView(view) or (.renderView() == view and .showsNeutralLighting() == neutral)
        {
            return
        }

        g_ViewerSettings.displayView = view
        g_ViewerSettings.neutralLighting = neutral
        g_ViewerSettings.renderMode = .Raster
        .nextTimingAt = 0
        .timing.clear()
        .gridChanged()
        catch .app().saveState()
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
                    .setRenderView(choice.view, choice.neutral)
                    return true
                }
            }
        }

        return false
    }

    mtd describeRenderEngines(page: *OptionSheet.Page)
    {
        let strings = texts()
        let available = .canPathTrace()
        for mode in RenderEngines
        {
            let detail = mode == .Raster ? strings.ui_RasterDetail : (available ? strings.ui_PathTracedDetail : strings.ui_GraphicsUnavailable)
            page.addChoice(renderEngineLabel(mode),
                           .renderMode() == mode,
                           func|view = me, mode|() { view.setRenderMode(mode) },
                           detail: detail,
                           disabled: mode == .PathTraced and not available)
        }
    }

    mtd setRenderMode(mode: Prism.RenderMode)
    {
        if mode == g_ViewerSettings.renderMode or (mode == .PathTraced and not .canPathTrace())
        {
            return
        }

        g_ViewerSettings.renderMode = mode
        if mode == .PathTraced
        {
            g_ViewerSettings.displayView = .None
            g_ViewerSettings.neutralLighting = false
        }

        .nextTimingAt = 0
        .timing.clear()
        .gridChanged()
        catch .app().saveState()
    }

    // Adds the rendering engine and its interactive quality presets.
    mtd describePerformanceOptions(page: *OptionSheet.Page)
    {
        page.addLink(texts().ui_RenderEngine, renderEngineLabel(.renderMode()),
                     func|view = me|(opened) { view.describeRenderEngines(opened) })
        if .renderMode() == .Raster
        {
            page.addHeading(texts().ui_RenderQuality)
            for quality in RenderQualities
            {
                page.addChoice(.qualityLabel(quality),
                               quality == g_ViewerSettings.quality,
                               func|view = me, quality|() { view.setQuality(quality) })
            }
        }
    }

    mtd describeDisplayOptions(page: *OptionSheet.Page)
    {
        .addSwitchRow(page, .FrameRate)
        page.addLink(texts().ui_Grid, .pageSummary(.Grid),
                     func|view = me|(opened) { view.describeGridOptions(opened) },
                     disabled: .renderMode() == .PathTraced)
    }

    mtd describeDebugOptions(page: *OptionSheet.Page)
    {
        .addSwitchRow(page, .DebugDisplay)
        page.addLink(texts().ui_RenderDiagnostics,
                     renderDebugLabel(g_ViewerSettings.renderDebugView),
                     func|view = me|(opened) { view.describeRenderDiagnostics(opened) })
        .addSwitchRows(page, .Debug)
    }

    mtd describeRenderDiagnostics(page: *OptionSheet.Page)
    {
        let strings = texts()
        for mode in RenderDebugViews
        {
            var detail: maybe string
            if mode == .ProbeState
            {
                detail = strings.ui_ProbeStateLegend
            }
            else if mode == .InstanceBvh
            {
                detail = strings.ui_InstanceBvhLegend
            }

            page.addChoice(renderDebugLabel(mode),
                           g_ViewerSettings.renderDebugView == mode,
                           func|view = me, mode|() { view.setRenderDebugView(mode) },
                           detail: detail)
        }
    }

    mtd setRenderDebugView(mode: Prism.ProbeDebugView)
    {
        g_ViewerSettings.renderDebugView = mode
        if mode != .None
        {
            g_ViewerSettings.debugDisplayVisible = true
        }

        .gridChanged()
        catch .app().saveState()
    }

    // Chooses a Prism render-quality preset and draws the scene again.
    mtd setQuality(quality: Prism.RenderQuality)
    {
        g_ViewerSettings.quality = quality
        .gridChanged()
        catch .app().saveState()
    }

    // Returns the size of a grid cell as the options write it.
    mtd gridCellText()->String
    {
        if g_ViewerSettings.gridCellSize > 0
        {
            return Format.toString("%", .gridCellSize())
        }

        return String.from(texts().ui_GridCellAuto)
    }

    // Adds solar time, exposure and the scene environment controls to the options.
    mtd describeLightOptions(page: *OptionSheet.Page)
    {
        let strings  = texts()
        let stops    = g_ViewerSettings.exposureStops
        let rotation = g_ViewerSettings.environmentRotation
        let minute   = g_ViewerSettings.solarMinute
        page.addStepper(strings.ui_SolarTime, solarTimeText(minute),
                        func|view = me|(step) { view.stepSolarTime(step) }, minute > SolarTimeStart, minute < SolarTimeEnd)
        if minute == 0
        {
            .addSwitchRow(page, .EnvironmentBackground)
        }
        else
        {
            page.addAction(strings.cmd_RestoreSceneLighting, func|view = me|() { view.setSolarTime(0) })
        }
        page.addStepper(strings.ui_Exposure,
                        exposureText(stops),
                        func|view = me|(step) { view.stepExposure(step) },
                        stops > -ExposureMax,
                        stops < ExposureMax)
        if minute == 0
        {
            page.addStepper(strings.ui_EnvironmentRotation, Format.toString(strings.ui_Degrees, rotation), func|view = me|(step) { view.stepEnvironmentRotation(step) })
        }
    }

    // Adds the grid with its cell and major cell to the options.
    mtd describeGridOptions(page: *OptionSheet.Page)
    {
        let strings   = texts()
        let cellStep  = cast(s32, nearestStep(CellSizes, g_ViewerSettings.gridCellSize))
        let majorStep = cast(s32, nearestStep(MajorSteps, g_ViewerSettings.gridMajorEvery))
        .addSwitchRows(page, .Grid)
        page.addStepper(strings.ui_GridCellSize, .gridCellText(), func|view = me|(step) { view.stepGridCellSize(step) }, cellStep > 0, cellStep + 1 < CellSizes.count)
        page.addStepper(strings.ui_GridMajorEvery,
                        Format.toString("%", g_ViewerSettings.gridMajorEvery),
                        func|view = me|(step) { view.stepGridMajor(step) },
                        majorStep > 0,
                        majorStep + 1 < MajorSteps.count)
    }

    // Adds the toggle of `option` to the options.
    mtd addSwitchRow(page: *OptionSheet.Page, option: ViewSwitch)
    {
        let wording = switchWording(option)
        let icon    = .theme().icon(wording.icon, themeRowIconSize(.themeMetrics()))
        let fallback = wording.key == .None ? String{} : Input.formatKeyShortcut(.None, wording.key)
        let shortcut = .keyShortcutName(wording.bindId, fallback)
        page.addToggle(wording.label, g_ViewerSettings.isOn(option), func|view = me, option|(on) { view.setSwitch(option, on) },
                       icon: icon, shortcut: shortcut)
    }

    // Turns `option` on or off, and draws the scene again.
    mtd setSwitch(option: ViewSwitch, on: bool)
    {
        g_ViewerSettings.setOn(option, on)
        .views.show(g_ViewerSettings)
        .gridChanged()
        catch .app().saveState()
    }

    // Brightens or darkens the frames by `step` half stops.
    mtd stepExposure(step: s32)
    {
        let stops = g_ViewerSettings.exposureStops + cast(f32, step) * ExposureStep
        g_ViewerSettings.exposureStops = Math.clamp(stops, -ExposureMax, ExposureMax)
        .gridChanged()
    }

    // Turns the environment by `step` increments, wrapping within half a turn either way.
    mtd stepEnvironmentRotation(step: s32)
    {
        var degrees = g_ViewerSettings.environmentRotation + cast(f32, step) * RotationStep
        if degrees > 180
        {
            degrees -= 360
        }
        else if degrees <= -180
        {
            degrees += 360
        }

        g_ViewerSettings.environmentRotation = degrees
        .gridChanged()
    }

    mtd setSolarTime(minute: s32)
    {
        if g_ViewerSettings.solarMinute == minute and (minute == 0 or not g_ViewerSettings.neutralLighting)
        {
            return
        }

        g_ViewerSettings.solarMinute = minute
        if minute != 0
        {
            g_ViewerSettings.neutralLighting = false
        }

        .gridChanged()
        catch .app().saveState()
    }

    mtd stepSolarTime(step: s32)
    {
        let minute = g_ViewerSettings.solarMinute
        let next = minute == 0 ? SolarTimeNoon : Math.clamp(minute + step * SolarTimeStep, SolarTimeStart, SolarTimeEnd)
        .setSolarTime(next)
    }

    // Gives the lens every option, in the order of the options sheet: a switch reads as the
    // command that flips it, a stepper as one command each way.
    mtd describeLens(entries: *Viewer.LensEntries)
    {
        let strings = texts()
        let stops   = g_ViewerSettings.exposureStops
        entries.add(appStrings().cmd_Options, .Settings, func|view = me|() { view.showOptions() }, bindId: "scope.model.options")
        let selected = .renderView()
        for choice in RenderViews
        {
            let view    = choice.view
            let neutral = choice.neutral
            if let entry = entries.add(renderViewLabel(view, neutral), .Options, func|owner = me, view, neutral|() { owner.setRenderView(view, neutral) },
                                       checked: selected == view and .showsNeutralLighting() == neutral, disabled: not .canShowRenderView(view),
                                       defaultKey: {key: choice.key}, bindId: choice.id)
            {
                entry.alternateDefaultKey = {key: renderViewNumpadKey(choice.key)}
            }
        }

        entries.add(strings.cmd_UseRaster, .Options, func|view = me|() { view.setRenderMode(.Raster) },
                    checked: .renderMode() == .Raster, bindId: "scope.model.useRaster")
        entries.add(strings.cmd_UsePathTracing, .Options, func|view = me|() { view.setRenderMode(.PathTraced) },
                    checked: .renderMode() == .PathTraced, disabled: not .canPathTrace(), bindId: "scope.model.usePathTracing")
        let minute = g_ViewerSettings.solarMinute
        if minute == 0
        {
            entries.add(strings.cmd_EnableSolarSky, .Appearance, func|view = me|() { view.setSolarTime(SolarTimeNoon) }, bindId: "scope.model.enableSolarSky")
            .addSwitchEntry(entries, .EnvironmentBackground)
            entries.add(strings.cmd_TurnEnvironmentLeft, .Undo, func|view = me|() { view.stepEnvironmentRotation(1) }, bindId: "scope.model.environmentLeft")
            entries.add(strings.cmd_TurnEnvironmentRight, .Redo, func|view = me|() { view.stepEnvironmentRotation(-1) }, bindId: "scope.model.environmentRight")
        }
        else
        {
            entries.add(strings.cmd_RestoreSceneLighting, .Appearance, func|view = me|() { view.setSolarTime(0) }, bindId: "scope.model.restoreSceneLighting")
            entries.add(strings.cmd_EarlierSolarTime, .Minus, func|view = me|() { view.stepSolarTime(-1) }, disabled: minute <= SolarTimeStart, bindId: "scope.model.earlierSolarTime")
            entries.add(strings.cmd_LaterSolarTime, .Plus, func|view = me|() { view.stepSolarTime(1) }, disabled: minute >= SolarTimeEnd, bindId: "scope.model.laterSolarTime")
        }
        entries.add(strings.cmd_IncreaseExposure, .Plus, func|view = me|() { view.stepExposure(1) }, disabled: stops >= ExposureMax, bindId: "scope.model.exposureUp")
        entries.add(strings.cmd_DecreaseExposure, .Minus, func|view = me|() { view.stepExposure(-1) }, disabled: stops <= -ExposureMax, bindId: "scope.model.exposureDown")
        .addSwitchEntry(entries, .DebugDisplay)
        for option in DisplaySwitches
        {
            .addSwitchEntry(entries, option)
        }
    }

    // Adds the row that flips `option`, named for what choosing it does.
    mtd addSwitchEntry(entries: *Viewer.LensEntries, option: ViewSwitch)
    {
        let wording = switchWording(option)
        let on      = g_ViewerSettings.isOn(option)
        entries.add(on ? wording.hide : wording.show,
                    wording.icon,
                    func|view = me, option|() { view.setSwitch(option, not g_ViewerSettings.isOn(option)) },
                    checked: on,
                    defaultKey: {modifiers: .None, key: wording.key},
                    bindId: wording.bindId)
    }
}

impl IWnd for ModelView
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        if .texture.isValid()
        {
            .app().renderer.removeTexture(ref .texture)
        }

        .clearSharedTextures()
        if let view = .view
        {
            Prism.View.close(view)
            .view = null
        }

        // The view released the debug drawing on its thread when it closed.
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
        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        var scene: Prism.Scene
        .failure = .load.finishDiagnostic(ref scene)
        if .failure.kind != .None
        {
            .services.failed(me, ref .failure)
            return
        }

        .showScene(#move scene)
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
        if .framesRegistered and .isVisible() and .surface and not .surface.isMinimized and
           (not .surface.isHidden or not .app().renderer.needsNativeWindow())
        {
            .tickFrame()
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        if .stale
        {
            .requestFrame()
        }

        let texture = .sharedSlot ? .sharedTextures[.sharedSlot - 1] : .texture
        if texture.isValid()
        {
            // Until the frame of a new size arrives, the previous one is stretched over the window.
            evt.paintContext.painter.drawTexture(.clientRect(), texture)
            if g_ViewerSettings.frameRateVisible and not .timing.isEmpty()
            {
                .paintTiming(evt.paintContext.painter)
            }
        }

        .paintActivity(evt.paintContext.painter)
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = .applyLightingShortcut(evt)
        if evt.accepted
        {
            return
        }

        if evt.kind == .Pressed and .applyCameraNavigation(evt.key, evt.modifiers)
        {
            .stale = true
            .invalidate()
            evt.accepted = true
            return
        }

        if evt.kind != .Pressed or evt.modifiers != .None or evt.key == .None
        {
            return
        }

        for option in DisplaySwitches where switchWording(option).key == evt.key
        {
            .setSwitch(option, not g_ViewerSettings.isOn(option))
            evt.accepted = true
            return
        }
    }

    // Bare arrows translate the view; Shift+arrows orbit around its current target.
    mtd applyCameraNavigation(key: Input.Key, modifiers: Input.KeyModifiers)->bool
    {
        if modifiers != .None and modifiers != .Shift
        {
            return false
        }

        let turn = modifiers == .Shift
        switch key
        {
        case .Left where turn:  .camera.orbit(Angle.fromDegrees(KeyTurnDegrees), Angle{})
        case .Right where turn: .camera.orbit(Angle.fromDegrees(-KeyTurnDegrees), Angle{})
        case .Up where turn:    .camera.orbit(Angle{}, Angle.fromDegrees(KeyTurnDegrees))
        case .Down where turn:  .camera.orbit(Angle{}, Angle.fromDegrees(-KeyTurnDegrees))
        case .Left:             .camera.target -= .cameraRight() * .cameraMoveStep()
        case .Right:            .camera.target += .cameraRight() * .cameraMoveStep()
        case .Up:               .camera.target += .cameraForward() * .cameraMoveStep()
        case .Down:             .camera.target -= .cameraForward() * .cameraMoveStep()
        default:                return false
        }

        return true
    }

    private mtd cameraForward()->Math.Vector3 => (.camera.target - .camera.position()).normalized()

    private mtd cameraRight()->Math.Vector3 => .cameraForward().cross({0, 1, 0}).normalized()

    private mtd cameraMoveStep()->f32 => Math.max(.sceneRadius * KeyMoveFraction, 0.001)

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if .load.isPending()
        {
            evt.accepted = false
            return
        }

        let position = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Pressed where evt.button == .Left:
            .setFocus()
            .captureMouse()
            .dragging   = true
            .dragOrigin = position

        case .Released where evt.button == .Left and .dragging:
            .releaseMouse()
            .dragging = false

        case .Move where .dragging:
            let delta = position - .dragOrigin
            .dragOrigin = position
            .camera.orbit(Angle.fromDegrees(-delta.x * DragDegreesPerPixel), Angle.fromDegrees(delta.y * DragDegreesPerPixel))
            .stale = true
            .invalidate()

        case .Wheel where evt.delta.y != 0:
            .camera.dolly(evt.delta.y > 0 ? WheelDolly : 1 / WheelDolly)
            .stale = true
            .invalidate()

        default:
            evt.accepted = false
        }
    }
}

// Playback of the clips of the scene: the first one plays in a loop as soon as the scene shows,
// and the options sheet pauses it or picks another clip.
impl ModelView
{
    // Remembers the clips of `scene` and starts playing the first one, if any.
    mtd prepareAnimation(scene: Prism.Scene)
    {
        .clipNames.clear()
        .clipDurations.clear()
        for clip in scene.animations
        {
            .clipNames.add(clip.name)
            .clipDurations.add(clip.duration())
        }

        .player = {}
        if not .clipNames.isEmpty()
        {
            .player.clip = 0
            .player.paused = .orbitPreview and Env.hasArgument("--freeze-model-animation")
        }

        .applyAnimation()
    }

    // Reports whether a clip plays: each frame asked for then moves it.
    mtd isAnimationPlaying()->bool => .player.clip != Prism.NoAnimation and not .player.paused

    // Hands the player to the render thread, and keeps a clock running while it plays.
    mtd applyAnimation()
    {
        if .player.clip == Prism.NoAnimation
        {
            .view!.setAnimation([])
            return
        }

        let players: [1] Prism.AnimationPlayer = [.player]
        .view!.setAnimation(players)
        .stale = true
        .invalidate()
        if .player.paused
        {
            .animationClock.stop()
            return
        }

        .animationClock.restart()
    }

    // Moves the clip by the time elapsed since the last frame asked for, for the next one.
    mtd advanceAnimation()
    {
        let elapsed = cast(f32, .animationClock.elapsedMicroseconds()) / 1000000
        .animationClock.restart()
        .player.advance(elapsed, .clipDurations[.player.clip])
        let players: [1] Prism.AnimationPlayer = [.player]
        .view!.setAnimation(players)
    }

    // Plays or pauses the clip.
    mtd setAnimationPlaying(on: bool)
    {
        .player.paused = not on
        .applyAnimation()
    }

    // Plays clip `clip` from its start.
    mtd selectClip(clip: u32)
    {
        .player = {clip: clip}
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
        page.addToggle(strings.ui_Play, not .player.paused, func|view = me|(on) { view.setAnimationPlaying(on) })
        page.addLink(strings.ui_Clip, .clipLabel(.player.clip), func|view = me|(clips) { view.describeClips(clips) })
    }

    // Lists the clips of the scene, the one playing checked.
    mtd describeClips(page: *OptionSheet.Page)
    {
        for index in .clipNames.count
        {
            let clip = cast(u32, index)
            page.addChoice(.clipLabel(clip), clip == .player.clip, func|view = me, clip|() { view.selectClip(clip) })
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

// The orbit used for scenes without an authored perspective camera.
func defaultCamera()->Prism.OrbitCamera => {yaw: Angle.fromDegrees(30), pitch: Angle.fromDegrees(20)}

// Imports a scene file; runs on a background worker.
func loadScene(fileName: string)->Prism.Scene fail
{
    // Keep the vertex inspection overlays immediately available on small models.
    const InlineSceneBytes = 32 * 1024 * 1024_u64
    let large = (try File.info(fileName)).size > InlineSceneBytes
    return try Prism.Scene.load(fileName, {deferMeshBuffers: large, deferImageFiles: large})
}

func createViewer(host: Viewer.Host)
{
    catch
    {
        let view = try ModelView.create(host)
        host.attachView(view)
        host.setLensSource(func|view|(entries) { view.describeLens(entries) })
        host.setLifecycle(Viewer.loadLifecycle(view))
    } as e
    {
        host.reject(Viewer.failureText(e))
    }
}
