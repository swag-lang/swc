#global private

using Core, Gui

// Renders frames of `view` until the corner of its picture, where only the sky shows, is mostly
// blue or mostly red.
func waitSky(host: *Testing.HeadlessHost, window: *ViewerWindow, view: *Viewers.Model.ModelView, isBlue: bool)
{
    Threading.waitUntil(isBlue ? "the sky of the model to show" : "the chosen sky to show", func|host, window, view, isBlue|()->bool
    {
        host.runFrames(1)
        if view.framesShown and view.texture.isValid()
        {
            let image  = host.render(window)
            let bounds = view.surfaceRect()
            let pixel  = image.pixelColor(cast(s32, bounds.x) + 8, cast(s32, bounds.vertCenter()))
            if isBlue ? cast(u32, pixel.b) > pixel.r + 40_u32 : cast(u32, pixel.r) > pixel.b + 40_u32
            {
                return true
            }
        }

        return false
    })
}

// A model with an environment opens under it. A sky the reader chooses replaces it, and resetting
// the sky brings it back.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let memory = Viewers.Model.g_ModelMemory
    defer Viewers.Model.g_ModelMemory = memory
    var host: Testing.HeadlessHost
    let window  = openFramedViewerWindow(ref host, scopeTestFixturePath("usda/skylight.usda"), false)
    let view    = assume cast(*Viewers.Model.ModelView, window.currentView)
    let strings = Viewers.Model.texts()
    waitSky(ref host, window, view, isBlue: true)
    Swag.require(view.sceneSky.isValid() and view.hasOwnSky() and view.skyName() == strings.ui_ModelSky)

    var red = Pixel.Image.create(8, 4, .RGBF32)
    for row in 4_u64
    {
        let texels = cast([*] Math.Vector3, red.pixels.storage() + row * cast(u64, red.rowStride))
        for column in 8
        {
            texels[column] = {1000, 100, 100}
        }
    }

    let path = Testing.tempFilePath("red-sky-", ".exr")
    expect red.save(path)
    defer discard catch File.delete(path)
    expect view.loadSkyCommand(["file:", path])
    waitSky(ref host, window, view, isBlue: false)
    Swag.require(Path.equals(view.skyPath, path))

    expect view.resetSky()
    waitSky(ref host, window, view, isBlue: true)
    Swag.require(view.skyName() == strings.ui_ModelSky)
}
