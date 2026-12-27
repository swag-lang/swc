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
    Swag.require(options.hud.visible and options.hud.warnings and options.hud.modes)
    Swag.require(not options.hud.memory and not options.hud.resolution and not options.hud.frameRate and not options.hud.log)
    Swag.require(options.quality == .High)
    Swag.require(options.toneMapper == Prism.HighQualitySettings.toneMapper)
    Swag.require(options.autoExposure.localStrength == Prism.HighQualitySettings.autoExposure.localStrength)
    Swag.require(options.globalIllumination.probeSpacing == 0)
    Swag.require(rendererRow(grid, ref options.toneMapper).line.isVisible())
    Swag.require(rendererRow(grid, ref options.autoExposure.localStrength).line.isVisible())
    Swag.require(rendererRow(grid, ref options.autoExposure.lowPercentile).line.isVisible())
    Swag.require(rendererRow(grid, ref options.autoExposure.highPercentile).line.isVisible())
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
    Swag.require(frame.toneMapper == defaults.toneMapper and not frame.solarSky.enabled)
    Swag.require(frame.autoExposure.enabled and frame.autoExposure.localStrength == defaults.autoExposure.localStrength)
    Swag.require(frame.autoExposure.lowPercentile == options.autoExposure.lowPercentile and
                 frame.autoExposure.highPercentile == options.autoExposure.highPercentile)

    options.toneMapper                  = .AgxPunchy
    options.autoExposure.localStrength  = 0.3
    options.autoExposure.lowPercentile  = 0.2
    options.autoExposure.highPercentile = 0.8
    settings.environmentBackground      = true
    settings.solarSky                   = true
    let daylight = Viewers.Model.renderSettings(options.render, ref settings, true, .None)
    Swag.require(daylight.solarSky.enabled and daylight.toneMapper == .AgxPunchy)
    Swag.require(daylight.autoExposure.localStrength == 0.3)
    Swag.require(daylight.autoExposure.lowPercentile == 0.2 and daylight.autoExposure.highPercentile == 0.8)
}

// The built-in HDR fill follows visible directional lighting. A local fixture or a hidden sun
// must not amplify it, and a reader's panorama keeps its own radiance.
#test
{
    using Viewers.Model

    var scene: Prism.Scene
    scene.lights.add(Prism.Light{kind: .Directional, intensity: 150})
    scene.lights.add(Prism.Light{kind: .Directional, intensity: 1000})
    scene.lights.add(Prism.Light{kind: .Point, intensity: 3000})
    scene.nodes.add(Prism.Node{light: 0})
    scene.nodes.add(Prism.Node{visible: false})
    scene.nodes.add(Prism.Node{light: 1})
    scene.nodes.add(Prism.Node{light: 2})
    scene.nodes[1].children.add(2)
    scene.roots.add([0_u32, 1, 3])

    let sun = directionalIlluminance(ref scene)
    Swag.require(Math.abs(sun - 150) < 1e-4)
    var settings: ViewerSettings
    settings.environmentBackground = true
    let fill = renderSettings({}, ref settings, true, .None, sunlight: sun)
    Swag.require(Math.abs(fill.environmentIntensity - 10.5) < 1e-5)
    let custom = renderSettings({}, ref settings, true, .None, customSky: true, sunlight: sun)
    Swag.require(custom.environmentIntensity == 1)

    scene.nodes[0].visible = false
    let indoor = renderSettings({}, ref settings, true, .None, sunlight: directionalIlluminance(ref scene))
    Swag.require(indoor.environmentIntensity == 0.35)
}

// The renderer options are a settings record of the model commands: an option reaches a nested
// setting by its dotted path, through the fields the options embed.
#test
{
    var options:   Prism.RenderOptions
    let arguments: [?] string = ["render.volumetricFog.enabled:", "true", "render.globalIllumination.enabled:", "false", "quality:", "Low"]
    discard expect Commands.parse(ref options, arguments)
    Swag.require(options.volumetricFog.enabled and not options.globalIllumination.enabled)
    Swag.require(options.quality == .Low)
    Swag.require(Utf8.contains(Commands.argumentHelp(Prism.RenderOptions), "render.volumetricFog.density:"))
}
