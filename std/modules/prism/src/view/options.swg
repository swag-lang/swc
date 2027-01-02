#global public

using Core, Gui

// The setting values of the `High` quality preset, the defaults of [[Prism.RenderOptions]].
const HighQualitySettings: RenderSettings = #run
{
    var settings: RenderSettings
    settings.setQuality(.High)
    return settings
}

// Every setting of a Prism view that a reader can adjust, for a property grid.
//
// Add it to a [[Gui.Properties]] with [[Gui.Properties.addStruct]]: its rows are grouped by
// subject, the quality preset comes first, and a row is at its default when it holds the value
// of the selected preset. Choosing another preset sets every rendering setting it governs.
// Settings marked [[Prism.AppliesOnLoad]] say so under their name. An application keeps one as
// the defaults of its views, serializes it with its own state, and applies it to a view with
// [[Prism.RenderOptions.applyTo]]. To edit the settings of one view live, use [[Prism.ViewOptions]].
struct RenderOptions
{
    public
    {
        #[Properties.Name("Quality Preset"), Properties.Description("Sets every rendering setting to a preset, each of which can then be adjusted.")]
        quality: RenderQuality = .High

        using render: RenderSettings = HighQualitySettings     // Settings of the renderer.

        #[Properties.Category("Overlay")]
        using hud: ViewHud     // Text the view tells over its frames.
    }
}

impl RenderOptions
{
    // Returns the options of `quality`: its preset, and the default overlay.
    func preset(quality: RenderQuality)->RenderOptions
    {
        var result: RenderOptions
        result.select(quality)
        return result
    }

    // Selects `quality` and sets every rendering setting its preset governs.
    mtd select(quality: RenderQuality)
    {
        .quality = quality
        .render.setQuality(quality)
    }

    // Sets the render settings and the overlay of `view`.
    //
    // The HUD scale is the one given, so that the text keeps its size on a dense display.
    mtd const applyTo(view: *View, hudScale: f32 = 1)
        where ends any DebugDraw.Hud.groups
    {
        view.setRenderSettings(.render)
        view.setQualityName(.quality.displayName())
        var hud = .hud
        hud.scale = hudScale
        view.setHud(hud)
    }

    // Returns the byte range `item` edits in these options, or an invalid range if it edits none.
    internal mtd const offsetOf(item: *PropertiesItem)->struct {offset: u64, size: u64, valid: bool}
    {
        if item.data == null or item.type == null
        {
            return {0, 0, false}
        }

        let base   = cast([*] const u8, ref .quality)
        let at     = cast([*] const u8, item.data)
        let size   = item.type.sizeof
        let offset = at - base
        if offset < 0 or cast(u64, offset) + size > #sizeof(RenderOptions)
        {
            return {0, 0, false}
        }

        return {cast(u64, offset), size, true}
    }

    // Returns the range of `item` when it edits a render setting.
    internal mtd const renderRange(item: *PropertiesItem)->struct {offset: u64, size: u64, valid: bool}
    {
        let range = .offsetOf(item)
        let start = #offsetof(RenderOptions.render)
        if not range.valid or
           range.offset < start or
           range.offset + range.size > start + #sizeof(RenderSettings)
        {
            return {0, 0, false}
        }

        return range
    }

    // Returns how `item` compares with the value the selected preset gives it.
    internal mtd const presetState(item: *PropertiesItem)->PropDefaultState
    {
        let range = .renderRange(item)
        if not range.valid
        {
            return .Auto
        }

        let preset = RenderOptions.preset(.quality)
        let mine   = cast([*] const u8, ref .quality) + range.offset
        let theirs = cast([*] const u8, ref preset.quality) + range.offset
        return Memory.compare(mine, theirs, range.size) == 0 ? .AtDefault : .Modified
    }

    // Writes into `item` the value the selected preset gives it, and returns whether it did.
    internal mtd resetToPreset(item: *PropertiesItem)->bool
    {
        let range = .renderRange(item)
        if not range.valid
        {
            return false
        }

        let preset = RenderOptions.preset(.quality)
        Memory.copy(cast([*] u8, ref .quality) + range.offset, cast([*] const u8, ref preset.quality) + range.offset, range.size)
        return true
    }

    // Applies the preset when `item` is the quality row.
    internal mtd presetChanged(list: *Properties, item: maybe *PropertiesItem)
    {
        if item == null or item.data != cast(*u8, ref .quality)
        {
            return
        }

        .render.setQuality(.quality)
        list.refresh()
    }
}

impl IPropertyNotify for RenderOptions
{
    mtd impl itemHasChanged(list: *Properties, item: maybe *PropertiesItem)
    {
        .presetChanged(list, item)
    }

    mtd impl isItemAtDefault(_: *Properties, item: *PropertiesItem)->PropDefaultState => .presetState(item)

    mtd impl resetItemToDefault(_: *Properties, item: *PropertiesItem)->bool => .resetToPreset(item)
}

// The settings of one [[Prism.View]], edited live in a property grid.
//
// Bind it to a view with [[Prism.ViewOptions.bind]], then add it to a [[Gui.Properties]]: each
// change is handed to the view at once, or to the functions registered on `sigChanged`, which
// let a host compose the settings with its own before it sets them. A setting marked
// [[Prism.AppliesOnLoad]] never reloads the scene: its row tells that the change applies when
// the next scene is loaded, as long as it differs from the setting the shown scene was uploaded
// with. Rows of the screen-space effects are disabled when the device of the view cannot draw
// them. [[Prism.ViewOptions.hide]] removes the rows of settings the host drives itself.
#[Swag.NoCopy]
struct ViewOptions
{
    public
    {
        using options: RenderOptions     // Settings the view renders with.

        #[Properties.Hidden]
        sigChanged: SigArray!{func||(*ViewOptions)}     // Called after each change, instead of setting the view.
    }

    #[Properties.Hidden]
    view: maybe *View

    #[Properties.Hidden]
    hudScale: f32 = 1

    #[Properties.Hidden]
    hidden: Array!{struct {offset: u64, size: u64}}     // Byte ranges of the render settings whose rows are hidden.
}

impl ViewOptions
{
    // Edits the settings of `view`, which start as `options`.
    //
    // The view is borrowed: it must outlive the rows of a grid that edits these options. The HUD
    // of the view keeps `hudScale`, whatever the grid shows.
    mtd bind(view: *View, options: RenderOptions, hudScale: f32 = 1)
        where .view keeps view
    {
        .view     = view
        .options  = options
        .hudScale = hudScale
    }

    // Hides the row of the render setting at `path`, a field of [[Prism.RenderSettings]] such as
    // `exposure` or `solarSky.hour`, and every row under it.
    //
    // A host hides the settings it drives itself, so that a reader does not change a value the
    // host overwrites. Fails when `path` names no field.
    mtd hide(path: string) fail
        where ends .hidden
    {
        var type:   typeinfo = RenderSettings
        var offset: u64      = #offsetof(RenderOptions.render)
        var size:   u64      = #sizeof(RenderSettings)
        for name in Tokenize.split(path, ".")
        {
            let field = Reflection.findField(type, name)
            if field == null
            {
                fail Errors.BadParameterError{Errors.mkString(Format.toString("'%' is not a render setting", path))}
            }

            offset += field.offset
            type   = unwrap field.pointedType()
            size   = type.sizeof
        }

        .hidden.add({offset, size})
    }

    // Registers the commands that read and change these settings on `target`, as
    // [[Core.Commands.addSettings]] does for a record: `<prefix>.get` answers with every setting
    // and `<prefix>.set` changes the ones it names, one `name: value` each, a nested one through its
    // struct (`render.volumetricFog.enabled: true`).
    //
    // A new quality preset sets every setting it governs, so it is changed on its own: a command
    // that gives it with other settings fails and changes nothing. The options are borrowed while the
    // catalog holds them.
    mtd registerCommands(catalog: *Commands.Catalog, target, label: string, prefix: string = "prism.view.render") fail
        where ends catalog
    {
        try Commands.addSettings(catalog, target, label, prefix, ref .options, me, "Render Settings", "Change Render Settings")
    }

    // Hands the current settings to the functions of `sigChanged`, or to the view when there is none.
    mtd apply()
        where ends any DebugDraw.Hud.groups
    {
        if not .sigChanged.isEmpty()
        {
            .sigChanged.call(me)
            return
        }

        if .view
        {
            .options.applyTo(.view, .hudScale)
        }
    }

    // Returns the message of a setting that applies when the next scene is loaded, while its
    // value differs from the one the shown scene was uploaded with.
    internal mtd pendingLoad(item: *PropertiesItem)->PropValidationResult
    {
        if .view == null or
           not Reflection.hasAttribute(item.typeValue, AppliesOnLoad)
        {
            return {}
        }

        let range = .renderRange(item)
        if not range.valid
        {
            return {}
        }

        let uploaded = .view.uploadedSettings()
        if not uploaded.valid
        {
            return {}
        }

        let start  = #offsetof(RenderOptions.render)
        let mine   = cast([*] const u8, ref .options.quality) + range.offset
        let theirs = cast([*] const u8, ref uploaded.settings) + (range.offset - start)
        if Memory.compare(mine, theirs, range.size) == 0
        {
            return {}
        }

        return {.Info, "Applies when the scene is next loaded."}
    }
}

impl Commands.IAdoptSettings for ViewOptions
{
    // Adopts the render options a command changed and hands them to the view.
    //
    // Fails, leaving the options as they are, when the preset changes together with another
    // setting or a setting is out of range.
    mtd impl adoptSettings(changed: any) fail
    {
        if changed is RenderOptions as next
        {
            if next.volumetricFog.density < 0
            {
                fail Errors.BadParameterError{"The fog density cannot be negative"}
            }

            if not Math.isFinite(next.targetFps) or next.targetFps < 0
            {
                fail Errors.BadParameterError{"The target frame rate cannot be negative"}
            }

            if next.exposure.scale <= 0
            {
                fail Errors.BadParameterError{"The exposure scale must be positive"}
            }

            if not Math.isFinite(next.depthOfField.aperture) or next.depthOfField.aperture <= 0
            {
                fail Errors.BadParameterError{"Depth of field needs a finite, positive f-number"}
            }

            if not Math.isFinite(next.depthOfField.focusDistance) or next.depthOfField.focusDistance <= 0
            {
                fail Errors.BadParameterError{"Depth of field needs a finite, positive focus distance"}
            }

            if not Math.isFinite(next.motionBlur.shutterAngle) or next.motionBlur.shutterAngle < 0 or next.motionBlur.shutterAngle > 360
            {
                fail Errors.BadParameterError{"Motion blur accepts a shutter angle from 0 to 360 degrees"}
            }

            if not Math.isFinite(next.vignetteStops) or
               next.vignetteStops < 0 or
               next.vignetteStops > 4
            {
                fail Errors.BadParameterError{"Vignetting accepts a corner falloff from 0 to 4 stops"}
            }

            if not Math.isFinite(next.chromaticAberration) or
               next.chromaticAberration < 0 or
               next.chromaticAberration > MaxChromaticAberration
            {
                fail Errors.BadParameterError{"Chromatic aberration accepts a corner displacement from 0 to 8 pixels"}
            }

            if not Math.isFinite(next.filmGrain) or next.filmGrain < 0 or next.filmGrain > 1
            {
                fail Errors.BadParameterError{"Film grain strength must be from 0 to 1"}
            }

            if not Math.isFinite(next.colorLutIntensity) or next.colorLutIntensity < 0 or next.colorLutIntensity > 1
            {
                fail Errors.BadParameterError{"Color LUT intensity must be from 0 to 1"}
            }

            var adopted = deref next
            if adopted.quality != .options.quality
            {
                if Memory.compare(cast([*] const u8, ref adopted.render), cast([*] const u8, ref .options.render), #sizeof(RenderSettings)) != 0
                {
                    fail Errors.BadParameterError{"Change the quality preset on its own: it sets every rendering setting"}
                }

                adopted.select(adopted.quality)
            }

            .options = adopted
            .apply()
            return
        }

        fail Errors.BadParameterError{"Render options expected"}
    }
}

impl IPropertyNotify for ViewOptions
{
    mtd impl itemHasChanged(list: *Properties, item: maybe *PropertiesItem)
    {
        .options.presetChanged(list, item)
        .apply()
    }

    mtd impl isItemVisible(_: *Properties, item: *PropertiesItem)->bool
    {
        let range = .options.offsetOf(item)
        if not range.valid
        {
            return true
        }

        for hidden in .hidden
        {
            if range.offset >= hidden.offset and range.offset + range.size <= hidden.offset + hidden.size
            {
                return false
            }
        }

        return true
    }

    mtd impl isItemEnabled(_: *Properties, item: *PropertiesItem)->bool
    {
        if .view == null or .view.supportsScreenSpaceLighting()
        {
            return true
        }

        let range = .options.offsetOf(item)
        let start = #offsetof(RenderOptions.render) + #offsetof(RenderSettings.screenSpace)
        return not range.valid or
               range.offset < start or
               range.offset >= start + #sizeof(ScreenSpaceSettings)
    }

    mtd impl validateItem(_: *Properties, item: *PropertiesItem)->PropValidationResult => .pendingLoad(item)

    mtd impl isItemAtDefault(_: *Properties, item: *PropertiesItem)->PropDefaultState => .options.presetState(item)

    mtd impl resetItemToDefault(_: *Properties, item: *PropertiesItem)->bool => .options.resetToPreset(item)
}
