#global internal

using Core, Gui, Pixel

// The one look of an empty pane, chosen or not, linked or not: a faint sentence above the two
// direct actions, the cross where every pane has its own, and the link of the pane at its foot.
struct EmptyPane
{
    using wnd: Wnd

    late workspace:     *ViewerWorkspace
    document:           maybe *ViewerWindow     // The window of the pane; a cell nobody chose has none.
    cell:               u64                     // The cell of a pane without a window.
    late closePane:     *IconButton
    late link:          *IconButton
    late openButton:    *PushButton
    late exploreButton: *PushButton
}

// Where the parts of an empty pane stand.
struct EmptyPaneLayout
{
    invite:  bool     // Whether the pane has room for its sentence above its two actions.
    line:    f32      // Middle of the sentence.
    actions: f32      // Top of the first action.
    inset:   f32      // Room kept on each side of the actions.
}

impl EmptyPane
{
    const Margin        = 12.0     // Room the pane keeps around its sentence and actions.
    const SentenceGap   = 14.0     // Between the sentence and the first action.
    const ActionsGap    = 8.0      // Between the two actions.
    const ActionWidth   = 120.0
    const FontSize      = 14_u32

    func create(parent: *Wnd, workspace: *ViewerWorkspace, document: maybe *ViewerWindow, cell: u64 = 0)->*EmptyPane
    {
        with let result = Wnd.create!{EmptyPane}(parent, "scope.pane.empty")
        {
            .backgroundStyle = .Transparent
            .focusPolicy     = .Click
            .workspace       = workspace
            .document        = document
            .cell            = cell
        }

        with result.closePane = IconButton.createQuiet(result, menu: false, id: "scope.pane.close")
        {
            .updateFlags(add: .IconOnly)
            .sigPressed += func|pane = result|(_) { pane.close() }
        }

        with result.link = IconButton.createQuiet(result, menu: false, id: "scope.pane.link")
        {
            .resize(Explorer.ControlSize, Explorer.ControlSize)
            .updateFlags(add: .IconOnly)
            .sigPressed += func|pane = result|(_) { pane.toggleLink() }
            .hide()
        }

        with result.openButton = PushButton.create(result, "", {}, "scope.pane.empty.open")
        {
            .tabIndex   = 3
            .sigPressed += func|pane = result|(_) { pane.run(ViewerCommands.Open) }
        }

        with result.exploreButton = PushButton.create(result, "", {}, "scope.pane.empty.explore")
        {
            .tabIndex   = 4
            .sigPressed += func|pane = result|(_) { pane.run(ViewerCommands.Explore) }
        }

        return result
    }

    // Returns the window of the pane. A cell nobody chose becomes the chosen one first.
    private mtd choose()->maybe *ViewerWindow
    {
        if not .document
        {
            .workspace.focusVacancy(.cell)
            return .workspace.vacancy
        }

        return .document
    }

    private mtd run(id: WndId)
    {
        .choose()?.sendCommandEvent(id)
    }

    private mtd toggleLink()
    {
        if let document = .choose()
        {
            document.togglePaneLink(document.home.empty!.link)
        }
    }

    private mtd close()
    {
        if .document
        {
            .workspace.closeDocument(.document)
        }
        else
        {
            .workspace.reduceEmptyCells()
        }
    }

    // Only a pane that follows another one speaks of what is chosen there.
    mtd invitation()->string
    {
        let texts = appStrings()
        return .document?.paneSource() ? texts.home_LinkedInvite : texts.home_VacantInvite
    }

    // Returns where the parts stand, centred in the pane. The sentence is the first to give way
    // when the pane is small; the two actions stay stacked.
    mtd layout()->EmptyPaneLayout
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        var result: #returntype
        let client  = .clientRect()
        let body    = .theme().createDefaultFont(FontSize)
        let actions = 2 * .themeMetrics().btnPush_Height + ActionsGap
        let full    = body.height + SentenceGap + actions
        result.invite = client.height >= full + 2 * Margin
        let top = Math.round(client.y + (client.height - (result.invite ? full : actions)) * 0.5)
        result.line    = top + body.height * 0.5
        result.actions = result.invite ? top + body.height + SentenceGap : top

        // In a short pane keep the actions clear of the cross.
        let crossBottom = Math.round((Explorer.HeaderHeight + Explorer.ControlSize) * 0.5)
        result.inset = crossBottom > top ? Explorer.PageMargin + Explorer.ControlSize + Explorer.ControlGap : Margin
        return result
    }

    mtd refresh()
    {
        if .exploreButton == null
        {
            return
        }

        let texts   = appStrings()
        let metrics = .themeMetrics()
        let size    = Explorer.ControlSize
        let client  = .clientRect()
        let place   = .layout()

        // Hiding the cross would drop its press, so it only changes when the pane does.
        let x     = client.right() - Explorer.PageMargin - size
        let top   = Math.round((Explorer.HeaderHeight - size) * 0.5)
        let alone = not .document or .workspace.vacancy == .document
        .closePane.show(x >= 0 and (not alone or (.workspace.scene()?.canReduce() orelse false)))
        .closePane.setIcon(.theme().icon(.WndClose, themeRowIconSize(metrics)))
        .closePane.toolTip = texts.scene_CloseView
        .closePane.setPosition({x, top, size, size})

        // The actions are measured again each time, so a narrow pane never shrinks them for good.
        let iconSize = themeRowIconSize(metrics)
        .openButton.setText(texts.home_OpenFile)
        .openButton.setIcon(.theme().icon(.OpenFile, iconSize))
        .openButton.setToolTip(texts.home_OpenFile, Input.formatKeyShortcut(.Control, .O))
        .openButton.fitWidthToLabel(ActionWidth)
        .exploreButton.setText(texts.cmd_Explore)
        .exploreButton.setIcon(.theme().icon(.ExploreFolder, iconSize))
        .exploreButton.setToolTip(texts.cmd_Explore, Input.formatKeyShortcut(.Control, .E))
        .exploreButton.fitWidthToLabel(ActionWidth)
        let height = metrics.btnPush_Height
        let room   = Math.max(client.width - 2 * place.inset, 0)
        let width  = Math.min(Math.max(.openButton.position.width, .exploreButton.position.width), room)
        let left   = Math.round(client.horzCenter() - width * 0.5)
        .openButton.setPosition({left, place.actions, width, height})
        .exploreButton.setPosition({left, place.actions + height + ActionsGap, width, height})

        // The link stands where the line at the foot of the other panes shows theirs.
        let footTop = client.bottom() - ViewerReadingLine.BottomInset - ViewerReadingLine.Height
        .link.setPosition({client.x + ViewerReadingLine.LeftInset - ViewerReadingLine.LinkOverhang,
                           footTop + Math.round((ViewerReadingLine.Height - size) * 0.5), size, size})
        if .document
        {
            .document.refreshPaneLinkButton(.link)
        }
        else
        {
            showPaneLink(.link, null, .workspace.canLinkEmptyCell())
        }

        .invalidate()
    }
}

impl IWnd for EmptyPane
{
    mtd impl onLayout()
    {
        .refresh()
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .refresh()
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        painter.setAntialiased(true)
        .document?.paintPaneFocusMark(painter, me)
        let place = .layout()
        if not place.invite
        {
            return
        }

        let client = .clientRect()
        let body   = .theme().createDefaultFont(FontSize)
        let line   = Painter.elideString(.invitation(), body, Math.max(client.width - 2 * Margin, 0), .deviceScale())
        let width  = Painter.measureString(line, body).width
        painter.drawString(Math.round(client.horzCenter() - width * 0.5), body.opticalLineTop(place.line), line, body, .themeColors().faintText)
    }
}
