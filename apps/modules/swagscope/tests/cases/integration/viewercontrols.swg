#global private

using Core, Pixel, Gui, Viewers

func collectControls(wnd: *Wnd, controls: *Array!{*Wnd})
{
    if not wnd.isVisible()
    {
        return
    }

    if wnd is IconButton or
       wnd is PushButton or
       wnd is ToggleButton or
       wnd is CheckButton or
       wnd is RadioButton or
       wnd is CaptionButton
    {
        controls.add(wnd)
    }

    for child in wnd.children
    {
        collectControls(child, controls)
    }
}

struct MenuPath
{
    first:  String
    second: String
}

// Opening a branch must leave the panel inside the window. Menu shadows may overhang.
func checkPanel(host: *Testing.HeadlessHost, wnd: *Wnd, label: string)
{
    let area   = host.surfaceWnd.surfaceRect()
    let rect   = wnd.surfaceRect()
    let shadow = wnd.themeMetrics().menuPopup_ShadowSize
    Swag.require(not rect.isEmpty() and
                 rect.x >= area.x - shadow and
                 rect.y >= area.y - shadow and
                 rect.right() <= area.right() + shadow and
                 rect.bottom() <= area.bottom() + shadow,
                 label)
}

func inspectSheet(host: *Testing.HeadlessHost, sheet: *OptionSheet.View, label: string)
{
    host.finishAnimations()
    checkPanel(host, sheet, label)
    var links: Array!{u32}
    for ref row, index in sheet.page.rows where row.kind == .Link and not row.disabled
    {
        links.add(cast(u32, index))
    }

    let depth = sheet.depth()
    for index in links
    {
        let title = Format.toString("%/%", label, sheet.page.rows[index].label.text)
        sheet.openLink(index)
        if sheet.depth() > depth
        {
            inspectSheet(host, sheet, title)
            sheet.back()
            host.finishAnimations()
        }
    }
}

// Reopen the root for each branch. The child can open on either side of the parent.
func exercise(host: *Testing.HeadlessHost, control: *Wnd, label: string, right = false)
{
    var queue: Array!{MenuPath}
    queue.add({})
    var index = 0_u64
    while index < queue.count
    {
        var path = queue[index]
        index += 1
        var handled = false
        var frames  = 0
        host.app.sigFrame += func|host, label, ref handled, ref queue, ref path, ref frames|(_)
        {
            frames += 1
            Swag.require(frames <= 60, label)
            if handled
            {
                return
            }

            if host.capturedPopupMenu()
            {
                handled = true
                var name = String.from(label)
                for part in [path.first, path.second] where not part.isEmpty()
                {
                    name += Format.toString("/%", part.toString())
                    Swag.require(host.openPopupSubMenu(part.toString()), name)
                    host.finishAnimations()
                }

                let menu = unwrap host.capturedPopupMenu()
                host.finishAnimations()
                checkPanel(host, menu, name)
                Swag.require(menu.items.count > 0, name)
                for item in menu.items where item and item.popup != null and not item.hidden and not item.disabled
                {
                    if path.first.isEmpty()
                    {
                        queue.add({first: String.from(item.name.text)})
                    }
                    else
                    {
                        Swag.require(path.second.isEmpty(), name)
                        queue.add({first: path.first, second: String.from(item.name.text)})
                    }
                }

                Swag.require(host.dismissPopupMenu(), label)
            }
            else if let sheet = host.capturedOptionSheet()
            {
                handled = true
                inspectSheet(host, sheet, label)
                sheet.close()
            }
            else if host.app.isInModalLoop()
            {
                host.app.exitModal(Dialog.BtnCancel)
                handled = true
            }
        }

        host.clickWnd(control, right ? Input.MouseButton.Right : Input.MouseButton.Left)
        host.pump()
        host.app.sigFrame.clear()
        host.finishAnimations()
    }
}

// Requires the same Vulkan support as the model viewer journeys.
#[Swag.TestTag("integration.controls")]
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    let registry = createViewerPluginRegistry()
    for ref plugin in registry.plugins
    {
        Console.println("Swag Scope controls: ", plugin.key)
        for layout in [SceneLayout.Single, .SideBySide, .Grid2]
        {
            for width in [1440, 780]
            {
                var host: Testing.HeadlessHost
                let workspace = testWorkspace(ref host, width: width, height: width == 780 ? 520 : 900)
                defer host.shutdown()
                let window = openControlViewer(ref host, workspace, plugin, layout)
                if window.currentView is Hex.Panel as bytes
                {
                    bytes.grid.moveCaret(0, false)
                    bytes.grid.moveCaret(3, true)
                }

                host.surfaceWnd.applyLayout()
                host.finishAnimations()
                host.moveMouse(window.surfaceRect().center())
                window.revealViewerBar()
                host.finishAnimations()
                let label = Format.toString("%-%-%", plugin.key, layout, width)

                // Check the initial targets before opening anything that can move or hide a sibling.
                var initial: Array!{*Wnd}
                collectControls(window, ref initial)
                for control in initial where control.isEnabled()
                {
                    let point = control.surfaceRect().center()
                    Swag.require(host.surfaceWnd.windowAt(point.x, point.y) == control,
                                 Format.toString("% % %", label, control.id, control.toolTip))
                }

                exercise(ref host, window, Format.toString("%|body|Context", label), true)
                exercise(ref host, workspace.tabs, Format.toString("%|tab|Context", label), true)
                var controls: Array!{*Wnd}
                collectControls(ref host.surfaceWnd, ref controls)

                // Exercise menus before the controls that change the panel underneath them.
                for control in controls.reversed()
                {
                    // Changing pages can replace a viewer's zoom control.
                    var live: Array!{*Wnd}
                    collectControls(ref host.surfaceWnd, ref live)
                    if not live.contains(control)
                    {
                        continue
                    }

                    let point = control.surfaceRect().center()
                    let hit   = host.surfaceWnd.windowAt(point.x, point.y)
                    if not window.isAncestorOf(control) and not (control is CaptionButton)
                    {
                        continue
                    }

                    // File and tab navigation retire the view, invalidating the remaining targets.
                    let text = appStrings()
                    if control.isEnabled() and
                       hit == control and
                       control.id != "scope.pane.close" and
                       control.id != "scope.file.openDefault" and
                       control.id != "scope.previousFile" and
                       control.id != "scope.nextFile" and
                       control.id != "scope.scene.tab.new" and
                       control.id != "scope.reading.contents" and
                       control.toolTip != text.scene_FormTree and
                       (control.toolTip != text.scene_FormFolder or window.isExploring()) and
                       (control.toolTip != text.scene_FormFile or not window.isExploring()) and
                       (control.toolTip.count != 0 or control.id.count != 0)
                    {
                        let name = Format.toString("%|%|%", label, control.id, control.toolTip)
                        exercise(ref host, control, name)
                        window.revealViewerBar()
                    }
                }

                // Consume only the platform command. The headless host owns its surface until shutdown.
                // The count has its own block, because the hook lies in a view that other code reads.
                let closed = Memory.new!{u32}()
                defer Memory.delete(closed)
                host.surface.wnd.view.hookOnEvent = func|closed|(_, evt)->bool
                {
                    if evt is SysCommandEvent as command where command.kind == .Close
                    {
                        deref closed += 1
                        return true
                    }

                    return false
                }

                host.clickWnd(unwrap host.surfaceWnd.closeBtn)
                host.surface.wnd.view.hookOnEvent = null
                Swag.require(deref closed != 0, label)
            }
        }
    }
}

private func openControlViewer(host: *Testing.HeadlessHost, workspace: *ViewerWorkspace,
                               plugin: *const Viewer.Plugin, layout: SceneLayout)->*ViewerWindow
{
    let path  = scopeTestFixturePath(plugin.smokeFixture)
    let other = scopeTestFixturePath("txt/comprehensive.txt")
    if layout == .Single
    {
        workspace.openScene([path], layout)
    }
    else if layout == .Grid2
    {
        workspace.openScene([path, other, other, other], layout)
    }
    else
    {
        workspace.openScene([path, other], layout)
    }

    openViews(host, workspace)
    let window = workspace.activeDocument()
    if plugin.key == "archive"
    {
        completeExplorer(host, unwrap window.explorer)
        Swag.require(window.isExploring() and window.explorer.listing.isArchive)
    }
    else
    {
        for choice, index in window.choices where choice.key == plugin.key and window.activeChoiceIndex != index
        {
            window.selectViewer(cast(u32, index))
            completeQueuedViewerFile(host, window)
            break
        }

        Swag.require(window.choices[window.activeChoiceIndex].key == plugin.key)
    }

    return window
}

// Check the final rectangles of the live controls. A new plugin joins this matrix
// automatically, including its alternate viewer when the fixture opens elsewhere.
#[Swag.TestTag("integration.panes")]
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    let registry = createViewerPluginRegistry()
    for ref plugin in registry.plugins
    {
        for layout in [SceneLayout.Single, .SideBySide, .Grid2]
        {
            var host: Testing.HeadlessHost
            let workspace = testWorkspace(ref host)
            defer host.shutdown()
            let window = openControlViewer(ref host, workspace, plugin, layout)
            for width in [600, 780, 900, 1440, 1920]
            {
                let height = width == 600 ? 460 : width == 780 ? 520 : width == 900 ? 600 : width == 1440 ? 900 : 1080
                let label  = Format.toString("%-%-%", plugin.key, layout, width)
                host.surfaceWnd.resize(cast(f32, width), cast(f32, height))
                host.surfaceWnd.applyLayout()
                window.revealViewerBar()
                host.finishAnimations()
                if window.viewerBar.isVisible() and window.reservesViewerBar()
                {
                    Swag.require(window.documentArea().bottom() <= window.viewerBar.position.y, label)
                }

                window.toggleInformation()
                host.surfaceWnd.applyLayout()
                host.finishAnimations()
                let sheet = window.infoSheet
                Swag.require(sheet.isVisible() and sheet.position.height >= 90, label)
                if layout != .Single
                {
                    Swag.require(sheet.parent == workspace.inspector and sheet.surfaceRect().height > window.surfaceRect().height * 0.9, label)
                    if width >= 780
                    {
                        Swag.require(workspace.gridBody().right() <= workspace.inspector.position.x, label)
                    }
                }

                if not sheet.docked and window.viewerBar.isVisible()
                {
                    Swag.require(sheet.position.bottom() <= window.viewerBar.position.y, label)
                }

                if window.searchBox.isEnabled() and not window.isExploring()
                {
                    window.showSearch()
                    host.surfaceWnd.applyLayout()
                    host.finishAnimations()
                    let field = window.searchBox.surfaceRect()
                    let nav   = window.searchNavigation.surfaceRect()
                    Swag.require(field.width >= 100, label)
                    if window.searchNavigation.isVisible()
                    {
                        Swag.require(field.right() <= nav.x or field.bottom() <= nav.y, label)
                    }

                    if sheet.isVisible() and window.searchBar.isVisible()
                    {
                        let bar = window.searchBar.surfaceRect()
                        let box = sheet.surfaceRect()
                        Swag.require(bar.bottom() <= box.y or bar.right() <= box.x, label)
                        if layout != .Single
                        {
                            Swag.require(window.searchBar.parent == workspace and window.searchTarget.isVisible(), label)
                            Swag.require(bar.bottom() <= window.surfaceRect().y, label)
                        }
                    }

                    window.hideSearch()
                }

                if window.informationOpen()
                {
                    window.toggleInformation()
                }
                host.finishAnimations()
            }
        }
    }
}
