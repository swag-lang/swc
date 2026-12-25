#global internal

using Core, Core.Errors, Gui, Pixel

struct LocationViewerEntry
{
    plugin:        Viewer.LocationPlugin
    openCommand:   String
    chooseCommand: String
}

struct LocationViewRequest
{
    key:   String
    paths: Array!{String}
}

private struct LocationPathOptions
{
    #[CommandLine.ArgParams(help: "One or more folders or volumes.")]
    paths: Array!{String
        }
}

impl ViewerPluginRegistry
{
    mtd register(plugin: #move Viewer.LocationPlugin) fail
        where ends .locations
    {
        if plugin.key.isEmpty() or
           plugin.key[0] < 'a' or
           plugin.key[0] > 'z' or
           plugin.name == null or
           plugin.openName == null or
           plugin.chooseName == null or
           plugin.create == null
        {
            fail InvalidFormatError{"invalid location viewer descriptor"}
        }

        for byte in plugin.key where not (byte >= 'a' and byte <= 'z') and not Latin1.isDigit(byte)
        {
            fail InvalidFormatError{"a location viewer key must contain only lowercase letters and digits"}
        }

        if .locationPlugin(plugin.key)
        {
            fail InvalidFormatError{"location viewer key is already registered"}
        }

        .locations.resize(.locations.count + 1)
        with let entry = .locations.backPtr()
        {
            var suffix = plugin.key
            suffix[0]      = Latin1.toUpper(suffix[0])
            .openCommand   = Format.toString("scope.location.open%", suffix)
            .chooseCommand = Format.toString("scope.location.choose%", suffix)
            .plugin        = #move plugin
        }
    }

    mtd const locationPlugin(key: string)->maybe *const LocationViewerEntry
    {
        for entry in .locations where entry.plugin.key == key
        {
            return entry
        }

        return null
    }

    mtd const locationCommand(id: WndId)->maybe *const LocationViewerEntry
    {
        for entry in .locations where entry.openCommand == id or entry.chooseCommand == id
        {
            return entry
        }

        return null
    }
}

impl ViewerWindow
{
    mtd isLocationViewer()->bool => .locationView.view and .locationView.view.isLocallyVisible()

    mtd directoryGlyph(path: string, size: f32)->Icon
    {
        return path.count and Path.rootLength(path) == path.count ? .scopeIcon(.Drive, size) : .theme().fileGlyph(path, true, size)
    }

    mtd openLocationViewer(key: string, paths: [..] const String, followExplorer = false)->bool
    {
        if not paths.count or not .index.locationPlugin(key)
        {
            return false
        }

        var request: LocationViewRequest
        request.key = key
        for path in paths
        {
            if path.isEmpty()
            {
                return false
            }

            var absolute = catch Path.absolute(path.toString()) { return false }
            var exists: bool
            for other in request.paths where Path.equals(other.toString(), absolute)
            {
                exists = true
                break
            }

            if not exists
            {
                request.paths.add(#move absolute)
            }
        }

        let fromExplorer = followExplorer and .isExploring()
        if fromExplorer and (.workspace?.openLinkedExplorerLocation(me, ref request) orelse false)
        {
            return true
        }

        return .openLocationRequest(#move request, replaceFile: fromExplorer)
    }

    mtd openLocationRequest(request: #move LocationViewRequest, replaceFile = false)->bool
    {
        if .locationView.view and
           not .locationClosing and
           .locationRequest.key == request.key and
           .locationRequest.paths.count == request.paths.count
        {
            var same = true
            for path, index in request.paths where not Path.equals(path.toString(), .locationRequest.paths[index])
            {
                same = false
                break
            }

            if same
            {
                .showLocationViewer()
                return true
            }
        }

        if .currentFile.count and .workspace and not replaceFile
        {
            let workspace = .workspace
            let count     = workspace.scenes.count
            workspace.newTab()
            if workspace.scenes.count != count
            {
                workspace.focusVacancy(0)
                return workspace.activeDocument().openLocationRequest(#move request)
            }

            return false
        }

        if .workspace?.primary == me and .workspace?.vacancy != me
        {
            .workspace?.adoptPrimary(request.paths[0])
        }

        .workspace?.fillVacancy(me, request.paths[0])
        .closeFile(forExplorer: true, rememberExplorer: false)
        .pendingLocation = #move request
        if .pendingEmpty.isEmpty()
        {
            .presentPendingLocation()
        }

        return true
    }

    mtd presentPendingLocation()
    {
        let entry = .index.locationPlugin(.pendingLocation.key)
        if not entry
        {
            return
        }

        .locationRequest = #move .pendingLocation
        .pendingLocation = {}
        .locationView    = entry.plugin.create(.documentPanel, .locationRequest.paths.toSlice())
        if .locationView.view
        {
            .showLocationViewer()
        }
    }

    private mtd showLocationViewer()
    {
        .hideSearch()
        .closeInformation()
        .home.hide(keepActivities: true)
        .hideFolderCard()
        .explorer?.setShown(false, rememberFolder: false)
        let view = unwrap .locationView.view
        view.show()
        view.bringToFront()
        .workspace?.updateDocumentPath(me, .locationRequest.paths[0])
        .layoutFileInfo()
        .refreshTitle()
        .applyLayout()
        if not .workspace or .workspace.activeDocument() == me
        {
            view.focusTarget().setFocus()
        }

        .invalidate()
    }

    mtd returnFromLocationViewer()->bool
    {
        if not .isLocationViewer()
        {
            return false
        }

        .locationView.view!.hide(keepActivities: true)
        if .explorerActive and .explorer
        {
            .searchBox.setText(.explorer.filter.text(), notify: false)
            .explorer.setShown(true)
            .workspace?.updateDocumentPath(me, .explorer.requested)
            .layoutFileInfo()
            .refreshTitle()
            .applyLayout()
        }
        else
        {
            let path = String.from(.locationRequest.paths[0])
            .openExplorer(path, keepLocation: true)
        }

        return true
    }

    mtd retireLocationViewer()->bool
    {
        if not .locationView.view
        {
            return true
        }

        .locationClosing = true
        .locationView.view.hide(keepActivities: true)
        if .locationView.retire and not .locationView.retire()
        {
            return false
        }

        .locationView.view.destroy()
        .locationView    = {}
        .locationRequest = {}
        .locationClosing = false
        return true
    }

    mtd registerLocationCommands(catalog: *Commands.Catalog) fail
    {
        if .index.locations.isEmpty()
        {
            return
        }

        var commands: Array!{Commands.Binding}
        let document = me
        for entry in .index.locations
        {
            commands.add(Commands.Binding{spec: {name: entry.openCommand,
                                                 title: entry.plugin.openName(),
                                                 description: "Open this viewer for the supplied folders or volumes.",
                                                 argumentHelp: "Use paths: with one or more folder or volume paths.",
                                                 argumentType: LocationPathOptions,
                                                 argumentRequired: true},
                                          invoke: func|document, entry|(_, arguments, _) fail
                                          {
                                              var options: LocationPathOptions
                                              discard try Commands.parse(ref options, arguments)
                                              if not document.openLocationViewer(entry.plugin.key, options.paths.toSlice(), followExplorer: true)
                                              {
                                                  fail BadParameterError{"The viewer needs at least one valid location"}
                                              }
                                          }})
        }

        try catalog.join("scope.locations", appStrings().lens_Folder, commands.toSlice())
    }

    mtd computeLocationCommand(evt: *CommandStateEvent)->bool
        where evt.icon.imageList keeps me
    {
        let entry = .index.locationCommand(evt.id)
        if not entry
        {
            return false
        }

        let open = entry.openCommand == evt.id
        evt.name = open ? entry.plugin.openName() : entry.plugin.chooseName()
        evt.icon = .theme().icon(entry.plugin.icon, .themeMetrics().menuPopup_IconSize)
        evt.help = open ? "Open this viewer for the supplied folders or volumes." :
                   "Choose a volume to open in this viewer."
        evt.argumentHelp = "Use paths: with one or more folder or volume paths."
        evt.argumentType = LocationPathOptions
        evt.hidden       = open and (not .isExploring() or .explorer!.listing.isArchive)
        evt.updatedFields.add(.Hidden)
        evt.updatedFields.add(.Name | .Icon)
        evt.accepted = true
        return true
    }

    mtd runLocationCommand(entry: *const LocationViewerEntry, choose: bool, arguments: [..] const string)->bool
    {
        var options: LocationPathOptions
        if arguments.count
        {
            discard catch Commands.parse(ref options, arguments) { return false }
            if options.paths.isEmpty()
            {
                return false
            }
        }
        else
        {
            var initial: String
            if let explorer = .explorer where .isExploring() and not explorer.showingPlaces() and not explorer.listing.isArchive
            {
                initial = explorer.requested
            }
            else if .isLocationViewer()
            {
                initial = .locationRequest.paths[0]
            }

            if not choose and not initial.isEmpty()
            {
                options.paths.add(#move initial)
            }
            else
            {
                options.paths = .chooseLocationPaths(entry, initial)
            }
        }

        return options.paths.isEmpty() or .openLocationViewer(entry.plugin.key, options.paths.toSlice(), followExplorer: not choose)
    }

    mtd addLocationViewerActions(menu: *MenuCtrl, path: string)
        where ends any Theme.res.icons
        where ends menu.items
    {
        for entry in .index.locations
        {
            let icon   = .theme().icon(entry.plugin.icon, .themeMetrics().menuPopup_IconSize)
            let item   = menu.addItem(entry.plugin.openName(), entry.openCommand, icon)
            let option = Format.toString("paths: %", path)
            item.setArguments([option.toString()])
        }
    }
}

impl ViewerWindow
{
    private mtd chooseLocationPaths(entry: *const LocationViewerEntry, initial: string)->Array!{String}
    {
        var volumes = catch Directory.drives() orelse {}
        #static if #os == Swag.TargetOs.Linux
        {
            // These system trees contain their own mounts and do not belong in the volume picker.
            for index in reversed(volumes.count)
            {
                let path = volumes[index].toString()
                if Utf8.startsWith(path, "/dev/") or
                   Utf8.startsWith(path, "/proc/") or
                   Utf8.startsWith(path, "/sys/")
                {
                    volumes.removeAtOrdered(index)
                }
            }
        }

        if volumes.isEmpty()
        {
            return .chooseLocationPath(entry, initial)
        }

        volumes.sort()
        var path = chooseLocationVolume(me, volumes.toSlice(), initial, entry.plugin.chooseName(), entry.plugin.name())
        var paths: #returntype
        if not path.isEmpty()
        {
            paths.add(#move path)
        }

        return paths
    }

    private mtd chooseLocationPath(entry: *const LocationViewerEntry, initial: string)->Array!{String}
    {
        let surface = unwrap .surface
        let dialog  = EditDlg.createSingleLine(surface, {title: entry.plugin.chooseName(),
                                                         message: appStrings().location_PathHint,
                                                         text: initial,
                                                         confirmButtonText: entry.plugin.name(),
                                                         selectAll: false})
        var paths: #returntype
        dialog.validateResult = func|dialog, ref paths|(_, result)
        {
            if result == Dialog.BtnOk
            {
                let text = dialog.text()
                if text.isEmpty()
                {
                    return false
                }

                paths.add(text)
            }

            return true
        }

        discard dialog.doModal()
        return paths
    }
}

func chooseLocationVolume(owner: *ViewerWindow, volumes: [..] const String, initial, title, action: string)->String
{
    let dialog       = FormDlg.create(unwrap owner.surface, {title: title, confirmButtonText: action, width: 0})
    let surface      = unwrap dialog.surface
    let titleFont    = dialog.theme().createDefaultFont(dialog.themeMetrics().dialog_TitleFontSize, .Bold)
    let titleWidth   = Painter.measureStringSnapped(title, titleFont, deviceScale: surface.dpiScale)
    let actionsWidth = dialog.buttonBar.measure({}).preferred.x

    // Keep the laid-out inset and shadow when fitting the sheet to the title and actions.
    let width    = Math.ceil(Math.max(titleWidth, actionsWidth))
    var position = surface.position
    position.width += Math.ceil((width - dialog.buttonBar.position.width) * surface.dpiScale)
    dialog.setMinSize(0, 0)
    surface.setPosition(position)

    let icon = owner.scopeIcon(.Drive)
    var list: maybe *ListCtrl
    if volumes.count == 1
    {
        let name = Label.create(dialog.form, volumes[0], flags: .Ellipsis)
        name.setIcon(icon)
        name.setIconHorizontalAlignment(.Left)
        name.setTextPadding({icon.sizeX + dialog.themeMetrics().iconText_Margin, 0, 0, 0})
        name.setTextAlignment(.Left, .OpticalCenter)
        dialog.form.addField("", name)
    }
    else
    {
        let choices = ListCtrl.createSimple(dialog.form)
        choices.setFrameForm(.Transparent)
        choices.backgroundStyle = .Transparent
        choices.listView.backgroundStyle = .Transparent
        choices.scrollWnd.setAllPaddings(0)
        choices.setFirstColumnIconMargin(false)
        choices.updateFlags(.HotTrack | .Ellipsis | .PreserveSelectionOnEmptyClick)
        choices.preferredSize.y = choices.lineHeight() * cast(f32, Math.min(volumes.count, 6))
        for ref volume in volumes
        {
            choices.createLine(volume.toString(), icon)
        }

        dialog.form.addField(appStrings().location_Volume, choices)
        dialog.applyLayout()
        choices.computeLayout()
        let index = preferredLocationVolume(volumes, initial)
        choices.selectLine(index)
        choices.setFocusedIndex(index)
        choices.sigKeyPressed += func|dialog|(_, evt)
        {
            if evt.key == .Return and evt.modifiers == .None
            {
                evt.accepted = true
                dialog.closeWithResult(Dialog.BtnOk)
            }
        }

        list = choices
    }

    var path: String
    dialog.validateResult = func|list, volumes, ref path|(_, result)
    {
        if result == Dialog.BtnOk
        {
            let index = list?.focusIndex orelse 0
            if index >= volumes.count
            {
                return false
            }

            path = volumes[index]
        }

        return true
    }

    discard dialog.doModal()
    return path
}

// Prefer the most specific mounted volume containing the current location.
private func preferredLocationVolume(volumes: [..] const String, initial: string)->u32
{
    var selected:     u32
    var prefixLength: u64
    for ref volume, index in volumes
    {
        let path = volume.toString()
        if path.count > prefixLength and
           (Path.equals(initial, path[until path.count - 1]) or
            (initial.count >= path.count and Path.equals(initial[until path.count], path)))
        {
            selected     = cast(u32, index)
            prefixLength = path.count
        }
    }

    return selected
}

func viewerStartupLocation(arguments: [..] const string)->String
{
    const Prefix = "--location-viewer="
    for argument in arguments where Utf8.startsWith(argument, Prefix)
    {
        return argument[Prefix.count to]
    }

    return {}
}
