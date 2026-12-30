#global public

using Core, Pixel

// Selects the two-dimensional plane and the companion channel slider shown by a color picker control.
enum ColorPickerViewMode
{
    SaturationLightness     // Edits saturation and lightness in the plane, with hue in the slider.
    HueSaturation           // Edits hue and saturation in the plane, with lightness in the slider.
    HueLightness            // Edits hue and lightness in the plane, with saturation in the slider.
    GreenBlue               // Edits green and blue in the plane, with red in the slider.
    RedBlue                 // Edits red and blue in the plane, with green in the slider.
    RedGreen                // Edits red and green in the plane, with blue in the slider.
}

// Configures the channels available in a color picker control.
#[Swag.EnumFlags]
enum ColorPickerFlags
{
    None                 // Edits opaque RGB colors only.
    AllowAlpha           // Enables alpha editing and ARGB hexadecimal input.
    All = AllowAlpha     // Enables every optional channel.
}

// Combines color planes, channel editors, an eyedropper, and an optional palette into one picker.
struct ColorPickerCtrl
{
    public
    {
        using frameWnd: FrameWnd     // Embedded frame behavior and presentation.

        sigColorChanged: SigArray!{func||(*Wnd)}     // Emitted once after the selected color changes.

        readonly
        {
            originalColor: Color             // Color captured by the first `setColor` call.
            selectedColor: Color             // Current selected color.
            flags = ColorPickerFlags.All     // Available optional channels.
            mode  = ColorPickerViewMode.SaturationLightness     // Active plane and slider arrangement.

            late
            {
                #[Swag.View]
                preview:   *Wnd             // Side-by-side original and selected color preview.
                #[Swag.View]
                pickBox:   *ColorPicker     // Two-dimensional channel picker.
                #[Swag.View]
                pickBar:   *ColorPicker     // Companion one-dimensional channel picker.
                #[Swag.View]
                pickAlpha: *ColorPicker     // Alpha channel picker.
                #[Swag.View]
                editA:     *EditBox         // Alpha numeric editor.
                #[Swag.View]
                editR:     *EditBox         // Red numeric editor.
                #[Swag.View]
                editG:     *EditBox         // Green numeric editor.
                #[Swag.View]
                editB:     *EditBox         // Blue numeric editor.
                #[Swag.View]
                editHex:   *EditBox         // RGB or ARGB hexadecimal editor.
                #[Swag.View]
                radioH:    *RadioButton     // Hue mode selector.
                #[Swag.View]
                radioL:    *RadioButton     // Lightness mode selector.
                #[Swag.View]
                radioS:    *RadioButton     // Saturation mode selector.
                #[Swag.View]
                radioR:    *RadioButton     // Red mode selector.
                #[Swag.View]
                radioG:    *RadioButton     // Green mode selector.
                #[Swag.View]
                radioB:    *RadioButton     // Blue mode selector.
            }
        }
    }

    hasOriginalColor: bool     // Whether the first assigned color has been captured.
}

impl IWnd for ColorPickerCtrl
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        .frameWnd.IWnd.onPaint(evt)

        var rect    = .preview.position
        let painter = evt.paintContext.painter

        let brush = Brush.createHatch(.CheckBoardLarge, .themeColors().colorPicker_BackAlpha)

        if .originalColor.a != 255
        {
            painter.fillRect(rect, brush)
        }

        painter.fillRect(rect, .originalColor)

        rect.x += rect.width
        if .selectedColor.a != 255
        {
            painter.fillRect(rect, brush)
        }

        painter.fillRect(rect, .selectedColor)
    }
}

private impl ColorPickerCtrl
{
    mtd updateMode()
    {
        .radioH.setChecked(.mode == .SaturationLightness)
        .radioL.setChecked(.mode == .HueSaturation)
        .radioS.setChecked(.mode == .HueLightness)
        .radioR.setChecked(.mode == .GreenBlue)
        .radioG.setChecked(.mode == .RedBlue)
        .radioB.setChecked(.mode == .RedGreen)
    }

    mtd updatePickers()
    {
        .pickBox.setColor(.selectedColor, false)
        .pickBar.setColor(.selectedColor, false)
        .pickAlpha.setColor(.selectedColor, false)
    }

    mtd updateEdits(notify = false)
    {
        var t = Format.toString("%", .selectedColor.r)
        .editR.setText(t, false)
        t = Format.toString("%", .selectedColor.g)
        .editG.setText(t, false)
        t = Format.toString("%", .selectedColor.b)
        .editB.setText(t, false)
        t = Format.toString("%", .selectedColor.a)
        .editA.setText(t, false)

        if .flags.has(.AllowAlpha)
        {
            t = Format.toString("%{X08}", .selectedColor.argb)
        }
        else
        {
            t = Format.toString("%{X02}%{X02}%{X02}", .selectedColor.r, .selectedColor.g, .selectedColor.b)
        }

        .editHex.setText(t, false)

        .preview.invalidate()
        if notify
        {
            .sigColorChanged.call(me)
        }
    }

    mtd updateAll()
    {
        .updatePickers()
        .updateEdits()
        .updateMode()
    }

    mtd publishEditedColor(previous: Color)
    {
        .updateAll()
        if .selectedColor != previous
        {
            .sigColorChanged.call(me)
        }
    }
}

impl ColorPickerCtrl
{
    // Creates a color picker with channel planes, numeric editors, and an eyedropper.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle, flags = ColorPickerFlags.All, id: maybe WndId = null)->*ColorPickerCtrl
        where result from parent
    {
        Swag.assert(parent != null)
        var pos = position
        if pos.width == 0
        {
            pos.width = 340
        }

        if pos.height == 0
        {
            pos.height = 330
        }

        with let v = Wnd.create!{ColorPickerCtrl}(parent, "", pos, id)
        {
            .flags = flags

            .pickBox   = ColorPicker.create(v, {10, 10, 260, 185})
            .pickBar   = ColorPicker.create(v, {10, 215, 220, 16})
            .pickAlpha = ColorPicker.create(v, {10, 240, 220, 16})

            .preview = Wnd.create!{Wnd}(v, "", {245, 215, 40, 40})
            var icon = v.theme().icon(.Picker)
            icon.color = Argb.White
            let picker = IconButton.create(v, icon, {245, 215, 40, 40})

            .editA   = EditBox.create(v, "", {10, 265, 50})
            .editR   = EditBox.create(v, "", {70, 265, 50})
            .editG   = EditBox.create(v, "", {125, 265, 50})
            .editB   = EditBox.create(v, "", {180, 265, 50})
            .editHex = EditBox.create(v, "", {240, 265, 90})

            var l = Label.create(v, "A", Math.Rectangle{.editA.position.x, .editA.position.bottom() + 0, .editA.position.width})
            l.updateFlags(.SecondaryText)
            l = Label.create(v, "R", Math.Rectangle{.editR.position.x, .editR.position.bottom() + 0, .editR.position.width})
            l.updateFlags(.SecondaryText)
            l = Label.create(v, "G", Math.Rectangle{.editG.position.x, .editG.position.bottom() + 0, .editG.position.width})
            l.updateFlags(.SecondaryText)
            l = Label.create(v, "B", Math.Rectangle{.editB.position.x, .editB.position.bottom() + 0, .editB.position.width})
            l.updateFlags(.SecondaryText)

            l = Label.create(v, flags.has(.AllowAlpha) ? "ARGB" : "RGB", Math.Rectangle{.editHex.position.x, .editHex.position.bottom() + 0, .editHex.position.width})
            l.updateFlags(.SecondaryText)

            .radioH = RadioButton.create(v, "H", {280, 10, 40})
            .radioS = RadioButton.create(v, "S", {280, 40, 40})
            .radioL = RadioButton.create(v, "L", {280, 70, 40})
            .radioR = RadioButton.create(v, "R", {280, 100, 40})
            .radioG = RadioButton.create(v, "G", {280, 130, 40})
            .radioB = RadioButton.create(v, "B", {280, 160, 40})

            picker.sigPressed += func|v|(cb)
            {
                var app   = cb.app()
                var save  = v.color()
                var sfade = app.fadeDisabledSurface
                app.fadeDisabledSurface = false
                discard app.doModalLoop(null, func|v, save|(app)
                {
                    app.setFrameCursor(Cursor.from(.Cross))

                    if app.mouse.isButtonPressed(.Right)
                    {
                        v.setColor(save)
                        app.exitModal()
                        return
                    }

                    var col = Application.pickColorAtMouse()
                    v.setColor(col)

                    if app.mouse.isButtonPressed(.Left)
                    {
                        app.exitModal()
                    }
                })

                app.fadeDisabledSurface = sfade
            }

            .pickBox.sigColorChanged += func|v|(cb)
            {
                if not v.flags.has(.AllowAlpha)
                {
                    v.selectedColor.a = 255
                }

                switch v.mode
                {
                case .SaturationLightness:
                    let c = Color.fromHsl(v.pickBar.hue, cb.saturation, cb.lightness)
                    v.selectedColor.setArgb(v.selectedColor.a, c.r, c.g, c.b)
                    v.pickAlpha.setHsl(v.pickAlpha.hue, cb.saturation, cb.lightness, false)

                case .HueSaturation:
                    let c = Color.fromHsl(cb.hue, cb.saturation, v.pickBar.lightness)
                    v.selectedColor.setArgb(v.selectedColor.a, c.r, c.g, c.b)
                    v.pickBar.setHsl(cb.hue, cb.saturation, v.pickBar.lightness, false)
                    v.pickAlpha.setHsl(cb.hue, cb.saturation, v.pickAlpha.lightness, false)

                case .HueLightness:
                    let c = Color.fromHsl(cb.hue, v.pickBar.saturation, cb.lightness)
                    v.selectedColor.setArgb(v.selectedColor.a, c.r, c.g, c.b)
                    v.pickBar.setHsl(cb.hue, v.pickBar.saturation, cb.lightness, false)
                    v.pickAlpha.setHsl(cb.hue, v.pickAlpha.saturation, cb.lightness, false)

                case .GreenBlue:
                    v.selectedColor.g = cast(u8, (cb.green * 255))
                    v.selectedColor.b = cast(u8, (cb.blue * 255))
                    v.updatePickers()

                case .RedBlue:
                    v.selectedColor.r = cast(u8, (cb.red * 255))
                    v.selectedColor.b = cast(u8, (cb.blue * 255))
                    v.updatePickers()

                case .RedGreen:
                    v.selectedColor.r = cast(u8, (cb.red * 255))
                    v.selectedColor.g = cast(u8, (cb.green * 255))
                    v.updatePickers()
                }

                v.updateEdits(true)
            }

            .pickBar.sigColorChanged += func|v|(cb)
            {
                switch v.mode
                {
                case .SaturationLightness:
                    let c = Color.fromHsl(v.pickBar.hue, v.pickBox.saturation, v.pickBox.lightness)
                    v.selectedColor.setArgb(v.selectedColor.a, c.r, c.g, c.b)
                    v.pickBox.setHsl(cb.hue, v.pickBox.saturation, v.pickBox.lightness, false)
                    v.pickAlpha.setHsl(cb.hue, v.pickAlpha.saturation, v.pickAlpha.lightness, false)

                case .HueSaturation:
                    let c = Color.fromHsl(v.pickBox.hue, v.pickBox.saturation, v.pickBar.lightness)
                    v.selectedColor.setArgb(v.selectedColor.a, c.r, c.g, c.b)
                    v.pickBox.setHsl(v.pickBox.hue, v.pickBox.saturation, cb.lightness, false)
                    v.pickAlpha.setHsl(v.pickAlpha.hue, v.pickAlpha.saturation, cb.lightness, false)

                case .HueLightness:
                    let c = Color.fromHsl(v.pickBox.hue, v.pickBar.saturation, v.pickBox.lightness)
                    v.selectedColor.setArgb(v.selectedColor.a, c.r, c.g, c.b)
                    v.pickBox.setHsl(v.pickBox.hue, cb.saturation, v.pickBox.lightness, false)
                    v.pickAlpha.setHsl(v.pickAlpha.hue, cb.saturation, v.pickAlpha.lightness, false)

                case .GreenBlue:
                    v.selectedColor.r = cast(u8, (cb.red * 255))
                    v.updatePickers()

                case .RedBlue:
                    v.selectedColor.g = cast(u8, (cb.green * 255))
                    v.updatePickers()

                case .RedGreen:
                    v.selectedColor.b = cast(u8, (cb.blue * 255))
                    v.updatePickers()
                }

                v.updateEdits(true)
            }

            .pickAlpha.setMode(.AlphaHorizontal)
            .pickAlpha.sigColorChanged += func|v|(cb)
            {
                v.selectedColor.a = cast(u8, (cb.alpha * 255))
                v.updateEdits(true)
            }

            .editR.setUnsignedIntegerRange(0, 255)
            .editR.setMaximumLength(3)
            .editR.sigCommitted += func|v|(ed)
            {
                let channel  = catch StrConv.parseU32(ed.text()).value orelse 0
                let previous = v.selectedColor
                v.selectedColor.r = cast(u8, Math.clamp(channel, 0, 255))
                v.publishEditedColor(previous)
            }

            .editG.setUnsignedIntegerRange(0, 255)
            .editG.setMaximumLength(3)
            .editG.sigCommitted += func|v|(ed)
            {
                let channel  = catch StrConv.parseU32(ed.text()).value orelse 0
                let previous = v.selectedColor
                v.selectedColor.g = cast(u8, Math.clamp(channel, 0, 255))
                v.publishEditedColor(previous)
            }

            .editB.setUnsignedIntegerRange(0, 255)
            .editB.setMaximumLength(3)
            .editB.sigCommitted += func|v|(ed)
            {
                let channel  = catch StrConv.parseU32(ed.text()).value orelse 0
                let previous = v.selectedColor
                v.selectedColor.b = cast(u8, Math.clamp(channel, 0, 255))
                v.publishEditedColor(previous)
            }

            .editA.setUnsignedIntegerRange(0, 255)
            .editA.setMaximumLength(3)
            .editA.sigCommitted += func|v|(ed)
            {
                let channel  = catch StrConv.parseU32(ed.text()).value orelse 0
                let previous = v.selectedColor
                v.selectedColor.a = cast(u8, Math.clamp(channel, 0, 255))
                v.publishEditedColor(previous)
            }

            .editHex.setHexadecimalRange(0, 0xFFFFFFFF)
            .editHex.setMaximumLength(8)
            .editHex.sigCommitted += func|v|(ed)
            {
                var argb     = catch StrConv.parseX64(ed.text()).value orelse 0
                let previous = v.selectedColor
                if not v.flags.has(.AllowAlpha)
                {
                    argb |= 0xFF000000
                }

                v.selectedColor.argb = cast(u32, argb)
                v.publishEditedColor(previous)
            }

            .radioH.sigChanged += func|v|(_)
            {
                v.setMode(.SaturationLightness)
            }

            .radioS.sigChanged += func|v|(_)
            {
                v.setMode(.HueLightness)
            }

            .radioL.sigChanged += func|v|(_)
            {
                v.setMode(.HueSaturation)
            }

            .radioR.sigChanged += func|v|(_)
            {
                v.setMode(.GreenBlue)
            }

            .radioG.sigChanged += func|v|(_)
            {
                v.setMode(.RedBlue)
            }

            .radioB.sigChanged += func|v|(_)
            {
                v.setMode(.RedGreen)
            }

            if not .flags.has(.AllowAlpha)
            {
                .editA.enable(false)
                .pickAlpha.hide()
                .pickBar.position.height = 40
                .editHex.setHexadecimalRange(0, 0x00FFFFFF)
                .editHex.setMaximumLength(6)
            }
        }

        v.setMode(v.mode)
        return v
    }

    // Creates a color picker with a nine-item palette above it.
    //
    // The palette shows the first nine colors of `pal`; missing entries are completed with the
    // built-in default colors. Picking a palette color keeps the current alpha unless one of the
    // two colors is fully transparent.
    #[Swag.Discardable]
    func createWithPalette(parent: *Wnd, position: Math.Rectangle, pal: Array!{Color}, flags = ColorPickerFlags.All, id: maybe WndId = null)->*ColorPickerCtrl
        where result keeps parent
        where ends parent.children
    {
        let picker = ColorPickerCtrl.create(parent, position, flags, id)

        // Setup palette
        with let palette = PalettePicker.create(parent, Math.Rectangle{16, 16, picker.position.width - 16, 48})
        {
            for i in 9_u32
            {
                if i < pal.count
                {
                    .addColor(pal[i])
                    continue
                }

                switch i
                {
                case 0:
                    .addColor(Argb.White)

                case 1:
                    .addColor(Argb.Gray)

                case 2:
                    .addColor(Argb.Black)

                case 3:
                    .addColor(Argb.Red)

                case 4:
                    .addColor(Argb.Green)

                case 5:
                    .addColor(Argb.Blue)

                case 6:
                    .addColor(Argb.Yellow)

                case 7:
                    .addColor(Argb.Purple)

                case 8:
                    if flags.has(.AllowAlpha)
                    {
                        .addColor(Color.fromArgb(0))
                    }
                    else
                    {
                        .addColor(Argb.Gold)
                    }
                }
            }

            .setItemMetrics(32, 3)
            .sigSelectionChanged += func|picker|(pal)
            {
                if not pal.selectedColor.a or not picker.selectedColor.a
                {
                    picker.setColor(pal.selectedColor)
                }
                else
                {
                    picker.setColorPreservingAlpha(pal.selectedColor)
                }
            }
        }

        return picker
    }

    // Changes the channel plane and companion slider while preserving the selected color.
    mtd setMode(mode: ColorPickerViewMode)
    {
        .mode = mode
        switch .mode
        {
        case .SaturationLightness:
            .pickBox.setMode(.SaturationLightness)
            .pickBar.setMode(.HueHorizontal)

        case .HueSaturation:
            .pickBox.setMode(.HueSaturation)
            .pickBar.setMode(.LightnessHorizontal)

        case .HueLightness:
            .pickBox.setMode(.HueLightness)
            .pickBar.setMode(.SaturationHorizontal)

        case .GreenBlue:
            .pickBox.setMode(.GreenBlue)
            .pickBar.setMode(.RedHorizontal)

        case .RedBlue:
            .pickBox.setMode(.RedBlue)
            .pickBar.setMode(.GreenHorizontal)

        case .RedGreen:
            .pickBox.setMode(.RedGreen)
            .pickBar.setMode(.BlueHorizontal)
        }

        .updateMode()
        .updatePickers()
    }

    // Changes the comparison color shown in the original-color preview.
    mtd setOriginalColor(color: Color)
    {
        var col = color
        if not .flags.has(.AllowAlpha)
        {
            col.a = 255
        }

        if .hasOriginalColor and .originalColor == col
        {
            return
        }

        .originalColor    = col
        .hasOriginalColor = true
        .preview.invalidate()
    }

    // Returns the selected color.
    #[Swag.Inline]
    mtd color()->Color => .selectedColor

    // Changes the selected RGB channels while preserving alpha.
    mtd setColorPreservingAlpha(color: Color, notify = true)
    {
        var col = color
        col.a = .selectedColor.a
        .setColor(col, notify)
    }

    // Changes the selected color and, when `notify` is true, emits [[Gui.ColorPickerCtrl.sigColorChanged]] once.
    //
    // The first assigned color is also captured in [[Gui.ColorPickerCtrl.originalColor]] for the preview.
    mtd setColor(color: Color, notify = true)
    {
        var col = color
        if not .flags.has(.AllowAlpha)
        {
            col.a = 255
        }

        if not .hasOriginalColor
        {
            .originalColor    = col
            .hasOriginalColor = true
        }
        else if .selectedColor == col
        {
            return
        }

        .selectedColor = col
        .updateAll()
        if notify
        {
            .sigColorChanged.call(me)
        }
    }
}
