#global if #os == Swag.TargetOs.Linux
#global private

using Core, Gpu, Pixel

func canvasWindowPixel(drawable: Env.XcbDrawable, x, y: s16)->Color
{
    let context    = expect LinuxDesktop.ensure()
    let connection = unwrap drawable.connection
    let image      = context.xcb_get_image_reply(connection, context.xcb_get_image(connection, 2, drawable.window, x, y, 1, 1, 0xFFFFFFFF), null)
    if not image
    {
        return {}
    }

    defer Linux.free(image)
    if image.depth != 32 or context.xcb_get_image_data_length(image) != 4
    {
        return {}
    }

    let bytes = context.xcb_get_image_data(image)
    return Color.fromArgb(255, bytes[2], bytes[1], bytes[0])
}

func waitForCanvasWindow(app: *Application, surface: *Surface, view: *Gui.Canvas.View, imageCount: u32)
{
    Threading.waitUntil("the Vulkan window to display the computed Canvas image", func|app, surface, view, imageCount|()->bool
    {
        app.runFrame()
        Swag.require(view.failure.isEmpty(), view.failure)
        if view.images < imageCount or not surface.presentedFrame
        {
            return false
        }

        let drawable = expect surface.xcbDrawable()
        let left     = cast(s16, surface.rc.width / 4)
        let right    = cast(s16, 3 * surface.rc.width / 4)
        let top      = cast(s16, surface.rc.height / 4)
        let bottom   = cast(s16, 3 * surface.rc.height / 4)
        return canvasWindowPixel(drawable, left, top) == Argb.Yellow and
               canvasWindowPixel(drawable, right, top) == Argb.Red and
               canvasWindowPixel(drawable, left, bottom) == Argb.White and
               canvasWindowPixel(drawable, right, bottom) == Argb.Magenta
    })
}

#[Swag.TestTag("integration.desktop.vulkan.canvas")]
#test
{
    Swag.require(Env.variable("SWAG_TEST_ISOLATED_X11") == "1", "native GUI integration requires an isolated X11 server")
    var app: Application
    expect app.useVulkan({validation: true, shaderFallbacks: false})
    let surface = expect app.createSurface(40, 40, 240, 160, .NoShadow)
    let gpu     = unwrap app.vulkanDevice()

    var image:  Gpu.Canvas.Image!{.Rgba16F}
    var buffer: Gpu.Canvas.Buffer!{f32}
    let draw:   Gui.Canvas.DrawImage = func|ref image, ref buffer|(canvas: *Gpu.Canvas.Context) fail
    {
        discard try canvas.fitImage(ref image, 4, 5)
        discard try canvas.fitBuffer(ref buffer, 20)
        try canvas.dispatch(Swag.shaderOf(fillCanvas), CanvasPush{frame: canvas.frame, image: image.texels, buffer: buffer.elements, red: 1}, 4, 5)
        let push = ShownPush{frame: canvas.frame, image: image.sampled, texels: image.constTexels, buffer: buffer.constElements}
        try canvas.draw({fragment: Swag.shaderOf(showCanvas)}, push)
        try canvas.draw({fragment: Swag.shaderOf(addGreen), blend: .Additive}, push)
    }

    let view = Gui.Canvas.View.create(surface.view(), draw)
    view.dockStyle = .Center
    surface.show()
    waitForCanvasWindow(ref app, surface, view, 3)

    Swag.require(view.context.applicationDevice == gpu)
    Swag.require(view.context.vulkan == null and view.context.cpu == null)
    Swag.require(view.context.sampled.isValid() and not view.context.copy.isValid() and view.context.shown == 0)

    let oldTarget = view.context.target
    let oldFrames = view.images
    surface.setPosition({40, 40, 310, 200})
    waitForCanvasWindow(ref app, surface, view, oldFrames + 3)
    Swag.require(view.context.target != oldTarget)
    Swag.require(gpu.stats().draws > 0)

    surface.destroy()
    app.runFrame()
    Swag.require(app.surfaces.count == 0 and app.vulkanDevice() == gpu)
    Swag.require(gpu.stats().validationMessages == 0 and gpu.stats().stateMismatches == 0)
}
