using Core, Gui

// Visible list of the ordered key files that participate in one vault access.
struct KeyFileField
{
    using wnd: Wnd

    late
    {
        files:    *ListCtrl
        empty:    *Label
        actions:  *StackLayoutCtrl
        add:      *IconButton
        generate: *IconButton
        remove:   *IconButton
    }

    sigPathsChanged: SigArray!{func||(*KeyFileField)}

    paths: Array!{String}
}

// Writes 64 bytes from the system's secure random generator to a new file at `path`.
private func writeRandomKeyFile(path: string) fail
{
    var random: [64] u8
    try Core.Crypto.randomBytes(random)
    defer Core.Crypto.secureClear(random)

    var stream = try File.open(path, .CreateNew, .Write, .Zero)
    try stream.writeAll(random)
    try stream.flush()
}

impl IWnd for KeyFileField
{
    mtd impl onComputeStateEvent(evt: *CommandStateEvent)
    {
        evt.accepted = .computeKeyFileCommandState(evt)
    }

    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        let arguments = CommandLine.argumentViews(evt.arguments.toSlice())
        evt.accepted = .runKeyFileCommand(evt.id, arguments.toSlice())
    }

    mtd impl measureContent(_: Math.Point)->Math.Point
    {
        let metrics    = .themeMetrics()
        let rows       = cast(f32, Math.max(1, Math.min(cast(u32, .paths.count), cast(u32, VisibleRows))))
        let listHeight = rows * .files.lineHeight() + metrics.list_Padding * 2
        let height     = listHeight + metrics.dialog_BtnPadding + .actions.measure({}).preferred.y
        return Math.Point{0, height}
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .remove == null
        {
            return
        }

        let room     = .clientRect()
        let metrics  = .themeMetrics()
        let rows     = cast(f32, Math.max(1, Math.min(cast(u32, .paths.count), cast(u32, VisibleRows))))
        let gap      = metrics.dialog_BtnPadding
        let actionsH = .actions.measure({}).preferred.y
        let listH    = Math.min(.files.lineHeight() * rows + metrics.list_Padding * 2, Math.max(0, room.height - gap - actionsH))
        let actionsY = room.y + listH + gap

        let listRect = Math.Rectangle{room.x, room.y, room.width, listH}
        .files.arrange(listRect)
        .empty.arrange(listRect)
        .actions.arrange(Math.Rectangle{room.x, actionsY, room.width, actionsH})
    }
}

private impl KeyFileField
{
    mtd hasPath(path: string)->bool
    {
        for one in .paths where Path.equals(one.toString(), path)
        {
            return true
        }

        return false
    }

    // Lists the key files again and selects the one at `selected`.
    mtd rebuild(selected = 0_u32)
    {
        .files.clear()
        let size = themeRowIconSize(.themeMetrics())
        for path in .paths
        {
            discard .files.createLine(path.toString(), .theme().fileGlyph(path.toString(), false, size))
        }

        let empty = .paths.isEmpty()
        .empty.show(empty)
        .files.show(not empty)
        if not empty
        {
            .files.selectLine(Math.min(selected, cast(u32, .paths.count - 1)))
        }

        .remove.enable(.files.selectedLine() != null)
    }

    // Adds the key files not listed yet, and selects the first one added.
    mtd addPaths(paths: Array!{String})
    {
        var firstAdded = Swag.U32.Max
        for path in paths where not .hasPath(path.toString())
        {
            if firstAdded == Swag.U32.Max
            {
                firstAdded = cast(u32, .paths.count)
            }

            .paths.add(deref path)
        }

        if firstAdded != Swag.U32.Max
        {
            .rebuild(firstAdded)
            .sigPathsChanged.call(me)
        }
    }

    mtd chooseExisting()
    {
        with var options: FileDlgOptions
        {
            .mode  = .SelectFiles
            .title = appStrings().dlg_TitleKeyFiles
            .confirmButtonText = appStrings().dlg_BtnAdd
            .shortcuts.add({type: Env.SpecialDirectory.Desktop, name: appStrings().ui_Desktop})
            .shortcuts.add({type: Env.SpecialDirectory.UserDocuments, name: Gui.strings().browser_Documents})
        }

        let dialog = FileDlg.create(unwrap .surface, options)
        if dialog.doModal() == Dialog.BtnOk
        {
            .addPaths(dialog.selectedPaths())
        }
    }

    // Writes a new random key file where the user chooses, and adds it.
    mtd generateRandom()
    {
        with var options: FileDlgOptions
        {
            .mode              = .CreateFile
            .title             = appStrings().dlg_TitleGenerateKey
            .confirmButtonText = appStrings().dlg_BtnCreate
            .initialName       = "vault.key"
            .shortcuts.add({type: Env.SpecialDirectory.Desktop, name: appStrings().ui_Desktop})
            .shortcuts.add({type: Env.SpecialDirectory.UserDocuments, name: Gui.strings().browser_Documents})
        }

        let dialog = FileDlg.create(unwrap .surface, options)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        var path = dialog.selectedPath()
        discard catch writeRandomKeyFile(path) as e
        {
            let failure = describeFailure(e)
            MessageDlg.error(.surface, failure.reason(), options: {title: appStrings().msg_KeyFileCreateFailed, detail: failure.codeText()})
            return
        }

        var generated: Array!{String}
        generated.add(#move path)
        .addPaths(#move generated)
    }

    // Removes the selected key file from the list; the file itself stays on disk.
    mtd removeSelected()
    {
        if .paths.isEmpty()
        {
            return
        }

        let selectedLine = .files.selectedLine()
        if not selectedLine
        {
            return
        }

        var selected = Swag.U32.Max
        for index in .paths.count
        {
            if .files.lineAt(cast(u32, index)) == selectedLine
            {
                selected = cast(u32, index)
                break
            }
        }

        if selected == Swag.U32.Max
        {
            return
        }

        .paths.removeAtOrdered(selected)
        .rebuild(selected)
        .sigPathsChanged.call(me)
    }
}

impl KeyFileField
{
    mtd computeKeyFileCommandState(evt: *CommandStateEvent)->bool
        where evt.icon.imageList keeps me
    {
        let texts = appStrings()
        var name: string
        var icon: ThemeIcons
        switch evt.id
        {
        case VaultCommands.AddKeyFile:
            name = texts.ui_AddKeyFiles
            icon = .Plus

        case VaultCommands.GenerateKeyFile:
            name         = texts.ui_GenerateKeyFile
            icon         = .SaveAs
            evt.hidden   = not .generate.isLocallyVisible()
            evt.disabled = evt.hidden

        case VaultCommands.RemoveKeyFile:
            name         = texts.ui_RemoveKeyFile
            icon         = .Remove
            evt.disabled = not .remove.isEnabled()

        default:
            return false
        }

        evt.name = name
        evt.icon = .theme().icon(icon, .themeMetrics().menuPopup_IconSize)
        evt.updatedFields |= .Name | .Icon | .Disabled | .Hidden
        return true
    }

    mtd runKeyFileCommand(id: WndId, arguments: [..] const string)->bool
        where ends .paths
    {
        switch id
        {
        case VaultCommands.AddKeyFile:
            if not arguments.count
            {
                .chooseExisting()
            }
            else
            {
                var options: VaultPathOptions
                discard catch Commands.parse(ref options, arguments) { return true; }
                if options.path.count
                {
                    var paths: Array!{String}
                    paths.add(#move options.path)
                    .addPaths(#move paths)
                }
            }

        case VaultCommands.GenerateKeyFile:
            if not arguments.count and .generate.isLocallyVisible()
            {
                .generateRandom()
            }

        case VaultCommands.RemoveKeyFile:
            if not arguments.count
            {
                .removeSelected()
            }

        default:
            return false
        }

        return true
    }

    const VisibleRows = 5

    // Creates an empty selector in `parent`. `canGenerate` offers the action that creates a random
    // key file, which only makes sense where a new access is being chosen.
    func create(parent: *Wnd, canGenerate = true)->*KeyFileField
    {
        with let result = Wnd.create!{KeyFileField}(parent)
        {
            .backgroundStyle = .Transparent
        }

        result.files = ListCtrl.createSimple(result)
        result.files.updateFlags(.StretchFirstColumn | .Ellipsis)
        result.empty = Label.create(result, appStrings().ui_NoKeyFiles, flags: .SecondaryText)
        result.empty.setTextAlignment(.Left, .OpticalCenter)

        with result.actions = StackLayoutCtrl.create(result, .Left)
        {
            .backgroundStyle = .Transparent
            .spacing         = result.themeMetrics().dialog_BtnPadding
        }

        with result.add = IconButton.createQuiet(result.actions, menu: false)
        {
            .setIcon(result.theme().icon(.Plus, themeRowIconSize(result.themeMetrics())))
            .sigPressed += func|field = result|(_) { field.sendCommandEvent(VaultCommands.AddKeyFile) }
        }

        with result.generate = IconButton.createQuiet(result.actions, menu: false)
        {
            .show(canGenerate)
            .setIcon(result.theme().icon(.SaveAs, themeRowIconSize(result.themeMetrics())))
            .sigPressed += func|field = result|(_) { field.sendCommandEvent(VaultCommands.GenerateKeyFile) }
        }

        with result.remove = IconButton.createQuiet(result.actions, menu: false)
        {
            .setIcon(result.theme().icon(.WndClose, themeRowIconSize(result.themeMetrics())))
            .sigPressed += func|field = result|(_) { field.sendCommandEvent(VaultCommands.RemoveKeyFile) }
        }

        result.files.sigSelectionChanged += func|field = result|(list)
        {
            field.remove.enable(list.selectedLine() != null)
        }

        result.rebuild()
        result.retranslate()
        return result
    }

    // Writes the action labels and empty-list sentence in the active language.
    mtd retranslate()
    {
        let texts = appStrings()
        .empty.setText(texts.ui_NoKeyFiles)
        .add.setQuietText(texts.ui_AddKeyFiles)
        .generate.setQuietText(texts.ui_GenerateKeyFile)
        .remove.setQuietText(texts.ui_RemoveKeyFile)
        .actions.computeLayout()
    }

    // Replaces the selection with a copy of `paths`, in order.
    mtd setPaths(paths: [..] const String)
        where ends .paths
    {
        .paths.clear()
        for path in paths
        {
            .paths.add(deref path)
        }

        .rebuild()
    }

    // Replaces `destination` with a copy of the selected paths, in order.
    mtd copyPaths(destination: *Array!{String})
        where ends destination
    {
        destination.clear()
        for path in .paths
        {
            destination.add(deref path)
        }
    }

    // Returns whether the selection is exactly `paths`, in the same order.
    mtd samePaths(paths: [..] const String)->bool
    {
        if .paths.count != paths.count
        {
            return false
        }

        for path, index in .paths where deref path != paths[index]
        {
            return false
        }

        return true
    }
}
