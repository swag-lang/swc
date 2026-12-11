#global internal
#global namespace Viewers.Model

using Core, Core.Math, Gui, Pixel

// Describes the 3D model viewer to the host.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "model"
        .staticName   = "3D Model"
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Model)
        .create       = ref createViewer
        .edgeToEdge   = true
        .smokeFixture = "viewer.glb"
        .addSelectors(".gltf;.glb")
    }

    return result
}

/*
A 3D scene shown as its own picture, after `scope.model`.

The scene is rendered by `Prism` on a thread of its own and the window only shows the frames that
come back. Dragging turns the camera around the scene and the wheel brings it closer.
*/
struct ModelView
{
    using wnd: Wnd

    view:          maybe *Prism.View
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

    func create(host: Viewer.Host)->*ModelView fail
    {
        var scene = try Prism.Scene.load(host.fileName())
        let view  = try Prism.View.open()
        defer #fail Prism.View.close(view)

        with let result = Wnd.create!{ModelView}(host.contentParent(), "scope.model")
        {
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .wndFlags        |= WndFlags.NoFocusRing
            .view            = view
            .nodeCount       = scene.nodes.count
            .meshCount       = scene.meshes.count
            .triangleCount   = scene.triangleCount()
            .camera.yaw      = Angle.fromDegrees(30)
            .camera.pitch    = Angle.fromDegrees(20)
            .camera.fit(scene.bounds())
        }

        view.setScene(#move scene)
        return result
    }

    // Returns the line the host shows about this file.
    mtd identity()->String => Format.toString("% triangles, % meshes, % nodes", .triangleCount, .meshCount, .nodeCount)

    // Asks the render thread for a frame of the current size and camera, and polls until it comes.
    mtd requestFrame()
    {
        let rect = .clientRect()
        if rect.width < 1 or rect.height < 1
        {
            return
        }

        let ground     = .themeColors().view_Bk
        let background = Vector4{ground.r / 255.0, ground.g / 255.0, ground.b / 255.0, 1}
        .view!.request(.camera, cast(u32, rect.width), cast(u32, rect.height), background)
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

func createViewer(host: Viewer.Host)
{
    catch
    {
        let view = try ModelView.create(host)
        host.attachView(view)
        host.setDetails(view.identity())
    } as e
    {
        host.reject(Viewer.failureText(e))
    }
}
