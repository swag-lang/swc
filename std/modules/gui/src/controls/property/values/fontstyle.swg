using Core, Pixel, Gui.Properties

// Editor of a Pixel.FontFamilyStyle field: the four styles side by side as segments, each one
// lettered "Aa" in the style it stands for, so the choice is read before it is made. Registered
// as a builtin through the editor registry, exactly like the Color and vector editors.
internal struct FontStyleEditor {}

// The words each segment of a font style is lettered with, in its own style.
internal const FontStyleSample = "Aa"

internal impl IPropertyEditor for FontStyleEditor
{
    mtd impl canEdit(type: maybe typeinfo)->bool => type == FontFamilyStyle

    mtd impl construct(list: *Properties, value: Swag.TypeValue, data: maybe [*] u8, parent: maybe *PropertiesItem)->*PropertiesItem
    {
        let item  = list.addItem(value, data, parent)
        let style = cast(maybe *FontFamilyStyle, data)

        var combo: maybe *ComboBox
        if list.kind == .Panel
        {
            if item.label != null
            {
                item.label.hide()
            }

            with let ctrl = ComboCtrl.create(item.line, itemDisplayName(value).toString())
            {
                .anchorStyle = .Right
                .setLayoutMetrics(.labelWidth, 0)
            }

            combo = ctrl.combo
        }
        else
        {
            with combo = ComboBox.create(item.line)
            {
                .maxSize.x = list.editorWidth
                if list.isGridLike()
                {
                    .dockStyle = .CenterKeepSizeVert
                }
                else
                {
                    .preferredSize.x = list.editorWidth
                }
            }
        }

        let combon: *ComboBox = combo
        combon.updateFlags(.Segmented)
        list.adaptCondensedCombo(item, combon)
        item.assignComboBox(combon)
        for s in [FontFamilyStyle.Regular, FontFamilyStyle.Bold, FontFamilyStyle.Italic, FontFamilyStyle.BoldItalic]
        {
            combon.addItem(FontStyleSample).fontStyle = s
        }

        combon.sigChanged += func|prop = list, item, style|(_, index)
        {
            if not style or index > cast(u32, FontFamilyStyle.BoldItalic)
            {
                return
            }

            switch index
            {
            case 0: deref style = .Regular
            case 1: deref style = .Bold
            case 2: deref style = .Italic
            case 3: deref style = .BoldItalic
            }

            prop.commitItemChange(item)
        }

        item.sigRefresh += func|list, style, combon|(item)
        {
            if list.fieldIsMixed(item)
            {
                combon.clearSelection(notify: false)
            }
            else if style
            {
                combon.setSelectedIndex(cast(u32, deref style), notify: false)
            }
        }

        item.sigRefresh.call(item)
        return item
    }
}

#init
{
    Properties.registerEditor!{FontStyleEditor}()
}
