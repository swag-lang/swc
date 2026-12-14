#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui

// Returns the first row that edits `data`.
func rendererRow(grid: *PropertiesCtrl, data: *void)->*PropertiesItem
{
    for it in grid.properties.items
    {
        let item = unwrap it
        if item.data == cast(*u8, data)
        {
            return item
        }
    }

    Swag.require(false)
    return unwrap grid.properties.items[0]
}

// The general options list every renderer setting a model opens with, except those the viewer
// drives from its own controls, and the settings read on upload say when they apply.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 720)
    let plugin = Viewers.Model.viewerPlugin()
    Swag.require(plugin.options and plugin.viewOptions and plugin.endViewOptions)

    let defaults = Viewers.Model.g_RendererDefaults.options
    defer Viewers.Model.g_RendererDefaults.options = defaults

    let grid = PropertiesCtrl.create(ref host.root, {0, 0, 620, 700}, flags: .SectionNavigation | .SearchBar)
    plugin.options(grid, plugin.displayName())

    let options = ref Viewers.Model.g_RendererDefaults
    Swag.require(options.quality == .High)
    Swag.require(not rendererRow(grid, ref options.toneMapper).line.isVisible())
    Swag.require(not rendererRow(grid, ref options.solarSky.hour).line.isVisible())
    Swag.require(rendererRow(grid, ref options.solarSky.atmosphere).line.isVisible())
    Swag.require(rendererRow(grid, ref options.samples).line.isVisible())
    let probes = rendererRow(grid, ref options.globalIllumination.probeSpacing)
    Swag.require(probes.line.isVisible() and probes.description.contains("next loaded"))

    // The preset sets every setting it governs; the viewer keeps its own light over them.
    options.quality = .Low
    grid.properties.commitItemChange(rendererRow(grid, ref options.quality))
    Swag.require(options.samples == 1 and not options.shadows.enabled)

    var settings: Viewers.Model.ViewerSettings
    let frame = Viewers.Model.renderSettings(options.render, ref settings, false, .None)
    Swag.require(frame.samples == 1 and not frame.shadows.enabled)
    Swag.require(frame.toneMapper == .AgxPunchy and frame.solarSky.enabled)
}

// The renderer options are a settings record of the model commands: an option reaches a nested
// setting by its dotted path, through the fields the options embed.
#test
{
    var options:   Prism.RenderOptions
    let arguments: [?] string = ["--render.volumetricFog.enabled", "true", "--render.globalIllumination.enabled", "false", "--quality", "Low"]
    discard expect CommandLine.parse(ref options, arguments)
    Swag.require(options.volumetricFog.enabled and not options.globalIllumination.enabled)
    Swag.require(options.quality == .Low)
    Swag.require(Utf8.contains(CommandLine.optionHelp(Prism.RenderOptions), "--render.volumetricFog.density"))
}
