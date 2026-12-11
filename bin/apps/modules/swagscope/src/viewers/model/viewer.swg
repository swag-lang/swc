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
        .edgeToEdge   = true
        .smokeFixture = "glb/scene.glb"
        .addSelectors(".gltf;.glb")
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

    view:          maybe *Prism.View
    load:          Viewer.BackgroundLoad!{Prism.Scene}
    services:      Viewer.HostServices
    failureReason: String           // Why the import failed, empty while it has not.
    camera:        Prism.OrbitCamera
    texture:       Texture
    poll:          maybe *Timer
    frameWidth:    u32
    frameHeight:   u32
    stale:         bool = true      // Whether the camera or the size changed since the last request.
    dragging:      bool
    dragOrigin:    Math.Point
    nodeCount:     u64
    meshCount:     u64
    triangleCount: u64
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

        with let result = Wnd.create!{ModelView}(host.contentParent(), "scope.model")
        {
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .wndFlags        |= WndFlags.NoFocusRing
            .view            = view
            .services        = host.services()
            .camera.yaw      = Angle.fromDegrees(30)
            .camera.pitch    = Angle.fromDegrees(20)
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
        .camera.fit(scene.bounds())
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
        .view!.request(.camera, width, height, background)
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
}

impl IWnd for ModelView
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopTimer(ref .poll)
        if .texture.isValid()
        {
            .app().renderer.removeTexture(ref .texture)
        }

        if let view = .view
        {
            Prism.View.close(view)
            .view = null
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
        .failureReason = .load.finish(ref scene)
        if not .failureReason.isEmpty()
        {
            .services.failed(me, .failureReason)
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

    mtd impl onTimerEvent(_: *TimerEvent)
    {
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

// Imports a scene file; runs on a background worker.
func loadScene(fileName: string)->Prism.Scene fail => try Prism.Scene.load(fileName)

func createViewer(host: Viewer.Host)
{
    catch
    {
        let view = try ModelView.create(host)
        host.attachView(view)
        host.setLifecycle(Viewer.loadLifecycle(view))
    } as e
    {
        host.reject(Viewer.failureText(e))
    }
}
