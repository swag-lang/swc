using Core, Pixel

// Font families listed by the FontName editor: the installed ones, enumerated once per process,
// unless [[Gui.Properties.setFontNames]] supplied the list.
internal var g_PropSysFonts: Array!{String}

public impl Properties
{
    // Replaces the family names every font-name editor offers after the interface face.
    //
    // By default an editor lists the installed families, read once per process when the first
    // one is built. An application offers its own choice instead by naming it here, and a test
    // supplies a list here because a test run sees no installed font. The names are copied and
    // kept in the order given; an empty list returns to the installed families. The list is
    // shared by the whole process, and an editor already built keeps the rows it has.
    //
    // ```swag
    // Gui.Properties.setFontNames(["Example Sans", "Example Serif"])
    // ```
    func setFontNames(names: [..] const string)
    {
        g_PropSysFonts.clear()
        for name in names
        {
            g_PropSysFonts.add(name)
        }
    }
}

internal impl Properties
{
    mtd validateDynamicString(item: *PropertiesItem)
    {
        let edit = item.editBox
        if not .takesEdit(edit, .fieldIsMixed(item))
        {
            return
        }

        deref cast(*String, unwrap item.data) = edit.text()
        .commitItemChange(item)
    }

    // A String field carrying the FontName attribute: a combo of the system font
    // families. The first entry is the theme's default font and stores an empty name.
    mtd refreshFontName(item: *PropertiesItem)
    {
        if item.comboBox == null
        {
            return
        }

        if .fieldIsMixed(item)
        {
            item.comboBox.clearSelection(notify: false)
            return
        }

        let cur = cast(*String, unwrap item.data)
        var sel = 0_u32
        for ref fnt, idx in g_PropSysFonts
        {
            if deref cur == deref fnt
            {
                sel = cast(u32, idx) + 2
            }
        }

        item.comboBox.setSelectedIndex(sel, notify: false)
    }

    mtd validateFontName(item: *PropertiesItem)
    {
        let sel = item.comboBox.selectedIndex
        if sel == Swag.U32.Max
        {
            return
        }

        var data = cast(*String, unwrap item.data)
        if sel == 0
        {
            data.clear()
        }
        else
        {
            // The catalog can have changed since the choices were listed
            deref data = item.comboBox.items[sel]!.name.text
        }

        .commitItemChange(item)
    }

    mtd constructFontName(value: Swag.TypeValue, data: maybe *u8, parentItem: maybe *PropertiesItem)
    {
        let item = .addItem(value, data, parentItem)

        if g_PropSysFonts.isEmpty()
        {
            g_PropSysFonts = FontFamily.enumerateSystemFontNames()
        }

        var combo: maybe *ComboBox
        if .kind == .Panel
        {
            if item.label != null
            {
                item.label.hide()
            }

            with let ctrl = ComboCtrl.create(item.line, itemDisplayName(value).toString())
            {
                .anchorStyle = .Right
                .setLayoutMetrics(.labelWidth, cast(f32, Reflection.attributeValue(value, me.EditSize, "size", 0)))
                .label.setTextHorizontalAlignment(.Left)
            }

            combo = ctrl.combo
        }
        else
        {
            var editWidth = cast(f32, Reflection.attributeValue(value, me.EditSize, "size", me.editorWidth))
            if not .isGridLike()
            {
                editWidth = .listContentWidthFromUseful(editWidth)
            }

            with combo = ComboBox.create(item.line)
            {
                .maxSize.x = editWidth
                if me.isGridLike()
                {
                    .dockStyle = .CenterKeepSizeVert
                }
                else
                {
                    .preferredSize.x = editWidth
                }
            }

            me.adaptCondensedCombo(item, combo)
        }

        let combon: *ComboBox = combo
        item.assignComboBox(combon)
        combon.addItem(.theme().res.defaultTypeFaceR.familyName())
        combon.addSeparator()
        for ref fnt in g_PropSysFonts
        {
            combon.addItem(deref fnt)
        }

        .refreshFontName(item)
        combon.sigChanged += func|prop = me, item|(_, _) { prop.validateFontName(item) }
    }

    mtd constructDynamicString(value: Swag.TypeValue, data: maybe *u8, parentItem: maybe *PropertiesItem)
    {
        if Reflection.hasAttribute(value, .FontName)
        {
            .constructFontName(value, data, parentItem)
            return
        }

        let item      = .addItem(value, data, parentItem)
        var editWidth = cast(f32, Reflection.attributeValue(value, me.EditSize, "size", me.editorWidth))
        if not me.isGridLike()
        {
            editWidth = me.listContentWidthFromUseful(editWidth)
        }

        var ed: maybe *EditBox
        if .kind == .Panel
        {
            if item.label != null
            {
                item.label.hide()
            }

            with let ctrl = EditCtrl.create(item.line, itemDisplayName(value).toString(), deref cast(*const String, unwrap data), flags: .ReleaseFocusOnEnterOrEscape)
            {
                .anchorStyle = .Right
                .setLayoutMetrics(.labelWidth, cast(f32, Reflection.attributeValue(value, me.EditSize, "size", 0)))
                .label.setTextHorizontalAlignment(.Left)
            }

            ed = ctrl.edit
        }
        else
        {
            ed = EditBox.create(item.line, deref cast(*const String, unwrap data))
        }

        with let edit: *EditBox = ed
        {
            if me.isGridLike()
            {
                .dockStyle = .CenterKeepSizeVert
            }
            else if me.kind != .Panel
            {
                .preferredSize.x = editWidth
            }

            if me.kind != .Panel
            {
                .maxSize.x = editWidth
            }

            // A field that names a document takes one dropped from the desktop; the path
            // replaces the value and commits with the focus, exactly as a typed one does.
            if Reflection.hasAttribute(value, Properties.FilePath)
            {
                .updateFlags(.AcceptFileDrop)
            }

            .sigCommitted += func|prop = me, item|(_) { prop.validateDynamicString(item) }
        }

        me.adaptCondensedControl(edit)
        me.flattenCondensedEdit(edit)
        item.assignEditBox(edit)

        // The MultiLine attribute adds a '...' button opening a multi-line edition dialog
        if Reflection.hasAttribute(value, .MultiLine)
        {
            edit.setTrailingMargin(24)
            with let btn = IconButton.create(edit, .theme().icon(.More, 20), {0, 0, 20, 20})
            {
                .dockStyle  = .Right
                .sigPressed += func|prop = me, item, ed = edit|(_)
                {
                    var editOptions: EditDlgOptions
                    editOptions.text = ed.text()
                    let dlg = EditDlg.createMultiLine(unwrap prop.surface, editOptions)
                    if dlg.doModal() != Dialog.BtnOk
                    {
                        return
                    }

                    ed.setText(dlg.text())
                    prop.validateDynamicString(item)
                }
            }
        }
    }

    mtd constructStaticString(value: Swag.TypeValue, data: maybe *u8, parentItem: maybe *PropertiesItem)
    {
        let item      = .addItem(value, data, parentItem)
        var editWidth = cast(f32, Reflection.attributeValue(value, me.EditSize, "size", me.editorWidth))
        if not me.isGridLike()
        {
            editWidth = me.listContentWidthFromUseful(editWidth)
        }

        var ed: maybe *EditBox
        if .kind == .Panel
        {
            if item.label != null
            {
                item.label.hide()
            }

            with let ctrl = EditCtrl.create(item.line, itemDisplayName(value).toString(), deref cast(*const string, unwrap data))
            {
                .anchorStyle = .Right
                .setLayoutMetrics(.labelWidth, cast(f32, Reflection.attributeValue(value, me.EditSize, "size", 0)))
                .label.setTextHorizontalAlignment(.Left)
            }

            ed = ctrl.edit
        }
        else
        {
            ed = EditBox.create(item.line, deref cast(*const string, unwrap data))
        }

        with let edit: *EditBox = ed
        {
            if me.kind != .Panel
            {
                .maxSize.x = editWidth
            }

            if me.isGridLike()
            {
                .dockStyle = .CenterKeepSizeVert
            }
            else if me.kind != .Panel
            {
                .preferredSize.x = editWidth
            }

            .updateFlags(.ReadOnly)
        }

        me.adaptCondensedControl(edit)
        me.flattenCondensedEdit(edit)
        item.assignEditBox(edit)
    }
}
