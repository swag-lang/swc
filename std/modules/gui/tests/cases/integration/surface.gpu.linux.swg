#global if #os == Swag.TargetOs.Linux
#global private

using Core, Pixel

struct VulkanSurfaceView
{
    using wnd: Wnd
    color:     Color
    shared:    Texture
}

impl IWnd for VulkanSurfaceView
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        if .shared.isValid()
        {
            painter.drawTexture(.clientRect(), .shared)
        }
        else
        {
            painter.fillRect(.clientRect(), .color)
        }
    }
}

func matchesVulkanSurfacePixel(drawable: Env.XcbDrawable, x, y: s16, color: Color)->bool
{
    let context    = expect LinuxDesktop.ensure()
    let connection = unwrap drawable.connection
    let image      = context.xcb_get_image_reply(connection, context.xcb_get_image(connection, 2, drawable.window, x, y, 1, 1, 0xFFFFFFFF), null)
    if not image
    {
        return false
    }

    defer Linux.free(image)
    if image.depth != 32 or context.xcb_get_image_data_length(image) != 4
    {
        return false
    }

    let bytes = context.xcb_get_image_data(image)
    return bytes[2] == color.r and bytes[1] == color.g and bytes[0] == color.b
}

#[Swag.TestTag("integration.desktop.vulkan")]
#test
{
    Swag.require(Env.variable("SWAG_TEST_ISOLATED_X11") == "1", "native GUI integration requires an isolated X11 server")
    var app: Application
    expect app.useVulkan({validation: true, shaderFallbacks: false})
    let first  = expect app.createSurface(40, 40, 240, 160, .NoShadow)
    let gpu    = unwrap app.vulkanDevice()
    let second = expect app.createSurface(370, 40, 260, 180, .NoShadow)
    Swag.require(app.vulkanDevice() == gpu)
    let renderer = expect cast(*RenderGpu, app.renderer)
    let device: Gpu.IDevice = gpu
    let target   = expect device.createTarget({width: 64, height: 64, sampled: true})
    defer device.destroyTarget(target)
    var shared = expect renderer.borrowTargetColor(target)
    defer app.renderer.removeTexture(ref shared)
    var commands: Gpu.CommandList
    commands.beginPass(target, {0, 0, 1, 1})
    commands.endPass()
    commands.barrier(Gpu.Barrier.ofTarget(target, .Color, .ColorTarget, .ShaderRead))
    discard expect device.submit({lists: [ref commands]})

    let firstView  = Wnd.create!{VulkanSurfaceView}(first.wnd)
    let secondView = Wnd.create!{VulkanSurfaceView}(second.wnd)
    firstView.color   = Argb.Red
    secondView.shared = shared
    first.setView(firstView)
    second.setView(secondView)
    first.show()
    second.show()

    var firstDrawable  = expect first.xcbDrawable()
    var secondDrawable = expect second.xcbDrawable()
    Swag.require(firstDrawable.window != secondDrawable.window)
    Threading.waitUntil("both Vulkan GUI windows to show their own pixels", func|ref app, first, second, ref firstDrawable, ref secondDrawable|()->bool
    {
        app.runFrame()
        return first.presentedFrame and
               second.presentedFrame and
               matchesVulkanSurfacePixel(firstDrawable, 76, 80, Argb.Red) and
               matchesVulkanSurfacePixel(secondDrawable, 76, 80, Argb.Blue)
    })

    second.destroy()
    app.runFrame()
    Swag.require(app.surfaces.count == 1 and app.vulkanDevice() == gpu)

    firstView.color = Argb.Green
    firstView.invalidate()
    Threading.waitUntil("the surviving Vulkan GUI window to repaint", func|ref app, firstDrawable|()->bool
    {
        app.runFrame()
        return matchesVulkanSurfacePixel(firstDrawable, 76, 80, Argb.Green)
    })

    first.destroy()
    app.runFrame()
    Swag.require(app.surfaces.count == 0)
    Swag.require(gpu.stats().validationMessages == 0 and gpu.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.desktop.vulkan.default")]
#test
{
    Swag.require(Env.variable("SWAG_TEST_ISOLATED_X11") == "1", "native GUI integration requires an isolated X11 server")
    var app: Application
    let surface = expect app.createSurface(40, 40, 240, 160, .NoShadow)
    let gpu     = unwrap app.vulkanDevice()
    Swag.require(app.renderer is RenderGpu)

    let view = Wnd.create!{VulkanSurfaceView}(surface.wnd)
    view.color = Argb.Green
    surface.setView(view)
    surface.show()
    let drawable = expect surface.xcbDrawable()
    Threading.waitUntil("the default Vulkan window to present", func|ref app, surface, drawable|()->bool
    {
        app.runFrame()
        return matchesVulkanSurfacePixel(drawable, 76, 80, Argb.Green) and expect Testing.verifyNativePresentation(surface)
    })

    Swag.require(gpu.stats().draws > 0 and gpu.stats().stateMismatches == 0)

    var cpu:       RenderCpu
    var offscreen: Application
    offscreen.setRenderer(ref cpu)
    let picture = expect offscreen.createSurface(0, 0, 160, 128, .NoShadow)
    Swag.require(offscreen.renderer is RenderCpu and offscreen.vulkanDevice() == null)
    Swag.require(not offscreen.usesNativeWindows() and picture.nativeRenderHandle() == null)
}
