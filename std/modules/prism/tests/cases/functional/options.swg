#global private

using Core, Gui

var g_OptionChanges: u32

// Returns the row of the field `name`.
func optionRow(prop: *Properties, name: string)->*PropertiesItem
{
    for it in prop.items
    {
        let item = unwrap it
        if item.typeValue.name == name
        {
            return item
        }
    }

    Swag.require(false)
    return unwrap prop.items[0]
}

// The options start at the High preset, and choosing another preset sets every setting it governs.
#test
{
    var options: RenderOptions
    let high = RenderOptions.preset(.High)
    Swag.require(options.quality == .High)
    Swag.require(Memory.compare(ref options.render, ref high.render, #sizeof(RenderSettings)) == 0)

    var host: Testing.HeadlessHost
    host.setup(480, 640)
    let prop = Properties.create(ref host.root, {0, 0, 460, 620}, .List)
    prop.addStruct(options, "Prism")

    // The text scale belongs to the host, the settings read on upload say when they apply.
    for it in prop.items
    {
        let item = unwrap it
        Swag.require(item.data != cast(*u8, ref options.hud.scale))
    }

    let emissive = optionRow(prop, "emissiveLights")
    Swag.require(Reflection.hasAttribute(emissive.typeValue, AppliesOnLoad))
    Swag.require(emissive.description.contains("next loaded"))

    options.quality = .Low
    prop.commitItemChange(optionRow(prop, "quality"))
    Swag.require(options.samples == 1)
    Swag.require(not options.screenSpace.occlusion.enabled)

    // A row is at its default while it holds the value of the selected preset.
    let samples = optionRow(prop, "samples")
    Swag.require(options.presetState(samples) == .AtDefault)
    options.samples = 4
    Swag.require(options.presetState(samples) == .Modified)
    Swag.require(options.resetToPreset(samples))
    Swag.require(options.samples == 1)

    // The quality row itself is compared with its declared default.
    Swag.require(options.presetState(optionRow(prop, "quality")) == .Auto)
}

// The options of a view hide the settings its host drives, and reject a path that names none.
#test
{
    var options: ViewOptions
    expect options.hide("solarSky.hour")
    expect options.hide("exposure")
    Swag.require(options.hidden.count == 2)
    requireError(try options.hide("solarSky.minute"))

    var host: Testing.HeadlessHost
    host.setup(480, 640)
    let prop = Properties.create(ref host.root, {0, 0, 460, 620}, .List)
    prop.addStruct(options, "View")

    Swag.require(not optionRow(prop, "hour").line.isVisible())
    Swag.require(optionRow(prop, "atmosphere").line.isVisible())
    Swag.require(optionRow(prop, "toneMapper").line.isVisible())

    // Without a view, nothing is pending and every change reaches the functions given.
    g_OptionChanges = 0
    options.sigChanged.add(func(_: *ViewOptions) { g_OptionChanges += 1 })
    options.headlight = 2
    prop.commitItemChange(optionRow(prop, "headlight"))
    Swag.require(g_OptionChanges == 1)
}

// A group takes the values of its own level and leaves the others at the preset, which clears it when it changes.
#test
{
    let high   = RenderOptions.preset(.High)
    let medium = RenderOptions.preset(.Medium)
    var options: RenderOptions
    Swag.require(not options.groups.isCustom() and options.qualityName() == "High")

    var host: Testing.HeadlessHost
    host.setup(480, 640)
    let prop = Properties.create(ref host.root, {0, 0, 460, 620}, .List)
    prop.addStruct(options, "Prism")
    options.groups.volumetrics = .Medium
    prop.commitItemChange(optionRow(prop, "volumetrics"))
    Swag.require(options.groups.isCustom() and options.qualityName() == "High, custom")
    Swag.require(options.render.volumetricFog.slices == medium.render.volumetricFog.slices)
    Swag.require(options.render.shadows.atlasSize == high.render.shadows.atlasSize)
    Swag.require(options.render.resolution.maxPixels == high.render.resolution.maxPixels)

    // The settings of the group are at their default, which is the one of its level.
    let defaults = options.defaults()
    Swag.require(Memory.compare(ref options.render, ref defaults.render, #sizeof(RenderSettings)) == 0)
    Swag.require(options.presetState(optionRow(prop, "slices")) == .AtDefault)

    options.groups.volumetrics = .Preset
    prop.commitItemChange(optionRow(prop, "volumetrics"))
    Swag.require(Memory.compare(ref options.render, ref high.render, #sizeof(RenderSettings)) == 0)

    options.groups.shadows = .Low
    options.select(.Medium)
    Swag.require(not options.groups.isCustom())
    Swag.require(Memory.compare(ref options.render, ref medium.render, #sizeof(RenderSettings)) == 0)
    Swag.require(options.isGroupEnabled(optionRow(prop, "volumetrics")))
    options.select(.Reference)
    Swag.require(not options.isGroupEnabled(optionRow(prop, "volumetrics")))
}
