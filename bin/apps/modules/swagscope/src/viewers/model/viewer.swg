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
        .thumbnail    = ref loadThumbnail
        .smokeFixture = "glb/scene.glb"
        for format in Prism.Scene.importableFormats()
        {
            result.addSelectors(format.extensions)
        }
    }

    return result
}

// Rendering and display settings for one open model.
struct ViewerSettings
{
    displayView: Prism.ScreenSpaceDebugView = .None
    neutralLighting: bool
    renderMode: Prism.RenderMode = .Raster
    environmentBackground: bool
    exposureStops: f32
    environmentRotation: f32
    solarSky:    bool = true
    solarMinute: s32  = SolarTimeNoon
    debugDisplayVisible: bool = true
    gridVisible: bool
    gridCellSize: f32       // Zero follows the size of the scene.
    gridMajorEvery: u32 = 10
    boundsVisible: bool
    normalsVisible: bool
    wireframeVisible: bool
    frameRateVisible: bool = true
    modeVisible: bool
    logVisible: bool
    quality: Prism.RenderQuality = .High
    renderDebugView: Prism.ProbeDebugView
}

enum LightingMode: u8
{
    Daylight
    Scene
    Neutral
}

enum CameraMode: u8
{
    Orbit
    Fly
}

enum MouseGesture: u8
{
    None
    Orbit
    Look
    Pan
}

struct LoadedModel
{
    scene: Prism.Scene
    cursorGeometry: CursorGeometry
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
    Camera
    Display
    Grid
    Performance
    Debug
    Animation
}

// Pages of the options sheet, in the order the first page links to them.
const OptionsPages: [?] OptionsPage = [.RenderMode, .Light, .Display, .Performance, .Debug, .Camera, .Animation]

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
        let page = pageOf(option)
        return (page != .Debug and page != .Grid or .debugDisplayVisible) and .isOn(option)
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
    case .Grid:       return {strings.ui_Grid, strings.cmd_ShowGrid, strings.cmd_HideGrid, .Grid, .G, ModelCommands.Grid}
    case .Bounds:     return {strings.ui_Bounds, strings.cmd_ShowBounds, strings.cmd_HideBounds, .FitView, .B, "scope.model.bounds"}
    case .Normals:    return {strings.ui_Normals, strings.cmd_ShowNormals, strings.cmd_HideNormals, .Whitespace, .N, "scope.model.normals"}
    case .Wireframe:  return {strings.ui_Wireframe, strings.cmd_ShowWireframe, strings.cmd_HideWireframe, .Outline, .None, "scope.model.wireframe"}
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
    case .Camera:      return {strings.ui_Camera, .Eye}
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

private func solarTimeText(minute: s32)->String => Format.toString("%:%{02}", minute / 60, minute % 60)

// Minor cells along the side of a major cell the stepper offers.
private const MajorSteps: [?] u32 = [2, 4, 5, 8, 10, 16, 20, 25, 50, 100]
private const RenderEngines: [?] Prism.RenderMode = [.Raster, .PathTraced]
private const RenderQualities: [?] Prism.RenderQuality = [.Low, .Medium, .High, .UltraHigh]
private const RenderDebugViews: [?] Prism.ProbeDebugView = [.None, .ProbeState, .Probes, .IrradianceAtlas, .VisibilityAtlas, .InstanceBvh]
private const LightingModes: [?] LightingMode = [.Daylight, .Scene, .Neutral]

private func lightingLabel(mode: LightingMode)->string
{
    let strings = texts()
    switch mode
    {
    case .Daylight: return strings.ui_Daylight
    case .Scene:    return strings.ui_SceneLighting
    case .Neutral:  return strings.ui_NeutralLighting
    }
}

func cameraModeLabel(mode: CameraMode)->string
{
    return mode == .Orbit ? texts().ui_CursorOrbit : texts().ui_FlyCamera
}

private func cameraAxes(camera: *const Prism.OrbitCamera)->{right, up, back: Math.Vector3}
{
    let right = Math.Vector3{camera.yaw.cos(), 0, -camera.yaw.sin()}
    let back = Math.Vector3{camera.pitch.cos() * camera.yaw.sin(), camera.pitch.sin(), camera.pitch.cos() * camera.yaw.cos()}
    return {right, back.cross(right), back}
}

// Paints `text` in `style.ink` on a band `width` wide whose top left corner is at `x` and `y`,
// as the debug display draws a line over the scene.
private func paintDebugBand(painter: *Painter, x, y, width: f32, text: string, font: *Font, style: DebugDisplayStyle)
{
    painter.fillRect({x, y, width, font.height + style.padding.y * 2}, Color.fromVector4(style.veil))
    painter.drawString(x + style.padding.x, y + style.padding.y, text, font, Color.fromVector4(style.ink))
}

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

// Returns how the render thread lights and exposes the frames.
func renderSettings(settings: *const ViewerSettings, hasSceneLights: bool, mode: Prism.RenderMode, displayView: Prism.ScreenSpaceDebugView)->Prism.RenderSettings
{
    var result: #returntype
    result.setQuality(settings.quality)
    result.mode = mode
    result.neutralLighting = mode == .Raster and displayView == .None and settings.neutralLighting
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
    result.background          = settings.environmentBackground and not result.neutralLighting ? .Environment : .Color
    result.exposure            = Prism.Exposure{}.compensated(settings.exposureStops)
    // The studio previews models without a lighting rig. Authored lights supply all radiance
    // for a lit scene, including the input to both indirect-lighting passes.
    result.environmentIntensity = hasSceneLights ? 0 : 1
    // Meter the initial framing and keep the result while judging the model from other angles.
    result.autoExposure.lockAfterFrames = 16
    let solar = settings.solarSky and not result.neutralLighting
    result.solarSky = {solar, cast(f32, settings.solarMinute) / 60}
    if solar
    {
        result.background = .Environment
        result.environmentIntensity = 1
    }
    else if not result.neutralLighting
    {
        result.environmentRotation = Angle.fromDegrees(settings.environmentRotation)
    }
    if settings.debugDisplayVisible and not result.neutralLighting and displayView == .None
    {
        result.globalIllumination.debugView = settings.renderDebugView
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
        cameraButton: *IconButton
    }

    view:          maybe *Prism.View
    settings:      ViewerSettings    // A fresh set of controls for each opened model.
    debug:         maybe *Prism.DebugDraw.Overlay     // Debug drawing the view borrows until it closes.
    grid:          maybe *Prism.DebugDraw.Grid        // Grid the debug drawing emits each frame.
    views:         DebugViews     // Bounds, normals, wireframe and frame rate over the scene.
    load:          Viewer.BackgroundLoad!{LoadedModel}
    services:      Viewer.HostServices
    failure:       Viewer.FailureDiagnostic
    camera:        Prism.OrbitCamera
    initialCamera: Prism.OrbitCamera
    cameraMode:    CameraMode
    cursorGeometry: CursorGeometry
    orbitPivot:    Math.Vector3
    flyVelocity:   Math.Vector3
    navigationClock: Time.Stopwatch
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
    gesture:       MouseGesture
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
            .initialCamera   = .camera
            .orbitPreview    = Env.hasArgument("--orbit-preview")
            .dragPreview     = .orbitPreview and Env.hasArgument("--drag-preview")
            .profilePreview  = .orbitPreview and Env.hasArgument("--profile-preview")
            .registerAction!{ModelCommands}()
            for option in ModelCommands.Switches
            {
                let wording = switchWording(option)
                if wording.key != .None
                {
                    .registerKeyShortcut(.None, wording.key, wording.bindId)
                }
            }

            let size = themeActionButtonSize(.themeMetrics())
            let menu = themeDropDownButtonWidth(.themeMetrics())
            .info = host.createInfoGroup(2 * size + 2 * menu)
            .info.owner = result
            .createReadingCommand(ModelCommands.Recenter, size)
            .cameraButton = .createReadingCommand(ModelCommands.Navigation, menu, opensSheet: true)
            .createReadingCommand(ModelCommands.Grid, size)
            .optionsButton = .createReadingCommand(ModelCommands.Options, menu, opensSheet: true)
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

        result.views.attach(debug)
        result.load.start(host.fileName(), ref loadScene, result)
        return result
    }

    // Asks the background import to stop; true once the worker has let go of the view.
    mtd retire()->bool => .load.retire()

    // Hands the imported scene to the render thread and frames it.
    mtd showScene(model: #move LoadedModel)
    {
        let scene = ref model.scene
        .cursorGeometry = #move model.cursorGeometry
        .preparing = true
        .preparedAt = Time.monotonicMilliseconds()
        .activityLog.post(texts().log_PreparingModel, .preparedAt)
        .nodeCount     = scene.nodes.count
        .meshCount     = scene.meshes.count
        .triangleCount = scene.triangleCount()
        .hasSceneLights = not scene.lights.isEmpty()
        .authoredView = .camera.fitScene(scene)
        .initialCamera = .camera
        .orbitPivot = .camera.target
        .orbitClock.reset()
        .sceneRadius = .camera.sceneRadius
        .views.build(scene, .sceneRadius, .settings)
        .prepareAnimation(scene)
        .view!.setRenderSettings(.frameSettings())
        .view.setScene(#move model.scene)
        .stale = true
        .invalidate()
    }

    // Returns the line the host shows about this file.
    mtd identity()->String => Format.toString(texts().ui_Identity, .triangleCount, .meshCount, .nodeCount)

    private mtd frameSettings()->Prism.RenderSettings
    {
        if not .orbitPreview
        {
            return renderSettings(ref .settings, .hasSceneLights, .renderMode(), .renderView())
        }

        var result = renderSettings(ref .settings, .hasSceneLights, .Raster, .previewScreen)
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
        .views.show(.settings)
        .updateFrameTiming(width, height)
        .updateDebugDisplay(density)
        .view!.setRenderSettings(.frameSettings())
        let camera = .frameCamera()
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

    // The renderer may still be busy with its first frame, so the interface paints the log, as
    // the debug display would: the newest line at the bottom right, on bands that touch.
    private mtd paintActivity(painter: *Painter)
    {
        var lines: Array!{DebugDisplayLine}
        .activityLog.collect(ref lines, Time.monotonicMilliseconds())
        if lines.isEmpty()
        {
            return
        }

        let style = DebugDisplayStyle{}
        let font   = .theme().createDefaultFontFs(cast(u32, style.size))
        let height = font.height + style.padding.y * 2
        let rect   = .clientRect()
        var y      = rect.bottom() - style.margin - height
        for index in reversed(lines.count)
        {
            let line = lines[index]
            let band = Painter.measureString(line.text, font).width + style.padding.x * 2
            var ink  = style
            if not line.fresh
            {
                ink.ink = style.softInk
            }

            paintDebugBand(painter, rect.right() - style.margin - band, y, band, line.text, font, ink)
            y -= height
        }
    }

    mtd updateFrameTiming(width, height: u32)
    {
        let showTiming = .settings.shows(.FrameRate)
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
        if not .settings.debugDisplayVisible
        {
            return
        }

        let labels = .debugLabels()
        .views.display.setLayout(DebugDisplayStyle{}.scaled(density), labels.toSlice())
    }

    // Returns the states the view is in, the camera mode first, then each inspection drawing
    // and the animation, in the order the debug page lists them.
    mtd debugLabels()->Array!{DebugLabel}
    {
        let strings = texts()
        var result: #returntype
        result.add({String.from(cameraModeLabel(.cameraMode)), false})
        if .settings.wireframeVisible
        {
            result.add({String.from(strings.mode_Wireframe), true})
        }

        if .settings.normalsVisible
        {
            result.add({String.from(strings.ui_Normals), true})
        }

        if .settings.boundsVisible
        {
            result.add({String.from(strings.mode_Bounds), true})
        }

        if .player.clip != Prism.NoAnimation
        {
            result.add({String.from(.isAnimationPlaying() ? strings.ui_Animation : strings.mode_Paused), true})
        }

        return result
    }

    // Draws the frame statistics over the presented image in either render mode, as the debug
    // display draws its lines.
    mtd paintTiming(painter: *Painter)
    {
        let style = DebugDisplayStyle{}
        let font  = .theme().createDefaultFontFs(cast(u32, style.size))
        let band  = Painter.measureString(.timing, font).width + style.padding.x * 2
        let y     = .clientRect().bottom() - style.margin - font.height - style.padding.y * 2
        paintDebugBand(painter, style.margin, y, band, .timing, font, style)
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

    // Returns the grid the render thread draws: the view settings, with a cell that
    // follows the scene when none is chosen.
    mtd gridSettings()->Prism.DebugDraw.GridSettings
    {
        var result: #returntype
        result.visible    = .canShowGrid() and .settings.isOn(.Grid)
        result.cellSize   = .gridCellSize()
        result.majorEvery = Math.max(.settings.gridMajorEvery, 2)
        return result
    }

    // Returns the size of a minor cell: the chosen one, or the power of ten that cuts the
    // scene radius into about ten cells.
    mtd gridCellSize()->f32
    {
        if .settings.gridCellSize > 0
        {
            return .settings.gridCellSize
        }

        let radius = Math.max(.sceneRadius, 1e-3)
        return cast(f32, Math.pow(10.0, Math.floor(Math.log10(cast(f64, radius) * 0.2))))
    }

    // Moves the cell size `step` entries along the 1-2-5 series, where the first entry follows the scene.
    mtd stepGridCellSize(step: s32)
    {
        let index = cast(s32, nearestStep(CellSizes, .settings.gridCellSize)) + step
        .settings.gridCellSize = CellSizes[Math.clamp(index, 0, cast(s32, CellSizes.count) - 1)]
        .gridChanged()
    }

    // Moves the number of cells per major cell `step` entries along the offered counts.
    mtd stepGridMajor(step: s32)
    {
        let index = cast(s32, nearestStep(MajorSteps, .settings.gridMajorEvery)) + step
        .settings.gridMajorEvery = MajorSteps[Math.clamp(index, 0, cast(s32, MajorSteps.count) - 1)]
        .gridChanged()
    }

    mtd gridChanged()
    {
        .grid?.set(.gridSettings())
        .info.updateCommandState()
        .stale = true
        .invalidate()
    }

    mtd canShowGrid()->bool => .renderMode() == .Raster and .settings.debugDisplayVisible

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
        if not .hasFocus() or .load.isPending()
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
        let keyboard = ref .app().keyboard
        let modifiers = keyboard.pressedModifiers()
        let orbit = modifiers == .Shift
        if orbit
        {
            let yaw   = cast(f32, keyboard.isKeyPressed(.Left)) - cast(f32, keyboard.isKeyPressed(.Right))
            let pitch = cast(f32, keyboard.isKeyPressed(.Up)) - cast(f32, keyboard.isKeyPressed(.Down))
            if yaw != 0 or pitch != 0
            {
                let degrees = 75 * seconds
                .rotateAroundPivot(Angle.fromDegrees(yaw * degrees), Angle.fromDegrees(pitch * degrees))
                return
            }
        }

        let axes = cameraAxes(ref .camera)
        var direction: Math.Vector3
        if modifiers == .None or orbit
        {
            if keyboard.isKeyPressed(.W) or keyboard.isKeyPressed(.Z) or (not orbit and keyboard.isKeyPressed(.Up)) { direction -= axes.back }
            if keyboard.isKeyPressed(.S) or (not orbit and keyboard.isKeyPressed(.Down)) { direction += axes.back }
            if keyboard.isKeyPressed(.D) or (not orbit and keyboard.isKeyPressed(.Right)) { direction += axes.right }
            if keyboard.isKeyPressed(.A) or keyboard.isKeyPressed(.Q) or (not orbit and keyboard.isKeyPressed(.Left)) { direction -= axes.right }
            if keyboard.isKeyPressed(.Space) or keyboard.isKeyPressed(.PageUp) { direction.y += 1 }
            if keyboard.isKeyPressed(.C) or keyboard.isKeyPressed(.PageDown) { direction.y -= 1 }
        }

        let speed = Math.max(.sceneRadius * 0.3, 0.001)
        if direction.lengthSquared() < 1e-6 and .flyVelocity.lengthSquared() < speed * speed * 1e-6
        {
            .flyVelocity = {}
            return
        }

        let desired = direction.normalizedOrZero() * speed * (orbit ? 3 : 1)
        // Integrate the exponential change in speed over the whole frame, including when braking.
        let response = 12_f32
        let decay = Math.exp(-response * seconds)
        let difference = .flyVelocity - desired
        .translateCamera(desired * seconds + difference * ((1 - decay) / response))
        .flyVelocity = desired + difference * decay
    }

    mtd invalidateCamera()
    {
        .stale = true
        .invalidate()
    }

    mtd translateCamera(delta: Math.Vector3)
    {
        .camera.target += delta
        .orbitPivot += delta
        .invalidateCamera()
    }

    mtd rotateAroundPivot(yaw, pitch: Angle)
    {
        // Keep the pivot at the same place in the viewport, including off-center pivots.
        .flyVelocity = {}
        let before = cameraAxes(ref .camera)
        let offset = .camera.position() - .orbitPivot
        .camera.orbit(yaw, pitch)
        let after = cameraAxes(ref .camera)
        let eye = .orbitPivot + after.right * offset.dot(before.right) +
                                after.up * offset.dot(before.up) +
                                after.back * offset.dot(before.back)
        .camera.target = eye - after.back * .camera.distance
        .invalidateCamera()
    }

    mtd turnCamera(delta: Math.Point)
    {
        let yaw = Angle.fromDegrees(-delta.x * DragDegreesPerPixel)
        let pitch = Angle.fromDegrees(delta.y * DragDegreesPerPixel)
        switch .gesture
        {
        case .Orbit:
            .rotateAroundPivot(yaw, pitch)

        case .Look:
            let eye = .camera.position()
            .camera.orbit(yaw, pitch)
            .camera.target += eye - .camera.position()
            .orbitPivot = .camera.target
            .invalidateCamera()

        case .Pan:
            let axes = cameraAxes(ref .camera)
            let depth = Math.max((.camera.position() - .orbitPivot).dot(axes.back), .sceneRadius * 0.05)
            let units = .unitsPerPixel(depth)
            .translateCamera((axes.up * delta.y - axes.right * delta.x) * units)

        case .None:
            break
        }
    }

    private mtd unitsPerPixel(depth: f32)->f32
    {
        return depth * 2 * Math.tan(.camera.verticalFov.radians * 0.5) / Math.max(.clientRect().height, 1)
    }

    mtd cursorPivot(position: Math.Point)->Math.Vector3
    {
        let rect = .clientRect()
        let axes = cameraAxes(ref .camera)
        let units = .unitsPerPixel(1)
        let direction = -axes.back + axes.right * ((position.x - rect.horzCenter()) * units) +
                                    axes.up * ((rect.vertCenter() - position.y) * units)
        let ray = Geometry.Ray3{.camera.position(), direction}
        let clip = .frameCamera().depthRange()
        let hit = .cursorGeometry.hitDistance(ray, clip.nearPlane, clip.farPlane)
        if hit < clip.farPlane
        {
            return ray.pointAt(hit)
        }

        let depth = Math.max((ray.origin - .orbitPivot).dot(axes.back), .sceneRadius * 0.05)
        return ray.pointAt(depth)
    }

    mtd zoomCamera(position: Math.Point, delta: f32)
    {
        if .cameraMode == .Fly
        {
            .translateCamera(-cameraAxes(ref .camera).back * (.sceneRadius * 0.06 * delta))
            return
        }

        .orbitPivot = .cursorPivot(position)
        let eye = .camera.position()
        let distance = .camera.distance
        .camera.dolly(Math.pow(WheelDolly, delta))
        let zoomedEye = .orbitPivot + (eye - .orbitPivot) * (.camera.distance / distance)
        .camera.target += zoomedEye - .camera.position()
        .invalidateCamera()
    }

    mtd frameCamera()->Prism.OrbitCamera
    {
        if .orbitPreview
        {
            return previewCamera(.camera, .orbitClock.elapsedMilliseconds(), .authoredView, .dragPreview)
        }

        // Both pointer modes and keyboard navigation can bring the camera close to a surface.
        var result = .camera
        let eye = result.position()
        let travel = (eye - .initialCamera.position()).length()
        let reach = .initialCamera.depthRange().farPlane + travel
        result.distance = Math.min(result.distance, .sceneRadius * 0.25)
        result.target += eye - result.position()
        result.sceneRadius = reach * 0.5

        return result
    }

    #[Swag.Discardable]
    mtd createReadingCommand(id: WndId, width: f32, opensSheet = false)->*IconButton
    {
        let height = themeActionButtonSize(.themeMetrics())
        with let button = IconButton.create(.info, {}, {0, 0, width, height}, id, flags: .IconOnly | .CenterContent)
        {
            .dockStyle = .Left
            .maxSize.y = height
            if opensSheet
            {
                .setArrowPosition(.RightUpward)
            }
        }

        return button
    }

    mtd showMouseNavigation()
    {
        let sheet = OptionSheet.View.create(.cameraButton, func|view = me|(page) { view.describeCameraOptions(page) }, owner: me)
        sheet.afterChoice = .Close
        sheet.doModal(.cameraButton, autoDestroy: true)
        .setFocus()
    }

    mtd resetCamera()
    {
        .stopNavigation()
        .camera = .initialCamera
        .orbitPivot = .camera.target
        .gridChanged()
    }

    mtd resetOptions()
    {
        .settings = {}
        .setCameraMode(.Orbit)
        .resetCamera()
        .resetAnimation()
        .views.show(.settings)
        .nextTimingAt = 0
        .timing.clear()
    }

    mtd setCameraMode(mode: CameraMode)
    {
        if .cameraMode != mode
        {
            .stopNavigation()
            .cameraMode = mode
            .gridChanged()
        }
    }

    mtd describeCameraOptions(page: *OptionSheet.Page)
    {
        let strings = texts()
        for id in ModelCommands.CameraModes
        {
            let state = .sendComputeCommandStateEvent(id)
            let detail = id == ModelCommands.CursorOrbit ? strings.ui_OrbitCameraDetail : strings.ui_FlyCameraDetail
            page.addChoice(state.name, state.checked, func|view = me, id|() { view.sendCommandEvent(id) },
                           detail: detail, icon: state.icon)
        }

        page.addHeading(strings.ui_KeyboardNavigation)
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
            if evt is KeyEvent as key where view.applyLightingShortcut(key) or view.applySwitchShortcut(key)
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

        page.addCommand(ModelCommands.Reset, me)
    }

    // Fills the page `option` of the options sheet.
    mtd describePage(page: *OptionSheet.Page, option: OptionsPage)
    {
        switch option
        {
        case .RenderMode:   .describeRenderViews(page)
        case .Light:        .describeLightOptions(page)
        case .Camera:       .describeCameraOptions(page)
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
            let view = .renderView()
            return String.from(view == .None ? strings.ui_Shaded : renderViewLabel(view))

        case .Light:
            return String.from(lightingLabel(.lightingMode()))

        case .Camera:
            return String.from(cameraModeLabel(.cameraMode))

        case .Display:
            return String.from(.settings.shows(.FrameRate) ? strings.ui_FrameRate : "")

        case .Grid:
            return .settings.shows(.Grid) ? .gridCellText() : String.from(strings.ui_Off)

        case .Performance:
            let mode = .renderMode()
            return String.from(mode == .Raster ? .qualityLabel(.settings.quality) : renderEngineLabel(mode))

        case .Animation:
            return .clipLabel(.player.clip)

        case .Debug:
            if not .settings.debugDisplayVisible
            {
                return String.from(strings.ui_Off)
            }

            if .settings.renderDebugView != .None
            {
                return String.from(renderDebugLabel(.settings.renderDebugView))
            }

            var count: u32
            var last:  ViewSwitch
            for each in DisplaySwitches where pageOf(each) == option and .settings.shows(each)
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
        return .settings.renderMode == .PathTraced and .canPathTrace() ? .PathTraced : .Raster
    }

    mtd canPathTrace()->bool => .view and .view.supportsPathTracing()

    mtd canShowRenderView(view: Prism.ScreenSpaceDebugView)->bool
    {
        return view == .None or (.view and .view.supportsScreenSpaceLighting())
    }

    mtd renderView()->Prism.ScreenSpaceDebugView
    {
        let view = .settings.displayView
        return .renderMode() == .Raster and not .showsNeutralLighting() and .canShowRenderView(view) ? view : .None
    }

    mtd showsNeutralLighting()->bool
    {
        return .renderMode() == .Raster and .settings.neutralLighting and .settings.displayView == .None
    }

    mtd describeRenderViews(page: *OptionSheet.Page)
    {
        let selected = .renderView()
        for entry in RenderViews where not entry.neutral
        {
            let view      = entry.view
            let available = .canShowRenderView(view)
            page.addChoice(view == .None ? texts().ui_Shaded : renderViewLabel(view),
                           selected == view,
                           func|owner = me, view|() { owner.setRenderView(view, owner.showsNeutralLighting() and view == .None) },
                           detail: available ? null : texts().ui_GraphicsUnavailable,
                           disabled: not available)
        }
    }

    mtd setRenderView(view: Prism.ScreenSpaceDebugView, neutral = false)
    {
        if not .canShowRenderView(view) or (.renderView() == view and .showsNeutralLighting() == neutral)
        {
            return
        }

        .settings.displayView = view
        .settings.neutralLighting = neutral
        .settings.renderMode = .Raster
        .nextTimingAt = 0
        .timing.clear()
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
        if mode == .settings.renderMode or (mode == .PathTraced and not .canPathTrace())
        {
            return
        }

        .settings.renderMode = mode
        if mode == .PathTraced
        {
            .settings.displayView = .None
            .settings.neutralLighting = false
        }

        .nextTimingAt = 0
        .timing.clear()
        .gridChanged()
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
                               quality == .settings.quality,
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
                     renderDebugLabel(.settings.renderDebugView),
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
                           .settings.renderDebugView == mode,
                           func|view = me, mode|() { view.setRenderDebugView(mode) },
                           detail: detail)
        }
    }

    mtd setRenderDebugView(mode: Prism.ProbeDebugView)
    {
        .settings.renderDebugView = mode
        if mode != .None
        {
            .settings.debugDisplayVisible = true
        }

        .gridChanged()
    }

    // Chooses a Prism render-quality preset and draws the scene again.
    mtd setQuality(quality: Prism.RenderQuality)
    {
        .settings.quality = quality
        .gridChanged()
    }

    // Returns the size of a grid cell as the options write it.
    mtd gridCellText()->String
    {
        if .settings.gridCellSize > 0
        {
            return Format.toString("%", .gridCellSize())
        }

        return String.from(texts().ui_GridCellAuto)
    }

    mtd lightingMode()->LightingMode
    {
        if .showsNeutralLighting()
        {
            return .Neutral
        }

        return .settings.solarSky ? .Daylight : .Scene
    }

    mtd setLightingMode(mode: LightingMode)
    {
        switch mode
        {
        case .Daylight: .setSolarTime(.settings.solarMinute)
        case .Scene:    .restoreSceneLighting()
        case .Neutral:  .setRenderView(.None, neutral: true)
        }
    }

    mtd describeLightingModes(page: *OptionSheet.Page)
    {
        let strings = texts()
        for mode in LightingModes
        {
            var detail: string
            switch mode
            {
            case .Daylight: detail = strings.ui_DaylightDetail
            case .Scene:    detail = strings.ui_SceneLightingDetail
            case .Neutral:  detail = strings.ui_NeutralLightingDetail
            }

            page.addChoice(lightingLabel(mode), mode == .lightingMode(),
                           func|view = me, mode|() { view.setLightingMode(mode) }, detail: detail)
        }
    }

    // Adds only the controls that affect the chosen lighting.
    mtd describeLightOptions(page: *OptionSheet.Page)
    {
        let strings  = texts()
        let stops    = .settings.exposureStops
        let rotation = .settings.environmentRotation
        let minute   = .settings.solarMinute
        let mode     = .lightingMode()
        page.addLink(strings.ui_LightingMode, lightingLabel(mode), func|view = me|(opened) { view.describeLightingModes(opened) })
        if mode == .Neutral
        {
            return
        }

        if mode == .Daylight
        {
            page.addStepper(strings.ui_SolarTime, solarTimeText(minute),
                            func|view = me|(step) { view.stepSolarTime(step) }, minute > SolarTimeStart, minute < SolarTimeEnd)
        }

        page.addStepper(strings.ui_Exposure,
                        exposureText(stops),
                        func|view = me|(step) { view.stepExposure(step) },
                        stops > -ExposureMax,
                        stops < ExposureMax)
        if mode == .Scene
        {
            .addSwitchRow(page, .EnvironmentBackground)
            page.addStepper(strings.ui_EnvironmentRotation, Format.toString(strings.ui_Degrees, rotation), func|view = me|(step) { view.stepEnvironmentRotation(step) })
        }
    }

    // Adds the grid with its cell and major cell to the options.
    mtd describeGridOptions(page: *OptionSheet.Page)
    {
        let strings   = texts()
        let cellStep  = cast(s32, nearestStep(CellSizes, .settings.gridCellSize))
        let majorStep = cast(s32, nearestStep(MajorSteps, .settings.gridMajorEvery))
        .addSwitchRows(page, .Grid)
        page.addStepper(strings.ui_GridCellSize, .gridCellText(), func|view = me|(step) { view.stepGridCellSize(step) }, cellStep > 0, cellStep + 1 < CellSizes.count)
        page.addStepper(strings.ui_GridMajorEvery,
                        Format.toString("%", .settings.gridMajorEvery),
                        func|view = me|(step) { view.stepGridMajor(step) },
                        majorStep > 0,
                        majorStep + 1 < MajorSteps.count)
    }

    // Adds the toggle of `option` to the options.
    mtd addSwitchRow(page: *OptionSheet.Page, option: ViewSwitch)
    {
        let id = switchWording(option).bindId
        let state = .sendComputeCommandStateEvent(id)
        page.addToggle(state.name, state.checked, func|view = me, id|(_) { view.sendCommandEvent(id) },
                       disabled: state.disabled, icon: state.icon, shortcut: state.shortcut)
    }

    // Turns `option` on or off, and draws the scene again.
    mtd setSwitch(option: ViewSwitch, on: bool)
    {
        .settings.setOn(option, on)
        .views.show(.settings)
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
        if .settings.solarSky and .settings.solarMinute == time and not .settings.neutralLighting
        {
            return
        }

        .settings.solarSky        = true
        .settings.solarMinute     = time
        .settings.neutralLighting = false
        .gridChanged()
    }

    mtd restoreSceneLighting()
    {
        .settings.solarSky = false
        .settings.neutralLighting = false
        .gridChanged()
    }

    mtd stepSolarTime(step: s32)
    {
        let minute = .settings.solarMinute
        .setSolarTime(.settings.solarSky ? minute + step * SolarTimeStep : minute)
    }

    // Gives the lens every option, in the order of the options sheet: a switch reads as the
    // command that flips it, a stepper as one command each way.
    mtd describeLens(entries: *Viewer.LensEntries)
    {
        let strings = texts()
        let stops   = .settings.exposureStops
        for id in [ModelCommands.Options, ModelCommands.Reset, ModelCommands.Recenter, ModelCommands.Navigation]
        {
            entries.addCommand(id, me)
        }

        for id in ModelCommands.CameraModes
        {
            entries.addCommand(id, me)
        }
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
        let minute = .settings.solarMinute
        let lighting = .lightingMode()
        if lighting != .Daylight
        {
            entries.add(strings.cmd_EnableSolarSky, .Appearance, func|view = me|() { view.setLightingMode(.Daylight) }, bindId: "scope.model.enableSolarSky")
        }
        if lighting != .Scene
        {
            entries.add(strings.cmd_RestoreSceneLighting, .Appearance, func|view = me|() { view.setLightingMode(.Scene) }, bindId: "scope.model.restoreSceneLighting")
        }
        if lighting == .Scene
        {
            entries.addCommand(switchWording(.EnvironmentBackground).bindId, me)
            entries.add(strings.cmd_TurnEnvironmentLeft, .Undo, func|view = me|() { view.stepEnvironmentRotation(1) }, bindId: "scope.model.environmentLeft")
            entries.add(strings.cmd_TurnEnvironmentRight, .Redo, func|view = me|() { view.stepEnvironmentRotation(-1) }, bindId: "scope.model.environmentRight")
        }
        else if lighting == .Daylight
        {
            entries.add(strings.cmd_EarlierSolarTime, .Minus, func|view = me|() { view.stepSolarTime(-1) }, disabled: minute <= SolarTimeStart, bindId: "scope.model.earlierSolarTime")
            entries.add(strings.cmd_LaterSolarTime, .Plus, func|view = me|() { view.stepSolarTime(1) }, disabled: minute >= SolarTimeEnd, bindId: "scope.model.laterSolarTime")
        }
        if lighting != .Neutral
        {
            entries.add(strings.cmd_IncreaseExposure, .Plus, func|view = me|() { view.stepExposure(1) }, disabled: stops >= ExposureMax, bindId: "scope.model.exposureUp")
            entries.add(strings.cmd_DecreaseExposure, .Minus, func|view = me|() { view.stepExposure(-1) }, disabled: stops <= -ExposureMax, bindId: "scope.model.exposureDown")
        }
        entries.addCommand(switchWording(.DebugDisplay).bindId, me)
        for option in DisplaySwitches
        {
            entries.addCommand(switchWording(option).bindId, me)
        }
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

        var model: LoadedModel
        .failure = .load.finishDiagnostic(ref model)
        if .failure.kind != .None
        {
            .services.failed(me, ref .failure)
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
        if .framesRegistered and .isVisible() and .surface and not .surface.isMinimized and
           (not .surface.isHidden or not .app().renderer.needsNativeWindow())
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

        let texture = .sharedSlot ? .sharedTextures[.sharedSlot - 1] : .texture
        if texture.isValid()
        {
            // Until the frame of a new size arrives, the previous one is stretched over the window.
            evt.paintContext.painter.drawTexture(.clientRect(), texture)
            if .settings.frameRateVisible and not .timing.isEmpty()
            {
                .paintTiming(evt.paintContext.painter)
            }
        }

        .paintActivity(evt.paintContext.painter)
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = .applyLightingShortcut(evt) or .applySwitchShortcut(evt)
        if evt.accepted
        {
            return
        }

        if evt.kind == .Pressed and not .load.isPending() and (evt.modifiers == .None or evt.modifiers == .Shift)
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
        if .load.isPending()
        {
            evt.accepted = false
            return
        }

        let position = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Pressed where .gesture == .None and (evt.button == .Left or evt.button == .Middle):
            .setFocus()
            .captureMouse()
            .dragOrigin = position
            if evt.button == .Middle
            {
                .gesture = .Pan
            }
            else if evt.modifiers.has(.Shift)
            {
                .gesture = .Orbit
            }
            else if .cameraMode == .Orbit
            {
                .orbitPivot = .cursorPivot(position)
                .gesture = .Orbit
            }
            else
            {
                .gesture = .Look
            }

            if .gesture == .Orbit
            {
                .flyVelocity = {}
            }

        case .Released where .gesture != .None and evt.button == (.gesture == .Pan ? .Middle : .Left):
            .releaseMouse()
            .gesture = .None

        case .Move where .gesture != .None:
            let delta = position - .dragOrigin
            .dragOrigin = position
            .turnCamera(delta)

        case .Wheel where evt.delta.y != 0:
            .zoomCamera(position, evt.delta.y)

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
    mtd prepareAnimation(scene: *const Prism.Scene)
    {
        .clipNames.clear()
        .clipDurations.clear()
        for clip in scene.animations
        {
            .clipNames.add(clip.name)
            .clipDurations.add(clip.duration())
        }

        .resetAnimation()
    }

    mtd resetAnimation()
    {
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
func loadScene(fileName: string)->LoadedModel fail
{
    // Keep the vertex inspection overlays immediately available on small models.
    const InlineSceneBytes = 32 * 1024 * 1024_u64
    let large = (try File.info(fileName)).size > InlineSceneBytes
    var scene = try Prism.Scene.load(fileName, {deferMeshBuffers: large, deferImageFiles: large})
    var geometry = CursorGeometry.build(ref scene)
    return {#move scene, #move geometry}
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
