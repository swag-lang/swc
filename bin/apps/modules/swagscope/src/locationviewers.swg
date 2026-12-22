#global internal

using Core, Core.Errors, Gui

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
    paths: Array!{String}
}

impl ViewerPluginRegistry
{
    mtd register(plugin: #move Viewer.LocationPlugin) fail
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
                                                 argumentHelp: "Use --paths with one or more folder or volume paths.",
                                                 argumentType: LocationPathOptions,
                                                 argumentRequired: true},
                                          invoke: func|document, entry|(_, arguments, _) fail
                                          {
                                              var options: LocationPathOptions
                                              discard try CommandLine.parse(ref options, arguments)
                                              if not document.openLocationViewer(entry.plugin.key, options.paths.toSlice(), followExplorer: true)
                                              {
                                                  fail BadParameterError{"The viewer needs at least one valid location"}
                                              }
                                          }})
        }

        try catalog.join("scope.locations", appStrings().lens_Folder, commands.toSlice())
    }

    mtd computeLocationCommand(evt: *CommandStateEvent)->bool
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
                   "Choose one or more folders or volumes to open in this viewer."
        evt.argumentHelp = "Use --paths with one or more folder or volume paths."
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
            discard catch CommandLine.parse(ref options, arguments) { return false }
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
    {
        for entry in .index.locations
        {
            let icon   = .theme().icon(entry.plugin.icon, .themeMetrics().menuPopup_IconSize)
            let item   = menu.addItem(entry.plugin.openName(), entry.openCommand, icon)
            let option = Format.toString("--paths=%", path)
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
            return .chooseFolderPaths(entry, initial)
        }

        volumes.sort()
        let texts  = appStrings()
        let dialog = FormDlg.create(unwrap .surface, {title: entry.plugin.chooseName(),
                                                      confirmButtonText: entry.plugin.name()})
        let choice = dialog.form.addChoiceField(texts.location_Volume)
        var selected:     u32
        var prefixLength: u64
        for ref volume, index in volumes
        {
            let path = volume.toString()
            choice.addItem(path)

            // Prefer the most specific mounted volume containing the current location.
            if path.count > prefixLength and
               (Path.equals(initial, path[until path.count - 1]) or
                (initial.count >= path.count and Path.equals(initial[until path.count], path)))
            {
                selected     = cast(u32, index)
                prefixLength = path.count
            }
        }

        choice.setSelectedIndex(selected, notify: false)
        const ChooseFolders = "scope.location.inputFolders"
        with let browse = PushButton.create(dialog, texts.location_ChooseFolders, {}, ChooseFolders, .Flat)
        {
            .fitWidthToLabel()
            .sigPressed += func|dialog|(button) { dialog.closeWithResult(button.id) }
        }

        dialog.setLeadingControl(browse)
        var paths: #returntype
        dialog.validateResult = func|choice, ref volumes, ref paths|(_, result)
        {
            if result == Dialog.BtnOk
            {
                paths.add(volumes[choice.selectedIndex])
            }

            return true
        }

        if dialog.doModal() == ChooseFolders
        {
            return .chooseFolderPaths(entry, initial)
        }

        return paths
    }

    private mtd chooseFolderPaths(entry: *const LocationViewerEntry, initial: string)->Array!{String}
    {
        let surface = unwrap .surface
        let dialog  = EditDlg.createMultiLine(surface, {title: entry.plugin.chooseName(),
                                                        message: appStrings().location_PathHint,
                                                        text: initial,
                                                        confirmButtonText: entry.plugin.name(),
                                                        selectAll: false})
        let browse = PushButton.create(dialog, appStrings().location_AddFolder, form: .Flat)
        browse.fitWidthToLabel()
        dialog.setLeadingControl(browse)
        browse.sigPressed += func|dialog, initial|(_)
        {
            let picker = FileDlg.create(unwrap dialog.surface, {mode: .SelectFolder, initialFolder: initial})
            if picker.doModal() == Dialog.BtnOk
            {
                var paths = String.from(dialog.text())
                if not paths.isEmpty()
                {
                    paths += "\n"
                }

                paths += picker.selectedPath()
                dialog.setText(paths)
            }
        }

        var paths: #returntype
        dialog.validateResult = func|dialog, ref paths|(_, result)
        {
            if result == Dialog.BtnOk
            {
                let text = dialog.text()
                for line in Tokenize.split(text, '\n'_u8)
                {
                    let path = Utf8.endsWith(line, "\r") ? line[until line.count - 1] : line
                    if path.count
                    {
                        paths.add(path)
                    }
                }
            }

            return true
        }

        discard dialog.doModal()
        return paths
    }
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
