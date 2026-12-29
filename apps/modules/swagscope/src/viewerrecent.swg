using Core, Gui, Pixel

struct ViewerRecentFile
{
    viewer: String
    path:   String
    opened: u64
}

const ViewerRecentLifetime          = 30 * Time.TicksPerDay
private const RecentDateWidth       = 104.0_f32
private const RecentMenuLimit       = 4_u32

struct ViewerRecentPanel
{
    using wnd:   Wnd
    late panel:  *FrameWnd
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

    // Offers the newest entries without opening the full history panel.
    mtd addViewerRecentItems(menu: *MenuCtrl)
    {
        let viewer = .recentViewerKey()
        let text   = appStrings()
        menu.addLabel(.viewerRecentTitle(viewer))
        let history = .historyWindow()
        discard .privacy.refresh()
        discard history.privacy.refresh()
        if .recentViewerPrivate()
        {
            menu.addNote(text.ui_RecentViewerPrivate)
            return
        }

        var entries: Array!{*const ViewerRecentFile}
        for ref entry in history.viewerRecent where entry.viewer == viewer and history.privacy.visibleRecentPath(entry.path)
        {
            entries.add(entry)
            if entries.count > RecentMenuLimit
            {
                break
            }
        }

        let theme   = .theme()
        let metrics = .themeMetrics()
        let font    = unwrap theme.createDefaultFontFamily(metrics.defaultFontSize).regular
        let shown   = entries.toSlice()[until Math.min(entries.count, RecentMenuLimit)]
        for entry in shown
        {
            let name  = Path.fileName(entry.path) orelse entry.path.toString()
            let label = Painter.elideString(name, font, metrics.optionSheet_Width, .deviceScale())
            let icon  = theme.fileGlyph(entry.path, false, metrics.menuPopup_IconSize)
            let item  = menu.addItem(label, ViewerCommands.OpenViewerRecent, icon)
            setMenuArguments!{PathOptions}(item, {path: entry.path})
            for other in shown where other != entry
            {
                let otherName = Path.fileName(other.path) orelse other.path.toString()
                if Utf8.compare(name, otherName, .UnicodeNoCase) == 0
                {
                    let folder = Path.directoryName(entry.path) orelse ""
                    item.detail = Painter.elideString(folder, font, metrics.optionSheet_Width, .deviceScale())
                    break
                }
            }
        }

        if not shown.count
        {
            menu.addNote(text.ui_RecentViewerEmpty)
        }

        menu.addSeparator()
        if entries.count > shown.count
        {
            menu.addItem(ViewerCommands.ViewerRecent)
        }

        if shown.count
        {
            menu.addItem(ViewerCommands.ClearViewerRecent)
        }

        menu.addItem(ViewerCommands.KeepViewerRecent)
    }

    private mtd viewerRecentTitle(viewer: string)->String
    {
        for ref plugin in .index.plugins where plugin.key == viewer
        {
            return Format.toString(appStrings().ui_RecentViewerTitle, plugin.displayName())
        }

        return String.from(appStrings().ui_Recent)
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

        let history = .historyWindow()
        history.recentPopupOwner?.hideViewerRecent()
        discard .privacy.refresh()
        discard history.privacy.refresh()

        let pane = .createViewerRecentPanel()
        .recentPanel = pane
        .recentKey   = viewer
        history.recentPopupOwner = me
        .refreshViewerRecent()
        pane.panel.bringToFront()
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

        .windowMenuCaptionButton.hidePopup()
        if restoreFocus
        {
            .viewerFocusTarget()?.setFocus()
        }
    }

    mtd viewerRecentClosed()
    {
        .recentKey.clear()
        .recentPanel = null
        .historyWindow().recentPopupOwner = null
        if .workspace
        {
            // The previous frame may still contain names from the popup.
            .workspace.paintedScene = 0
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
        pane.title.setText(.viewerRecentTitle(.recentKey))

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
                let count     = names.tryFind(String.toLower(name))
                let folder    = count and count.value > 1 ? Path.directoryName(entry.path) orelse "" : ""
                let label     = folder.count ? Format.toString("% · %", name, folder) : String.from(name)
                let icon      = .theme().fileGlyph(entry.path, false, themeRowIconSize(.themeMetrics()))
                let line      = pane.list.createLine(label, icon)
                with let date = line.setItem(1, ViewerHome.openedText(entry.opened, now))
                {
                    .mono    = true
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
    }

    mtd layoutViewerRecent()
    {
        if .recentKey.isEmpty()
        {
            return
        }

        let pane     = unwrap .recentPanel
        let metrics  = .themeMetrics()
        let root     = .topView()
        let room     = root.clientRect()
        let inset    = metrics.menuPopup_AnchorGap
        let anchor   = .windowMenuCaptionButton.isLocallyVisible() ? .windowMenuCaptionButton : .commandsCaptionButton
        let anchored = anchor.isLocallyVisible()
        let rect     = anchor.surfaceRect()
        let origin   = root.surfaceToLocal({rect.horzCenter(), rect.bottom()})
        let top      = anchored ? origin.y + inset : inset
        let width    = Math.min(420.0_f32, Math.max(0, room.width - 2 * inset))
        let rows     = cast(f32, Math.clamp(pane.paths.count, 1, 7))
        let controls = themeActionButtonSize(metrics) * 3 + pane.padding.y + pane.padding.w
        let padding  = pane.panel.padding.y + pane.panel.padding.w + 2 * metrics.list_Padding
        let height   = Math.min(controls + padding + pane.list.lineHeight() * rows, Math.max(0, room.height - top - inset))
        let right    = Math.max(inset, room.right() - inset - width)
        let left     = anchored ? Math.clamp(origin.x - width * 0.5, inset, right) : right
        pane.panel.setPosition({left, top, width, height})
        pane.panel.applyLayout()
        pane.list.setColumnWidth(0, Math.max(0, pane.list.listView.clientRect().width - RecentDateWidth))
    }

    private mtd createViewerRecentPanel()->*ViewerRecentPanel
    {
        let popup   = .windowMenuCaptionButton.createAnchorPopup(0, 0)
        let pane    = Wnd.create!{ViewerRecentPanel}(popup, id: "scope.viewer.recent.panel")
        let metrics = .themeMetrics()
        let side    = themeActionButtonSize(metrics)
        let inset   = metrics.floating_Inset * 0.5
        pane.panel            = popup
        pane.dockStyle        = .Center
        pane.backgroundStyle  = .Transparent
        pane.padding          = {inset, inset, inset, inset}
        pane.hookOnChildEvent = func|window = me|(_, evt)
        {
            if evt is KeyEvent as key where key.kind == .Pressed and key.key == .Escape
            {
                window.hideViewerRecent(restoreFocus: true)
                key.accepted = true
                return true
            }

            return false
        }

        pane.title = Label.create(pane, "", {0, 0, 0, side})
        pane.title.dockStyle = .Top
        pane.title.style.setFont(.theme().createDefaultFont(metrics.defaultFontSize, .Bold), .Regular)
        pane.title.setTextAlignment(.Left, .OpticalCenter)
        with pane.filter = EditBox.create(pane, "", {0, 0, 0, side}, flags: .ClearButton)
        {
            .dockStyle = .Top
            .setIcon(me.commandGlyph(.Search))
            .sigTextChanged += func|window = me|(_)
            {
                window.refreshViewerRecent()
            }

            .sigSubmitted += func|window = me, pane|(_)
            {
                window.activateViewerRecent(pane.list.focusIndex)
            }

            .hookOnEvent = func|pane|(_, evt)
            {
                if evt is KeyEvent as key where key.kind == .Pressed and key.key == .Down and pane.paths.count
                {
                    pane.list.setFocus()
                    return true
                }

                return false
            }
        }

        let footer = Wnd.create!{Wnd}(pane, {0, 0, 0, side})
        footer.dockStyle = .Bottom
        with pane.clear = IconButton.createQuiet(footer, menu: false)
        {
            .dockStyle  = .Left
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

        with pane.list = ListCtrl.createMultiColumns(pane, {}, "scope.viewer.recent.list")
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .listView.backgroundStyle = .Transparent
            .scrollWnd.updateFlags(.DisableHorizontal)
            .setLineHeight(metrics.menuPopup_ItemHeight)
            .updateFlags(.HotTrack | .Ellipsis)
            .addColumn("")
            .addColumn("", RecentDateWidth, align: .Right)
            .header.hide()
            .listView.hookOnEvent = func|window = me, pane|(_, evt)
            {
                if evt is MouseEvent as mouse where mouse.kind == .Released and mouse.button == .Left
                {
                    window.activateViewerRecent(pane.list.rowAt(mouse.surfacePos))
                    return true
                }

                return false
            }

            .sigKeyPressed += func|window = me, pane|(_, evt)
            {
                if evt.key == .Return
                {
                    evt.accepted = true
                    window.activateViewerRecent(pane.list.focusIndex)
                }
            }
        }

        return pane
    }

    private mtd activateViewerRecent(index: u32)
    {
        let pane = unwrap .recentPanel
        if index < pane.paths.count
        {
            .postCommandEvent(ViewerCommands.OpenViewerRecent, pane.paths[index].toString())
        }
    }

    mtd clearViewerRecent()
        where ends .viewerRecent
        where ends any ViewerWindow.viewerRecent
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
