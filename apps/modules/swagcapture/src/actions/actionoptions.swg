using Gui

// Commands that open the options and the shortcut editor.
struct ActionOptions {}

// Fills the options grid with the three reflected sections, in display order.
//
// Called again after a language switch: the rows resolve their wording as they are built.
private func fillOptions(opt: *PropertiesCtrl, main: *MainWnd)
{
    opt.addStruct(main.captureOptions, appStrings().ui_MenuCapture)
    opt.addStruct(main.editorOptions, appStrings().ui_SectionEditor)
    opt.addStruct(main.app().options, appStrings().ui_SectionApplication)
    let size = themeRowIconSize(main.themeMetrics())
    opt.setSectionIcon(appStrings().ui_MenuCapture, main.theme().icon(.FileImage, size))
    opt.setSectionIcon(appStrings().ui_SectionEditor, main.theme().icon(.Edit, size))
    opt.setSectionIcon(appStrings().ui_SectionApplication, main.theme().icon(.Settings, size))
}

impl ActionOptions
{
    const CommandPrefix = "capture.options."

    const Options   = "capture.options.options"
    const Shortcuts = "capture.options.shortcuts"
}

impl MainWnd
{
    // Applies the live effects of one edited option and reports whether localized option rows
    // must be rebuilt. An empty name conservatively refreshes every effect after detached undo.
    mtd applyOptionChange(fieldName: string)->bool
    {
        if fieldName.count == 0
        {
            .app().invalidate()
            return false
        }

        switch fieldName
        {
        case #nameof(EditorOptions.clipToSelection), #nameof(EditorOptions.editBackColor): .editWnd.invalidate()

        case #nameof(ApplicationOptions.showClipRect), #nameof(ApplicationOptions.showLayoutRects),
             #nameof(ApplicationOptions.showFocusRings):
            .app().invalidate()
        }

        return false
    }
}

impl IActionUI for ActionOptions
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main = mainWndOf(cxt)

        switch cxt.id
        {
        case .Options:
            evt.updatedFields |= .Name | .Icon
            evt.name = appStrings().act_Options
            evt.icon = main.theme().icon(.Settings)

        case .Shortcuts:
            evt.updatedFields |= .Name | .Icon
            evt.name = Gui.strings().shortcuts_Open
            evt.icon = main.theme().icon(.LineNumbers)
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main = mainWndOf(cxt)
        if cxt.id == .Shortcuts
        {
            main.lens.showKeyboardShortcuts(main.optionsSurface orelse main.workspaceSurface())
            return true
        }

        let dlg = Dialog.create(main.workspaceSurface(), 800, 600, title: appStrings().dlg_TitleOptions, flags: .Resizable)
        dlg.addButton(Gui.strings().dlg_Close, Dialog.BtnCancel, true)
        let shortcuts = PushButton.create(dlg, Gui.strings().shortcuts_Open, form: .Flat)
        shortcuts.fitWidthToLabel(main.themeMetrics().btnPush_Width)
        shortcuts.sigPressed += func|main|(_) { main.sendCommandEvent(ActionOptions.Shortcuts) }
        dlg.setLeadingControl(shortcuts)

        with let opt = PropertiesCtrl.create(dlg.createContentView(), flags: .SectionTabs | .SearchBar)
        {
            .dockStyle = .Center
        }

        fillOptions(opt, main)

        opt.properties.sigValueChanged += func|main, dlg, opt|(_, item)
        {
            var fieldName: string = ""
            if item
            {
                fieldName = item.typeValue.name orelse ""
            }

            let rebuildLocalizedRows = main.applyOptionChange(fieldName)

            // Every row here is generated from an attribute literal resolved at build time,
            // and the section tabs carry their captions the same way, so the language the
            // reader just picked only reaches this dialog by building it again.
            if rebuildLocalizedRows
            {
                opt.clear()
                fillOptions(opt, main)
                dlg.setTitle(appStrings().dlg_TitleOptions)
                opt.applyLayout()
            }

            main.invalidate()
        }

        let previousSurface = main.optionsSurface
        main.optionsSurface = dlg.surface
        defer main.optionsSurface = previousSurface
        discard dlg.doModal()
        main.residentPanel?.updatePictureChoices()
        return true
    }
}
