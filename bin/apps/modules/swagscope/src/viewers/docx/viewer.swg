#global internal
#global namespace Viewers.Docx

using Core, Gui, Pixel

// Offers readable Word text before the generic ZIP package structure.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "docx"
        .staticName   = "Word document"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Docx)
        .create       = ref createViewer
        .smokeFixture = "docx/sample.docx"
        .thumbnail    = ref loadThumbnail
        .addSelectors(".docx")
    }

    return result
}

func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    if not maxSide or Swag.isCancelled() or (try File.info(fileName)).size > RichThumbnailPackageLimit
    {
        return {}
    }

    let doc      = catch Document.loadProjection(fileName, true) { return {} }
    let width    = readingStyle(ref doc).maxContentWidth
    let viewport = Math.Point{width, doc.pageHeight > 0 ? cast(f32, doc.pageHeight) / 15 : width * 1.25}
    return try renderRichDocumentThumbnail(doc.html, maxSide, viewport, readingStyle(ref doc).followTheme ? colors : null)
}

alias Panel = RichDocumentPage!{Document}

func readingStyle(doc: *const Document)->HtmlStyle
{
    var style = HtmlStyle.theme()
    style.maxContentWidth = doc.pageWidth > 0 ? cast(f32, doc.pageWidth) / 15 : 680
    style.followTheme     = not doc.usePaperColors
    return style
}

// The commands of the reader: the display of tracked changes and the way from one change to the next.
private const MarkupCommand         = "scope.docx.setMarkup"
private const NextChangeCommand     = "scope.docx.nextChange"
private const PreviousChangeCommand = "scope.docx.previousChange"
private const GoToChangeCommand     = "scope.docx.goToChange"

// The most changes the lens lists, one row each.
private const ListedChanges = 200

private struct MarkupOptions { show: bool }
private struct ChangeOptions { index: u64 }

// Shows the tracked changes as markup, or the text as if every change were accepted.
private func setMarkup(page: *Panel, show: bool)
{
    if show == page.document.showingMarkup or page.document.changes.isEmpty()
    {
        return
    }

    page.document.showingMarkup = show
    page.showHtml(show ? page.document.html.toString() : page.document.acceptedHtml.toString())
}

// Moves the reader to a change, counted from 1, showing the markup first when it is hidden.
private func goToChange(page: *Panel, index: u64)
{
    if not index or index > page.document.changes.count
    {
        return
    }

    setMarkup(page, true)
    page.document.currentChange = index
    if page.view
    {
        discard page.view.navigateToFragment(Format.toString("#%", changeAnchor(index - 1)).toString())
    }
}

// Moves one change on, wrapping at the ends; the first move starts at the first or the last change.
private func stepChange(page: *Panel, forward: bool)
{
    let count   = page.document.changes.count
    let current = page.document.currentChange
    if forward
    {
        goToChange(page, current == 0 or current >= count ? 1 : current + 1)
    }
    else
    {
        goToChange(page, current <= 1 ? count : current - 1)
    }
}

private func describeLens(page: *Panel, entries: *Viewer.LensEntries)
{
    let strings = texts()
    let none    = page.document.changes.isEmpty()
    entries.addArgumentCommand(MarkupCommand,
                               strings.cmd_ShowMarkup,
                               .Edit,
                               func|page|(arguments)
                               {
                                   var options: MarkupOptions
                                   let parsed = catch CommandLine.parse(ref options, arguments) { return; }
                                   setMarkup(page, parsed.isSet(ref options.show) ? options.show : not page.document.showingMarkup)
                               },
                               disabled: none,
                               argumentHelp: "Use --show=true to draw the tracked changes, or --show=false to read the text with every change accepted. Without --show the display toggles.")
    entries.add(strings.cmd_NextChange, .ChevronDown, func|page|() { stepChange(page, true) }, disabled: none, bindId: NextChangeCommand)
    entries.add(strings.cmd_PreviousChange, .ChevronUp, func|page|() { stepChange(page, false) }, disabled: none, bindId: PreviousChangeCommand)
    entries.addArgumentCommand(GoToChangeCommand,
                               strings.cmd_GoToChange,
                               .GoTo,
                               func|page|(arguments)
                               {
                                   var options: ChangeOptions
                                   discard catch CommandLine.parse(ref options, arguments) { return; }
                                   goToChange(page, options.index)
                               },
                               disabled: none,
                               list: false,
                               argumentHelp: "Use --index with the number of the tracked change, counted from 1 in the order of the change list.")
    if entries.prefix == .Line or (entries.query.isEmpty() and entries.prefix == .None)
    {
        return
    }

    for ref change, index in page.document.changes where index < ListedChanges
    {
        let title = Format.toString("%. % · %", index + 1, change.label(), change.author)
        entries.addInvocation(GoToChangeCommand, [Format.toString("--index=%", index + 1).toString()], title.toString(), .Edit, checked: page.document.currentChange == index + 1)
    }
}

func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host, "scope.docx", ref texts().ui_Preparing, ref readingStyle)
    view.openLinks     = true
    view.commandPrefix = "scope.docx."
    view.lensSource    = ref describeLens
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setInformation(func|view|(sheet)
    {
        var data: MediaInfoData
        view.document.properties.describe(ref data)
        data.describe(sheet)
    })
}
