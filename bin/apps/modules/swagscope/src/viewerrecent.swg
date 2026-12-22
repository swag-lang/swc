using Core, Gui

struct ViewerRecentFile
{
    viewer: String
    path:   String
    opened: u64
}

const ViewerRecentLifetime = 30 * Time.TicksPerDay
private const RecentCaptionMinWidth = 600.0_f32

struct ViewerRecentPanel
{
    late panel:  *FloatingPanel
    late title:  *Label
    late filter: *EditBox
    late list:   *ListCtrl
    late clear:  *IconButton
    late keep:   *IconButton
    paths:       Array!{String}
}

impl ViewerWindow
{
    mtd recentViewerKey()->string
    {
        if .isExploring()
        {
            let explorer = unwrap .explorer
            if explorer.listing.isArchive and explorer.listingMatchesRequest
            {
                return "archive"
            }

            return ""
        }

        if .activeChoiceIndex < .choices.count and not .currentFile.isEmpty()
        {
            return .choices[.activeChoiceIndex].key
        }

        return ""
    }

    mtd rememberViewerRecent(path, viewer: string)
    {
        if .thumbnailMode or not path.count or not viewer.count or not .privacy.mayRemember(path)
        {
            return
        }

        let history = .historyWindow()
        if history != me
        {
            .privacy.shareKnownPolicy(path, ref history.privacy)
            if not history.privacy.mayRemember(path)
            {
                return
            }
        }

        for ref entry, index in history.viewerRecent where entry.viewer == viewer and Path.equals(entry.path, path)
        {
            history.viewerRecent.removeAtOrdered(index)
            break
        }

        history.viewerRecent.insertAt(0, ViewerRecentFile{viewer, path, Time.Timestamp.now().ticks})
        history.privacy.dirty = history.privacy.dirty or history.keepViewerRecent
    }

    mtd recentViewerPrivate()->bool
    {
        let path = .isExploring() ? .explorer!.listing.path.toString() : .currentFile.toString()
        return path.count and .privacy.hiddenRecentPath(path)
    }

    mtd canOpenViewerRecent(path: string)->bool
    {
        discard .privacy.refresh()
        discard .historyWindow().privacy.refresh()
        if .recentViewerPrivate()
        {
            return false
        }

        let history = .historyWindow()
        let viewer  = .recentViewerKey()
        for ref entry in history.viewerRecent where entry.viewer == viewer and Path.equals(entry.path, path)
        {
            return history.privacy.visibleRecentPath(entry.path)
        }

        return false
    }

    mtd refreshRecentCaption()
    {
        if not .canRefreshCaption() or .recentCaptionButton == null
        {
            return
        }

        // Keep the command in the File menu and Lens when the title has too little room.
        let width = .surface!.wnd.clientRect().width
        .recentCaptionButton.show(.recentViewerKey().count != 0 and not .fullScreen and width >= RecentCaptionMinWidth)
        .recentCaptionButton.enable(.acceptsViewCommands())
        .recentCaptionButton.setChecked(not .recentKey.isEmpty())
        .recentCaptionButton.toolTip = appStrings().cmd_ViewerRecent
    }

    mtd showViewerRecent()
    {
        if .recentKey.count
        {
            .hideViewerRecent()
            return
        }

        let viewer = .recentViewerKey()
        if not viewer.count
        {
            return
        }

        if not .recentPanel
        {
            .createViewerRecentPanel()
        }

        discard .privacy.refresh()
        discard .historyWindow().privacy.refresh()
        let pane = unwrap .recentPanel
        .recentKey = viewer
        pane.filter.setText("", notify: false)
        .refreshViewerRecent()
        pane.panel.bringToFront()
        pane.panel.show()
        discard .app().animator.arrive(pane.panel, {0, -.themeMetrics().motion_AnchorTravel})
        .recentCaptionButton.setChecked(true)
        if pane.filter.isLocallyVisible()
        {
            pane.filter.setFocus()
        }
        else
        {
            pane.list.setFocus()
        }
    }

    mtd hideViewerRecent(restoreFocus = false)
    {
        if not .recentKey.count
        {
            return
        }

        .recentKey.clear()
        if .workspace
        {
            // The previous frame may still contain names from the panel.
            .workspace.paintedScene = 0
        }

        if restoreFocus
        {
            .viewerFocusTarget()?.setFocus()
        }

        let pane = unwrap .recentPanel
        pane.panel.hide()
        pane.list.clear()
        pane.paths.clear()
        pane.filter.setText("", notify: false)
        if .isWorkspaceActive()
        {
            .recentCaptionButton.setChecked(false)
        }
    }

    mtd refreshViewerRecent()
    {
        if .recentKey.isEmpty()
        {
            return
        }

        if not .isWorkspaceActive() or .recentViewerKey() != .recentKey
        {
            .hideViewerRecent()
            return
        }

        let pane    = unwrap .recentPanel
        let strings = appStrings()
        let history = .historyWindow()
        discard history.privacy.refresh()
        let blocked = .recentViewerPrivate()
        let query   = String.from(pane.filter.text())
        let now     = Time.Timestamp.now().ticks
        pane.paths.clear()
        pane.list.clear()
        pane.filter.show(not blocked)
        pane.clear.show(not blocked)
        pane.keep.show(not blocked)
        pane.keep.setChecked(history.keepViewerRecent)
        pane.filter.setPlaceholder(strings.ui_RecentViewerFilter)
        pane.clear.setQuietText(strings.cmd_ClearViewerRecent)
        pane.keep.setQuietText(strings.cmd_KeepViewerRecent)
        pane.keep.toolTip = strings.ui_RecentViewerRetention
        pane.list.setEmptyText(blocked ? strings.ui_RecentViewerPrivate :
                               query.count ? strings.ui_RecentViewerNoMatch : strings.ui_RecentViewerEmpty)
        pane.title.setText(strings.cmd_ViewerRecent)
        for ref plugin in .index.plugins where plugin.key == .recentKey
        {
            pane.title.setText(Format.toString(strings.ui_RecentViewerTitle, plugin.displayName()))
            break
        }

        var hasEntries: bool
        if not blocked
        {
            var names: HashTable!{String, u64}
            for ref entry in history.viewerRecent where entry.viewer == .recentKey and history.privacy.visibleRecentPath(entry.path)
            {
                let name = Path.fileName(entry.path) orelse entry.path.toString()
                let key  = String.toLower(name)
                if let count = names.tryFind(key)
                {
                    count.value += 1
                }
                else
                {
                    names.add(key, 1)
                }
            }

            hasEntries = not names.isEmpty()
            for ref entry in history.viewerRecent where entry.viewer == .recentKey and history.privacy.visibleRecentPath(entry.path)
            {
                let name = Path.fileName(entry.path) orelse entry.path.toString()
                if query.count and Utf8.indexOf(name, query, 0, .UnicodeNoCase) == Swag.U64.Max
                {
                    continue
                }

                pane.paths.add(entry.path)
                let count  = names.tryFind(String.toLower(name))
                let folder = count and count.value > 1 ? Path.directoryName(entry.path) orelse "" : ""
                let label  = folder.count ? Format.toString("% · %", name, folder) : String.from(name)
                let icon   = .theme().fileGlyph(entry.path, false, themeRowIconSize(.themeMetrics()))
                let line   = pane.list.createLine(label, icon)
                with let date = line.setItem(1, ViewerHome.openedText(entry.opened, now))
                {
                    .mono = true
                    .colorFg = me.themeColors().softText
                }
            }
        }

        pane.clear.enable(hasEntries)
        if pane.paths.count
        {
            pane.list.selectLine(0)
            pane.list.setFocusedIndex(0)
        }

        .layoutViewerRecent()
        pane.panel.applyLayout()
    }

    mtd layoutViewerRecent()
    {
        if .recentKey.isEmpty()
        {
            return
        }

        let pane    = unwrap .recentPanel
        let metrics = .themeMetrics()
        let inset   = metrics.floating_Inset
        let room    = .clientRect()
        let anchor  = .recentCaptionButton.surfaceRect()
        let edge    = .recentCaptionButton.isLocallyVisible() ?
                      .surfaceToLocal({anchor.right(), anchor.bottom()}) : Math.Point{room.right() - inset, 0}
        let top     = Math.max(.stripInset(), edge.y) + inset
        let width   = Math.min(420.0_f32, Math.max(0, room.width - 2 * inset))
        let rows    = cast(f32, Math.clamp(pane.paths.count, 1, 7))
        let controls = themeActionButtonSize(metrics) * 3 + pane.panel.padding.y + pane.panel.padding.w
        let height  = Math.min(controls + metrics.lens_RowHeight * rows + inset, Math.max(0, room.height - top - inset))
        let left    = Math.clamp(edge.x - width, inset, Math.max(inset, room.right() - inset - width))
        pane.panel.setPosition({left, top, width, height})
        pane.list.setColumnWidth(0, Math.max(0, width - 128))
    }

    private mtd createViewerRecentPanel()
    {
        let pane    = Memory.new!{ViewerRecentPanel}()
        .recentPanel = pane
        let metrics = .themeMetrics()
        let side    = themeActionButtonSize(metrics)
        with pane.panel = FloatingPanel.create(me, id: "scope.viewer.recent.panel")
        {
            let inset = metrics.floating_Inset * 0.5
            .padding = {inset, inset, inset, inset}
            .hide()
        }

        let header = Wnd.create!{Wnd}(pane.panel, {0, 0, 0, side})
        header.dockStyle = .Top
        with let close = Viewer.createActionButton(header, .WndClose)
        {
            .dockStyle  = .Right
            .toolTip    = appStrings().tab_Close
            .sigPressed += func|window = me|(_) { window.hideViewerRecent(restoreFocus: true) }
        }

        pane.title = Label.create(header, "")
        pane.title.dockStyle = .Center
        pane.title.style.setFont(.theme().createDefaultFont(metrics.defaultFontSize, .Bold), .Regular)
        pane.title.setTextAlignment(.Left, .OpticalCenter)
        with pane.filter = EditBox.create(pane.panel, "", {0, 0, 0, side}, flags: .ClearButton)
        {
            .dockStyle = .Top
            .setIcon(me.commandGlyph(.Search))
            .sigTextChanged += func|window = me|(_) { window.refreshViewerRecent() }
            .sigSubmitted   += func|window = me|(_) { window.activateViewerRecent() }
            .hookOnEvent = func|pane|(_, evt)
            {
                if evt is KeyEvent as key where key.kind == .Pressed and key.key == .Down and pane.paths.count
                {
                    pane.list.setFocus()
                    return true
                }

                return false
            }
            .sigCancelled   += func|window = me|(_) { window.hideViewerRecent(restoreFocus: true) }
        }

        let footer = Wnd.create!{Wnd}(pane.panel, {0, 0, 0, side})
        footer.dockStyle = .Bottom
        with pane.clear = IconButton.createQuiet(footer, menu: false)
        {
            .dockStyle = .Left
            .sigPressed += func|window = me|(_) { window.postCommandEvent(ViewerCommands.ClearViewerRecent) }
        }

        with pane.keep = IconButton.createQuiet(footer, menu: false)
        {
            .dockStyle = .Right
            .updateFlags(.Toggle)
            .sigPressed += func|window = me|(_)
            {
                let enabled = window.historyWindow().keepViewerRecent
                window.postCommandEvent(ViewerCommands.KeepViewerRecent, enabled ? "false" : "true")
            }
        }

        with pane.list = ListCtrl.createMultiColumns(pane.panel, {}, "scope.viewer.recent.list")
        {
            .dockStyle = .Center
            .backgroundStyle = .Transparent
            .listView.backgroundStyle = .Transparent
            .scrollWnd.updateFlags(.DisableHorizontal)
            .setLineHeight(metrics.lens_RowHeight)
            .updateFlags(.HotTrack | .Ellipsis)
            .addColumn("")
            .addColumn("", 104, align: .Right)
            .header.hide()
            .sigLeftDoubleClicked += func|window = me|(_, _) { window.activateViewerRecent() }
            .sigKeyPressed += func|window = me|(_, evt)
            {
                if evt.key == .Return
                {
                    evt.accepted = true
                    window.activateViewerRecent()
                }
                else if evt.key == .Escape
                {
                    evt.accepted = true
                    window.hideViewerRecent(restoreFocus: true)
                }
            }
        }
    }

    private mtd activateViewerRecent()
    {
        let pane  = unwrap .recentPanel
        let index = pane.list.focusIndex
        if index < pane.paths.count
        {
            .postCommandEvent(ViewerCommands.OpenViewerRecent, pane.paths[index].toString())
        }
    }

    mtd clearViewerRecent()
    {
        let viewer = String.from(.recentViewerKey())
        if viewer.isEmpty() or .recentViewerPrivate()
        {
            return
        }

        if MessageDlg.confirm(unwrap .surface, appStrings().ui_ConfirmClearViewerRecent) != Dialog.BtnYes
        {
            return
        }

        let history = .historyWindow()
        for index in reversed(history.viewerRecent.count) where history.viewerRecent[index].viewer == viewer
        {
            history.viewerRecent.removeAtOrdered(index)
        }

        history.privacy.dirty = history.privacy.dirty or history.keepViewerRecent
        if history.privacy.dirty
        {
            catch history.saveState()
        }

        .refreshViewerRecent()
    }
}
