#global if #os == Swag.TargetOs.Linux
#global private

using Core, Core.Math, Gui

struct BorrowedSceneWindow
{
    using wnd: Gui.Wnd
    color:     Pixel.Color
    texture:   Pixel.Texture
}

impl Gui.IWnd for BorrowedSceneWindow
{
    mtd impl onPaint(event: *Gui.PaintEvent)
    {
        let painter = event.paintContext.painter
        if .texture.isValid()
        {
            painter.drawTexture(.clientRect(), .texture)
        }
        else
        {
            painter.fillRect(.clientRect(), .color)
        }
    }
}

func xcbProc!{T}(library: *void, name: string)->T
{
    return cast(T, unwrap Linux.dlsym(library, name.buffer))
}

struct BorrowedWindowProbe
{
    library: *void
    image:   Linux.xcb_get_image_fn
    reply:   Linux.xcb_get_image_reply_fn
    data:    Linux.xcb_get_image_data_fn
    length:  Linux.xcb_get_image_data_length_fn
}

impl BorrowedWindowProbe
{
    func open()->BorrowedWindowProbe
    {
        let library = unwrap Linux.dlopen("libxcb.so.1".buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
        return {library, xcbProc!{Linux.xcb_get_image_fn}(library, "xcb_get_image"),
                xcbProc!{Linux.xcb_get_image_reply_fn}(library, "xcb_get_image_reply"),
                xcbProc!{Linux.xcb_get_image_data_fn}(library, "xcb_get_image_data"),
                xcbProc!{Linux.xcb_get_image_data_length_fn}(library, "xcb_get_image_data_length")}
    }

    mtd const pixel(drawable: Env.XcbDrawable, x, y: s16)->Pixel.Color
    {
        let connection = unwrap drawable.connection
        let image      = .reply(connection, .image(connection, 2, drawable.window, x, y, 1, 1, 0xFFFFFFFF), null)
        if not image
        {
            return {}
        }

        defer Linux.free(image)
        if image.depth != 32 or .length(image) != 4
        {
            return {}
        }

        let bytes = .data(image)
        return Pixel.Color.fromArgb(255, bytes[2], bytes[1], bytes[0])
    }
}

struct WrongOwnerProbe
{
    view:     *Prism.View
    rejected: bool
}

func tryWrongOwner(thread: *const Threading.Thread)
{
    let probe = cast(*WrongOwnerProbe, unwrap thread.userParam)
    var failure: Swag.Error
    discard catch probe.view.drawBorrowedRequest() into failure
    probe.rejected = failure.value() is Errors.BadParameterError
}

// A window paints an actual Prism scene from the application's device, beside another GUI window.
#[Swag.TestTag("integration.renderer.vulkan.window")]
#test
{
    Swag.require(Env.variable("SWAG_TEST_ISOLATED_X11") == "1", "native GUI integration requires an isolated X11 server")
    let cache = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-borrowed-view-%", Guid128.random()))
    defer catch Directory.delete(cache, recurse: true)
    var app: Gui.Application
    expect app.useVulkan({validation: true, cacheDirectory: cache}, services: Prism.windowDeviceServices())
    let first   = expect app.createSurface(40, 40, 240, 160, .NoShadow)
    let second  = expect app.createSurface(370, 40, 260, 180, .NoShadow)
    let backend = unwrap app.vulkanDevice()
    let view    = expect Prism.View.openBorrowed(backend)
    defer Prism.View.close(view)

    var ownership = WrongOwnerProbe{view: view}
    var other: Threading.Thread
    expect other.init(ref tryWrongOwner, ref ownership)
    expect other.start()
    other.wait()
    Swag.require(ownership.rejected)

    let firstView  = Gui.Wnd.create!{BorrowedSceneWindow}(first.wnd)
    let secondView = Gui.Wnd.create!{BorrowedSceneWindow}(second.wnd)
    firstView.color  = Pixel.Argb.Red
    secondView.color = Pixel.Argb.Green
    first.setView(firstView)
    second.setView(secondView)
    first.show()
    second.show()
    var probe = BorrowedWindowProbe.open()
    defer discard Linux.dlclose(probe.library)
    var drawables = {first: expect first.xcbDrawable(), second: expect second.xcbDrawable()}

    var scene = screenCube()
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var settings = cpuRenderSettings()
    settings.headlight       = 1
    settings.shadows.enabled = false
    view.setRenderSettings(settings)
    view.setProfiling(false)
    view.setScene(#move scene)
    let serial = view.request(camera, 260, 180, {0, 0, 1, 1})
    Swag.require(expect view.drawBorrowedRequest(), view.frameFailure())

    var frame: BorrowedViewFrame
    defer
    {
        if frame.lease.isValid()
        {
            app.renderer.removeTexture(ref secondView.texture)
            Swag.require(view.releaseBorrowedFrame(frame.lease, {.Graphics, backend.graphicsSubmitted()}))
        }
    }

    Threading.waitUntil("the GUI paints and presents its borrowed model", func|view, secondView, ref app, ref camera, ref probe, ref drawables, ref frame|()->bool
    {
        discard expect view.drawBorrowedRequest()
        let offered = view.takeBorrowedFrame()
        if offered.lease.isValid()
        {
            if frame.lease.isValid()
            {
                app.renderer.removeTexture(ref secondView.texture)
                let owner = unwrap app.vulkanDevice()
                Swag.require(view.releaseBorrowedFrame(frame.lease, {.Graphics, owner.graphicsSubmitted()}))
            }

            frame = offered
            let renderer = expect cast(*Pixel.RenderGpu, app.renderer)
            secondView.texture = expect renderer.borrowTargetColor(frame.target, bottomUp: true)
            secondView.invalidate()
        }

        app.runFrame()
        let corner = probe.pixel(drawables.second, 12, 12)
        let center = probe.pixel(drawables.second, 130, 90)
        if frame.lease.isValid() and
           probe.pixel(drawables.first, 80, 80).argb == Pixel.Argb.Red and
           corner.argb == Pixel.Argb.Blue and
           center.argb != corner.argb
        {
            return true
        }

        if offered.lease.isValid()
        {
            discard view.request(camera, 260, 180, {0, 0, 1, 1})
        }

        return false
    })
    Swag.require(frame.serial >= serial)
    Swag.require(backend.stats().validationMessages == 0 and backend.stats().stateMismatches == 0)
}
