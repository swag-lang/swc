using Core, Gui, Pixel

func createSplitterPane(parent: *Wnd, title, text: string)->*FrameWnd
{
    let pane = Wnd.create!{FrameWnd}(parent, {})
    pane.setFrameForm(.Round)
    pane.setFrameFlags(.None, .Borders)
    let view = pane.createView!{Wnd}()

    with let heading = createText(view, title, {0, 0, 0, 22})
    {
        .dockStyle = .Top
        .margin    = {12, 8, 12, 0}
    }

    with let help = createHelpText(view, text, {0, 0, 0, 38})
    {
        .dockStyle = .Top
        .margin    = {12, 4, 12, 0}
    }

    let actions = StackLayoutCtrl.create(view, .Left, {0, 0, 0, 30})
    actions.dockStyle = .Top
    actions.margin    = {12, 4, 12, 0}
    actions.spacing   = 6

    let focus = createChip(actions, "Focus", .Search)
    focus.setPosition({0, 0, 74, 30})
    let pin = createChip(actions, "Pin", .Link)
    pin.setPosition({0, 0, 62, 30})
    return pane
}

func createSplitterPage(parent: *Wnd)
{
    let layout = getPageLayout(parent)
    let page   = createPanel(parent,
                             "Nested splitters",
                             "Drag the vertical and horizontal bars; side panes keep useful minimum sizes while the editor area absorbs most resize changes.",
                             layout.full)

    let splitRect = Math.Rectangle{18, 90, layout.full.width - 36, layout.full.height - 112}
    let rootSplit = SplitterCtrl.create(page, splitRect)

    let nav     = createSplitterPane(rootSplit, "Navigator", "Preserved side pane. min 170, max 280.")
    let navItem = rootSplit.addPane(nav, 230)
    navItem.minimumSize  = 170
    navItem.maximumSize  = 280
    navItem.preserveSize = true

    let work     = Wnd.create!{Wnd}(rootSplit, {})
    let workItem = rootSplit.addPane(work, 520)
    workItem.minimumSize = 320

    let inspector = createSplitterPane(rootSplit, "Inspector", "Right pane tries to preserve its width.")
    with let inspectorItem = rootSplit.addPane(inspector, 250)
    {
        .minimumSize  = 190
        .maximumSize  = 340
        .preserveSize = true
    }

    let vertical = SplitterCtrl.create(work, {}, vertical: true)
    vertical.dockStyle = .Center

    let editor     = createSplitterPane(vertical, "Document", "Center region nested inside a vertical splitter.")
    let editorItem = vertical.addPane(editor, 330)
    editorItem.minimumSize = 190

    let console     = createSplitterPane(vertical, "Output", "Bottom pane has a compact min size.")
    let consoleItem = vertical.addPane(console, 150)
    consoleItem.minimumSize  = 114
    consoleItem.preserveSize = true

    rootSplit.sendResizeEvent()
    vertical.sendResizeEvent()
}
