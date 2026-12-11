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
        .edgeToEdge   = true
        .smokeFixture = "glb/scene.glb"
        .addSelectors(".gltf;.glb")
    }

    return result
}

// Display preferences of the 3D model viewer, persisted with the main window.
struct ViewerSettings
{
    #[Properties.Name("Grid")]
    gridVisible: bool
    #[Properties.Name("Grid Cell Size"), Properties.Description("Zero follows the size of the scene.")]
    gridCellSize: f32
    #[Properties.Name("Grid Cells per Major Cell"), Properties.MinMax(2, 100)]
    gridMajorEvery: u32 = 10
    #[Properties.Name("Environment Background"), Properties.Description("Shows the light around the scene instead of the theme color.")]
    environmentBackground: bool
    #[Properties.Name("Exposure"), Properties.Description("Stops above or below the scene's own light."), Properties.MinMax(-6, 6)]
    exposureStops: f32
    #[Properties.Name("Environment Rotation"), Properties.Description("Degrees, counter-clockwise seen from above."), Properties.MinMax(-180, 180)]
    environmentRotation: f32
}

var g_ViewerSettings: ViewerSettings

private func addViewerOptions(grid: *PropertiesCtrl, section: string) => grid.addStruct(g_ViewerSettings, section)

// Sizes a grid cell steps through, a 1-2-5 series; zero follows the scene.
private const CellSizes: [?] f32 = [0, 0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500, 1000]

// Steps of the exposure and environment rotation steppers, and their limits.
private const ExposureStep = 0.5_f32
private const ExposureMax  = 6_f32
private const RotationStep = 15_f32

// Minor cells along the side of a major cell the stepper offers.
private const MajorSteps: [?] u32 = [2, 4, 5, 8, 10, 16, 20, 25, 50, 100]

// Returns how the render thread lights and exposes the frames, from the persisted settings.
private func renderSettings()->Prism.RenderSettings
{
    var result: #returntype
    result.background          = g_ViewerSettings.environmentBackground ? .Environment : .Color
    result.exposure            = Prism.Exposure{}.compensated(g_ViewerSettings.exposureStops)
    result.environmentRotation = Angle.fromDegrees(g_ViewerSettings.environmentRotation)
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
own and the window only shows the frames that come back, at the density of the display. Dragging
turns the camera around the scene and the wheel brings it closer.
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
    load:          Viewer.BackgroundLoad!{Prism.Scene}
    services:      Viewer.HostServices
    failure:       Viewer.FailureDiagnostic
    camera:        Prism.OrbitCamera
    texture:       Texture
    poll:          maybe *Timer
    frameWidth:    u32
    frameHeight:   u32
    stale:         bool = true     // Whether the camera or the size changed since the last request.
    dragging:      bool
    dragOrigin:    Math.Point
    nodeCount:     u64
    meshCount:     u64
    triangleCount: u64
    sceneRadius:   f32  = 1

    // Playback of the scene's clips: the player the render thread poses the scene with, and the
    // clock that advances it.
    clipNames:      Array!{String}
    clipDurations:  Array!{f32}
    player:         Prism.AnimationPlayer
    animationTimer: maybe *Timer
    animationClock: Time.Stopwatch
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
        let view = try Prism.View.open()
        defer #fail Prism.View.close(view)
        let grid = Memory.new!{Prism.DebugDraw.Grid}()
        defer #fail Memory.delete(grid)
        let debug = Memory.new!{Prism.DebugDraw.Overlay}()
        defer #fail Memory.delete(debug)
        debug.addEmitter(grid)
        let overlays: [1] Prism.IRenderOverlay = [debug]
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
            .camera.yaw      = Angle.fromDegrees(30)
            .camera.pitch    = Angle.fromDegrees(20)
            .info            = host.createInfoGroup(Viewer.InfoOptionsWidth)
        }

        with result.optionsButton = Viewer.createInfoOptionsButton(result.info)
        {
            .sigPressed += func|view = result|(_) { view.showOptions() }
        }

        result.load.start(host.fileName(), ref loadScene, result)
        return result
    }

    // Asks the background import to stop; true once the worker has let go of the view.
    mtd retire()->bool => .load.retire()

    // Hands the imported scene to the render thread and frames it.
    mtd showScene(scene: #move Prism.Scene)
    {
        .nodeCount     = scene.nodes.count
        .meshCount     = scene.meshes.count
        .triangleCount = scene.triangleCount()
        .sceneRadius   = scene.bounds().radius()
        .camera.fit(scene.bounds())
        .prepareAnimation(scene)
        .view!.setScene(#move scene)
        .stale = true
        .invalidate()
    }

    // Returns the line the host shows about this file.
    mtd identity()->String => Format.toString(texts().ui_Identity, .triangleCount, .meshCount, .nodeCount)

    // Asks the render thread for a frame of the current size and camera, and polls until it comes.
    mtd requestFrame()
    {
        let rect    = .clientRect()
        let density = .surface ? .surface.dpiScale : 1
        let width   = cast(u32, Math.round(rect.width * density))
        let height  = cast(u32, Math.round(rect.height * density))
        if .load.isPending() or width < 1 or height < 1
        {
            return
        }

        let ground     = .themeColors().view_Bk
        let background = Vector4{ground.r / 255.0, ground.g / 255.0, ground.b / 255.0, 1}
        .grid!.set(.gridSettings())
        .view!.setRenderSettings(renderSettings())
        .view.request(.camera, width, height, background)
        .stale = false
        if not .poll
        {
            .poll = .addTimer(Viewer.BackgroundPollInterval)
        }
    }

    // Uploads the newest rendered frame, if one came back.
    mtd collectFrame()->bool
    {
        let frame = .view!.takeFrame()
        if frame.width == 0
        {
            return false
        }

        if .texture.isValid()
        {
            .app().renderer.removeTexture(ref .texture)
        }

        .texture     = .app().renderer.addImage(frame)
        .frameWidth  = cast(u32, frame.width)
        .frameHeight = cast(u32, frame.height)
        return true
    }

    // Returns the grid the render thread draws: the persisted settings, with a cell that
    // follows the scene when none is chosen.
    mtd gridSettings()->Prism.DebugDraw.GridSettings
    {
        var result: #returntype
        result.visible    = g_ViewerSettings.gridVisible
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

    // Shows or hides the grid and draws the scene again.
    mtd setGridVisible(on: bool)
    {
        g_ViewerSettings.gridVisible = on
        .gridChanged()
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

    // Opens the display options: the grid, its cell and its major cell.
    mtd showOptions()
    {
        let sheet = OptionSheet.View.create(.optionsButton, func|view = me|(page) { view.describeOptions(page) }, owner: me)
        sheet.doModal(.optionsButton, autoDestroy: true)
    }

    mtd describeOptions(page: *OptionSheet.Page)
    {
        let strings   = texts()
        let visible   = g_ViewerSettings.gridVisible
        let cellText  = g_ViewerSettings.gridCellSize > 0 ? Format.toString("%", .gridCellSize()) : Format.toString(strings.ui_GridCellAuto, .gridCellSize())
        let cellStep  = cast(s32, nearestStep(CellSizes, g_ViewerSettings.gridCellSize))
        let majorStep = cast(s32, nearestStep(MajorSteps, g_ViewerSettings.gridMajorEvery))
        page.addToggle(strings.ui_Grid, visible, func|view = me|(on) { view.setGridVisible(on) }, icon: .theme().icon(.Grid, themeRowIconSize(.themeMetrics())))
        page.addStepper(strings.ui_GridCellSize, cellText, func|view = me|(step) { view.stepGridCellSize(step) }, cellStep > 0, cellStep + 1 < CellSizes.count)
        page.addStepper(strings.ui_GridMajorEvery,
                        Format.toString("%", g_ViewerSettings.gridMajorEvery),
                        func|view = me|(step) { view.stepGridMajor(step) },
                        majorStep > 0,
                        majorStep + 1 < MajorSteps.count)
        .describeLightOptions(page)
        .describeAnimationOptions(page)
    }

    // Adds the background, exposure and environment rotation to the options.
    mtd describeLightOptions(page: *OptionSheet.Page)
    {
        let strings  = texts()
        let stops    = g_ViewerSettings.exposureStops
        let rotation = g_ViewerSettings.environmentRotation
        page.addToggle(strings.ui_EnvironmentBackground, g_ViewerSettings.environmentBackground, func|view = me|(on) { view.setEnvironmentBackground(on) })
        page.addStepper(strings.ui_Exposure,
                        Format.toString(stops > 0 ? strings.ui_ExposureRaised : strings.ui_ExposureStops, stops),
                        func|view = me|(step) { view.stepExposure(step) },
                        stops > -ExposureMax,
                        stops < ExposureMax)
        page.addStepper(strings.ui_EnvironmentRotation, Format.toString(strings.ui_Degrees, rotation), func|view = me|(step) { view.stepEnvironmentRotation(step) })
    }

    // Shows the environment or the theme color behind the scene.
    mtd setEnvironmentBackground(on: bool)
    {
        g_ViewerSettings.environmentBackground = on
        .gridChanged()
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

    // Gives the lens the options and the grid.
    mtd describeLens(entries: *Viewer.LensEntries)
    {
        let strings = texts()
        entries.add(appStrings().cmd_Options, .Settings, func|view = me|() { view.showOptions() }, bindId: "scope.model.options")
        entries.add(g_ViewerSettings.gridVisible ? strings.cmd_HideGrid : strings.cmd_ShowGrid,
                    .Grid,
                    func|view = me|() { view.setGridVisible(not g_ViewerSettings.gridVisible) },
                    checked: g_ViewerSettings.gridVisible,
                    defaultKey: {modifiers: .None, key: .G},
                    bindId: "scope.model.grid")
    }
}

impl IWnd for ModelView
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopTimer(ref .poll)
        .stopTimer(ref .animationTimer)
        if .texture.isValid()
        {
            .app().renderer.removeTexture(ref .texture)
        }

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

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if .animationTimer and evt.timer == .animationTimer
        {
            .advanceAnimation()
            return
        }

        if .collectFrame()
        {
            .stopTimer(ref .poll)
            .invalidate()
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        if .stale
        {
            .requestFrame()
        }

        if .texture.isValid()
        {
            // Until the frame of a new size arrives, the previous one is stretched over the window.
            evt.paintContext.painter.drawTexture(.clientRect(), .texture)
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
    // Frames of animation per second the window asks for while a clip plays.
    const AnimationInterval: Time.Duration = 16_ms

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
        }

        .applyAnimation()
    }

    // Hands the player to the render thread, and keeps a clock running while it plays.
    mtd applyAnimation()
    {
        if .player.clip == Prism.NoAnimation
        {
            .view!.setAnimation([])
            .stopTimer(ref .animationTimer)
            return
        }

        let players: [1] Prism.AnimationPlayer = [.player]
        .view!.setAnimation(players)
        .stale = true
        .invalidate()
        if .player.paused
        {
            .stopTimer(ref .animationTimer)
            .animationClock.stop()
            return
        }

        .animationClock.restart()
        if not .animationTimer
        {
            .animationTimer = .addTimer(AnimationInterval)
        }
    }

    // Moves the clip by the time elapsed since the last tick and asks for the new pose.
    mtd advanceAnimation()
    {
        let elapsed = cast(f32, .animationClock.elapsedMicroseconds()) / 1000000
        .animationClock.restart()
        .player.advance(elapsed, .clipDurations[.player.clip])
        let players: [1] Prism.AnimationPlayer = [.player]
        .view!.setAnimation(players)
        .stale = true
        .invalidate()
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
        page.addToggle(strings.ui_Animation, not .player.paused, func|view = me|(on) { view.setAnimationPlaying(on) })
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

// Imports a scene file; runs on a background worker.
func loadScene(fileName: string)->Prism.Scene fail => try Prism.Scene.load(fileName)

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
