using Core, Pixel

internal impl Properties
{
    mtd constructColor(value: Swag.TypeValue, data: maybe [*] u8, parentItem: *PropertiesItem)->*PropertiesItem
    {
        // Custom struct editors keep the container row separator-less, like the inline-struct
        // path in addValue does (the registry path bypasses that, so replicate it here).
        parentItem.flags.add(.NoSeparator | .NoFocus)

        let item  = .addItem(value, data, parentItem)
        let color = cast(*Color, unwrap data)

        let opaque    = Reflection.hasAttribute(value, .Opaque)
        let keepAlpha = Reflection.hasAttribute(value, .KeepAlpha)
        let editAlpha = not opaque and not keepAlpha

        var width = cast(f32, Reflection.attributeValue(value, .EditSize, "size", .editorWidth))
        if not .isGridLike()
        {
            width = .listContentWidthFromUseful(width)
        }

        const MarginBtn = 4
        const WidthBtn  = 60

        // Match the other value editors: fill the value column in grid mode, but
        // stay left-aligned at its edit size in list mode (otherwise the color row
        // is the only one that ends up centered). maxSize caps the stack stretch;
        // an anchored width would drift with the resize history.
        let line = Wnd.create!{Wnd}(item.line, Math.Rectangle{0, 0, width, .themeMetrics().editBox_Height})
        line.maxSize.x = width
        if .isGridLike()
        {
            line.dockStyle = .CenterKeepSizeVert
        }

        .adaptCondensedControl(line)

        with let btn = IconButton.create(line, {}, Math.Rectangle{0, 0, WidthBtn, item.line.position.height})
        {
            .dockStyle = .Left
            .setArrowPosition(.RightDownward)
            .setCheckIndicator(.None)
            .setForm(.RoundedRectangle)

            // Overlay: the swatch itself is the affordance, so no opaque hot/checked box (which
            // would show up as a white fill over a selected accent row). Hover/checked is instead
            // a subtle translucent state layer that blends over the swatch and the row.
            .updateFlags(.Popup | .Toggle | .Overlay)
        }

        with let ed = EditBox.create(line, "", Math.Rectangle{0, 0, width - MarginBtn - WidthBtn, item.line.position.height})
        {
            .dockStyle = .Center
            .margin.x  = MarginBtn
            .setHexadecimalRange(0, opaque ? 0xFFFFFF : 0xFFFFFFFF)
            .sigCommitted += func|prop = me, color, item, opaque, keepAlpha|(ed)
            {
                if not prop.takesEdit(ed, prop.fieldIsMixed(item))
                {
                    return
                }

                let parsed = catch StrConv.parseX64(ed.text()).value orelse 0
                var result = cast(u32, (parsed & 0xFFFFFFFF))
                if opaque
                {
                    result |= 0xFF000000
                }
                else if keepAlpha
                {
                    result |= cast(u32, color.a) << 24
                }

                color.argb = result
                prop.commitItemChange(item)
            }
        }

        // The code of the colour is read after its swatch as a figure, in every layout.
        setReadingForm(ed)

        btn.iconPainter = func|color|(btn, bc, pos, _)
        {
            bc.painter.setParams(.Antialiased)
            let radius = btn.themeRects().btnIcon_RoundSquareBk.radius
            if not color.isOpaque()
            {
                bc.painter.fillRoundRect(pos, radius, radius, Brush.createHatch(.CheckBoardLarge, Argb.DarkGray))
            }

            bc.painter.fillRoundRect(pos, radius, radius, deref color)
        }

        btn.sigPopupRequested += func|prop = me, color, item, opaque, keepAlpha|(btn)
        {
            let frame = btn.createAnchorPopup(356, 382)
            prop.editPopup = frame

            var pal: Array!{Color}
            for i in 9
            {
                pal.add(Color.lerpRgb(Argb.White, Argb.Black, i / 8.0))
            }

            var flags = ColorPickerFlags.All
            if opaque or keepAlpha
            {
                flags.remove(ColorPickerFlags.AllowAlpha)
            }

            let picker = ColorPickerCtrl.createWithPalette(frame, {8, 54}, pal, flags)
            picker.setColor(deref color)
            picker.sigColorChanged += func|prop, color, item, opaque, keepAlpha|(pk)
            {
                var result = pk.color().argb
                if opaque
                {
                    result |= 0xFF000000
                }
                else if keepAlpha
                {
                    result |= cast(u32, color.a) << 24
                }

                color.argb = result
                prop.commitItemChange(item)
            }
        }

        btn.sigPopupClosed += func|prop = me|(_)
        {
            prop.editPopup = null
        }

        item.sigRefresh += func|prop = me, ed, btn, color, editAlpha|(item)
        {
            if editAlpha
            {
                ed.setText(Format.toString("%{X08}", color.argb))
            }
            else
            {
                ed.setText(Format.toString("%{X06}", color.argb & 0xFFFFFF))
            }

            prop.setEditMixed(item, ed)
            btn.invalidate()
        }

        return item
    }
}

// The built-in color editor, registered in the same editor registry as user editors.
internal struct ColorEditor {}

internal impl IPropertyEditor for ColorEditor
{
    mtd impl canEdit(type: maybe typeinfo)->bool => type == Color

    mtd impl construct(list: *Properties, value: Swag.TypeValue, data: maybe [*] u8, parent: maybe *PropertiesItem)->*PropertiesItem => list.constructColor(value, data, unwrap parent)
}

#init
{
    Properties.registerEditor!{ColorEditor}()
}
