#global internal

using Core, Gui

// What a pane reading files shows when a folder was chosen for it: the folder, and the way to
// list it. No choice of the reader is silent.
struct FolderCard
{
    using wnd:    Wnd
    late window:  *ViewerWindow
    late glyph:   *IconButton
    late title:   *Label
    late place:   *Label
    late list:    *PushButton
}

impl FolderCard
{
    const GlyphSize = 64.0
    const Width     = 420.0

    func create(parent: *Wnd, window: *ViewerWindow)->*FolderCard
    {
        let card = Wnd.create!{FolderCard}(parent, "scope.pane.folderCard")
        card.window          = window
        card.dockStyle       = .Center
        card.backgroundStyle = .Transparent
        with card.glyph = IconButton.createQuiet(card, menu: false)
        {
            .focusPolicy = .None
            .wndFlags.add(.Disabled)
            .updateFlags(add: .IconOnly)
        }

        with card.title = Label.create(card, "", flags: .Ellipsis)
        {
            .style.setFont(card.theme().createDefaultFont(card.themeMetrics().dialog_TitleFontSize, .Bold), .Regular)
            .setTextAlignment(.Center, .Center)
        }

        with card.place = Label.create(card, "", flags: .Ellipsis)
        {
            .setTextAlignment(.Center, .Center)
        }

        card.list = PushButton.create(card, appStrings().scene_PaneListFolder, {}, "scope.pane.folderCard.list")
        card.list.sigPressed += func|window|(_)
        {
            window.sendCommand!{PaneKindOptions}(PaneCommands.SetKind, {kind: PaneForm.Folder})
        }

        card.hide()
        return card
    }

    // Names `folder` and shows the card over whatever the pane held.
    mtd present(folder: string)
    {
        .glyph.setIcon(.window.directoryGlyph(folder, FolderCard.GlyphSize))
        .title.setText(Path.fileName(folder) orelse folder)
        .place.setText(folder)
        .place.toolTip = folder
        .list.setText(appStrings().scene_PaneListFolder)
        .show()
        .bringToFront()
        .itf.onLayout()
    }
}

impl IWnd for FolderCard
{
    mtd impl onLayout()
    {
        if .glyph == null
        {
            return
        }

        let area   = .clientRect()
        let width  = Math.max(Math.min(FolderCard.Width, area.width - 2 * .themeMetrics().floating_Inset), 0)
        let left   = Math.round((area.width - width) * 0.5)
        let line   = .themeMetrics().btnPush_Height
        let glyph  = FolderCard.GlyphSize + 16
        let button = Math.ceil(.list.itf.measureContent({}).x)
        var y      = Math.round(Math.max((area.height - glyph - 3 * line - 16) * 0.5, 0))
        .glyph.setPosition({Math.round((area.width - glyph) * 0.5), y, glyph, glyph})
        y += glyph
        .title.setPosition({left, y, width, line})
        y += line
        .place.setPosition({left, y, width, line})
        y += line + 16
        .list.setPosition({Math.round((area.width - button) * 0.5), y, button, line})
    }
}

impl ViewerWindow
{
    // Shows the card of `folder` in a pane that reads files.
    mtd showFolderCard(folder: string)->bool
    {
        if folder.count == 0
        {
            return false
        }

        // Own the path before retiring what may have supplied it.
        let path = String.from(folder)
        .closeFile()
        .cardFolder = path
        .privacy.track(path)
        .home.hide(keepActivities: true)
        if not .folderCard
        {
            .folderCard = FolderCard.create(.documentPanel, me)
        }

        .folderCard.present(path)
        .workspace?.updateDocumentPath(me, path)
        .refreshTitle()
        .applyLayout()
        return true
    }

    mtd hideFolderCard()
    {
        .cardFolder.clear()
        .folderCard?.hide()
    }
}
