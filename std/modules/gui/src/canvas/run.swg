#global public
#global namespace Canvas

using Core

// Window of [[Gui.Canvas.run]].
struct WindowOptions
{
    public
    {
        width:  s32  = 1280     // Width of the window at its opening.
        height: s32  = 720      // Height of the window at its opening.
        view:   ViewOptions     // Options of the view that fills it.
        vulkan: bool = true     // Whether Vulkan presents the window and draws its canvas on the application device.
    }
}

// Opens a window that one fragment shader fills, and returns when it closes.
//
// A Vulkan startup error is reported to the user before the program exits.
//
// This is a whole program:
//
// ```swag
// #import("gui", location: "swag@std")
// #import("gpu", location: "swag@std")
// using Gpu.Canvas
//
// #[Swag.Shader(.Fragment)]
// func rings(frame: Frame, #[Swag.StageInput] at: Canvas.Point)->F32x4
// {
//     let p     = frame.place(at.uv)
//     let light = Swag.sin(Swag.vecLength(p) * 40 - frame.time * 4) * 0.5 + 0.5
//     return [light, light * 0.6, 0.2, 1]
// }
//
// #main { Gui.Canvas.run("Rings", Swag.shaderOf(rings)) }
// ```
func run(title: string, fragment: *const Swag.ShaderCode, options: WindowOptions = {})
{
    var app: Application
    let surface = createCanvasWindow(ref app, title, options)
    surface.setTitle(title)
    let view = View.create(surface.view(), fragment, options.view)
    view.dockStyle = .Center
    view.offerFullScreen()
    surface.view().hookOnEvent = func|view|(_, evt) => view.onWindowKey(evt)
    surface.show()
    app.run()
}

// Opens a window whose images are the steps of `draw`, and returns when it closes.
//
// `draw` makes the images and buffers it needs at its first call, with [[Gpu.Canvas.Context.fitImage]] and
// [[Gpu.Canvas.Context.createBuffer]]; they live until the window closes.
func run(title: string, draw: DrawImage, options: WindowOptions = {})
{
    var app: Application
    let surface = createCanvasWindow(ref app, title, options)
    surface.setTitle(title)
    let view = View.create(surface.view(), draw, options.view)
    view.dockStyle = .Center
    view.offerFullScreen()
    surface.view().hookOnEvent = func|view|(_, evt) => view.onWindowKey(evt)
    surface.show()
    app.run()
}

private func createCanvasWindow(app: *Application, title: string, options: WindowOptions)->*Surface
{
    if options.vulkan
    {
        let services: Gpu.WindowDeviceServicesFactory = func||(_: Gpu.VulkanDeviceOptions)->Gpu.WindowDeviceServices fail
        {
            return {pipelines: openCanvasPipelineStore()}
        }

        expect app.useVulkan(services: services)
    }

    return app.createStartupSurface(100, 100, options.width, options.height, title, vulkan: options.vulkan)
}
