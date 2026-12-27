#global if #os == Swag.TargetOs.Linux
#global private

using Core, Core.Math, Gui
using Viewers.Model

func modelWindowSymbol!{T}(library: *void, name: string)->T
{
    return cast(T, unwrap Linux.dlsym(library, name.buffer))
}

struct ModelWindowProbe
{
    library:  *void
    drawable: Env.XcbDrawable
    image:    Linux.xcb_get_image_fn
    reply:    Linux.xcb_get_image_reply_fn
    data:     Linux.xcb_get_image_data_fn
    length:   Linux.xcb_get_image_data_length_fn
}

impl ModelWindowProbe
{
    func open(surface: *Surface)->ModelWindowProbe
    {
        let drawable = expect surface.xcbDrawable()
        let library  = unwrap Linux.dlopen("libxcb.so.1".buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
        return {library, drawable, modelWindowSymbol!{Linux.xcb_get_image_fn}(library, "xcb_get_image"),
                modelWindowSymbol!{Linux.xcb_get_image_reply_fn}(library, "xcb_get_image_reply"),
                modelWindowSymbol!{Linux.xcb_get_image_data_fn}(library, "xcb_get_image_data"),
                modelWindowSymbol!{Linux.xcb_get_image_data_length_fn}(library, "xcb_get_image_data_length")}
    }

    // The test cube's orange texture and red base color should cover the middle of the viewport.
    // The theme color must still be visible around the model.
    mtd const showsCube(model: *ModelView)->bool
    {
        let rect   = model.surfaceRect()
        let scale  = model.surface!.dpiScale
        let width  = cast(u16, Math.floor(rect.width * scale))
        let height = cast(u16, Math.floor(rect.height * scale))
        if width < 24 or height < 24
        {
            return false
        }

        let connection = unwrap .drawable.connection
        let image      = .image(connection, 2, .drawable.window, cast(s16, Math.round(rect.x * scale)), cast(s16, Math.round(rect.y * scale)), width, height, 0xFFFFFFFF)
        let reply      = .reply(connection, image, null)
        if not reply
        {
            return false
        }

        defer Linux.free(reply)
        if reply.depth != 32 or .length(reply) != cast(s32, width) * height * 4
        {
            return false
        }

        let bytes   = .data(reply)
        let ground  = model.themeColors().view_Bk
        var corners = 0
        for y in [height / 10, 9 * height / 10]
        {
            for x in [width / 10, 9 * width / 10]
            {
                let offset     = (cast(u32, y) * width + x) * 4
                let difference = Math.abs(cast(s32, bytes[offset + 2]) - ground.r) +
                                 Math.abs(cast(s32, bytes[offset + 1]) - ground.g) +
                                 Math.abs(cast(s32, bytes[offset]) - ground.b)
                corners += difference <= 12 ? 1 : 0
            }
        }

        var colored = 0
        for row in 9
        {
            let y = cast(u32, height) * (row + 6) / 20
            for column in 9
            {
                let x      = cast(u32, width) * (column + 6) / 20
                let offset = (y * width + x) * 4
                let red    = cast(s32, bytes[offset + 2])
                let green  = cast(s32, bytes[offset + 1])
                let blue   = cast(s32, bytes[offset])
                colored += red >= green + 25 and red >= blue + 25 ? 1 : 0
            }
        }

        return corners >= 3 and colored >= 10
    }
}

// Scope keeps the current borrowed frame for painting and returns it when another one arrives.
#[Swag.TestTag("integration.renderer.vulkan.window")]
#test
{
    Swag.require(Env.variable("SWAG_TEST_ISOLATED_X11") == "1", "native GUI integration requires an isolated X11 server")
    let memory = g_ModelMemory
    defer g_ModelMemory = memory
    g_ModelMemory = {}
    g_ModelMemory.settings.neutralLighting       = true
    g_ModelMemory.settings.environmentBackground = false

    let cache = Testing.tempFilePath("scope-borrowed-model-", "")
    expect Directory.create(cache)
    defer catch Directory.delete(cache, recurse: true)
    var app: Application
    app.setStatePath(Path.combine(cache, "scope.scc"))
    registerAppStrings(ref app.resources)
    expect app.useVulkan({validation: true, cacheDirectory: cache}, services: Prism.windowDeviceServices())
    let surface = expect app.createSurface(40, 40, 750, 540, .NoShadow, surfaceId: "scope-borrowed-model")
    let backend = unwrap app.vulkanDevice()
    let window  = ViewerWindow.create(surface.wnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    let file = expect Path.absolute(scopeTestFixturePath("glb/cube.glb"))
    window.openFile(file, remember: false)
    surface.show()

    var probe = ModelWindowProbe.open(surface)
    defer discard Linux.dlclose(probe.library)
    var view: maybe *ModelView
    Threading.waitUntil("Scope presents the imported cube through Vulkan", func|ref app, surface, window, ref probe, ref view|()->bool
    {
        app.runFrame()
        Swag.require(surface.renderFailure.isEmpty(), surface.renderFailure.toString())
        if window.currentView is ModelView as model
        {
            view = model
            Swag.require(model.failure.kind == .None, model.failure.detail.toString())
            return model.borrowedFrame.lease.isValid() and
                   model.paintedFrames != 0 and
                   probe.showsCube(model)
        }

        return false
    })

    let model = unwrap view
    Swag.require(Path.equals(window.currentFile, file) and window.choices[window.activeChoiceIndex].key == "model")
    Swag.require(model.nodeCount == 1 and model.meshCount == 1 and model.triangleCount == 12)
    Swag.require(model.borrowedView and model.borrowedTexture.isValid() and not model.cpuFrames)
    Swag.require(not model.texture.isValid() and not model.sharedSlot)
    Swag.require(app.renderer is Pixel.RenderGpu and app.vulkanDevice() == backend)
    let previous = model.borrowedFrame

    Threading.waitUntil("Scope replaces the painted borrowed frame", func|ref app, model, serial = previous.serial|()->bool
    {
        app.runFrame()
        return model.displayedFrame > serial and model.borrowedFrame.serial == model.displayedFrame
    })
    Swag.require(not model.view!.releaseBorrowedFrame(previous.lease), "the previous frame remained held after being replaced")
    Swag.require(model.borrowedTexture.isValid() and not model.cpuFrames)

    surface.destroy()
    app.runFrame()
    Swag.require(app.surfaces.isEmpty() and app.vulkanDevice() == backend)
    Swag.require(backend.stats().validationMessages == 0 and backend.stats().stateMismatches == 0)
}
