#global internal
#global namespace Viewers

using Core, Gui

// The command names of one document reader: the display of tracked changes and the way from one change to the next.
struct ChangeCommands
{
    markup:   string = ""
    next:     string = ""
    previous: string = ""
    goTo:     string = ""
}

// The most changes the lens lists, one row each.
private const ListedChanges = 200

private struct MarkupOptions
{
    #[CommandLine.ArgParams(help: "Draw the tracked changes, or read the text with every change accepted.")]
    show: bool
}

private struct ChangeOptions
{
    #[CommandLine.ArgParams(help: "Number of the tracked change, from 1, in the order of the list.")]
    index: u64
}

// Shows the tracked changes as markup, or the text as if every change were accepted.
private func setMarkup!{T}(page: *RichDocumentPage!{T}, show: bool)
{
    if show == page.document.showingMarkup or page.document.changes.isEmpty()
    {
        return
    }

    page.document.showingMarkup = show
    page.showHtml(show ? page.document.html.toString() : page.document.acceptedHtml.toString())
}

// Moves the reader to a change, counted from 1, showing the markup first when it is hidden.
private func goToChange!{T}(page: *RichDocumentPage!{T}, index: u64)
{
    if not index or index > page.document.changes.count
    {
        return
    }

    setMarkup(page, true)
    page.document.currentChange = index
    if page.view
    {
        discard page.view.navigateToFragment(Format.toString("#%", Docx.changeAnchor(index - 1)).toString())
    }
}

// Moves one change on, wrapping at the ends; the first move starts at the first or the last change.
private func stepChange!{T}(page: *RichDocumentPage!{T}, forward: bool)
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

// Lists the review commands of a reader whose document keeps `Docx.Change` records, its markup and its accepted text.
func describeChangeReview!{T}(page: *RichDocumentPage!{T}, entries: *Viewer.LensEntries, commands: ChangeCommands)
    where entries.invoke keeps page
{
    let strings = Docx.texts()
    let none    = page.document.changes.isEmpty()
    entries.addArgumentCommand(commands.markup,
                               strings.cmd_ShowMarkup,
                               .Edit,
                               func|page|(arguments)
                               {
                                   var options: MarkupOptions
                                   let parsed = catch Commands.parse(ref options, arguments)
                                   {
                                       return
                                   }
                                   setMarkup(page, parsed.isSet(ref options.show) ? options.show : not page.document.showingMarkup)
                               },
                               disabled: none,
                               argumentHelp: "Use show: true to draw the tracked changes, or show: false to read the text with every change accepted. Without show: the display toggles.",
                               argumentType: MarkupOptions)
    entries.add(strings.cmd_NextChange, .ChevronDown, func|page|() { stepChange(page, true) }, disabled: none, bindId: commands.next)
    entries.add(strings.cmd_PreviousChange, .ChevronUp, func|page|() { stepChange(page, false) }, disabled: none, bindId: commands.previous)
    entries.addArgumentCommand(commands.goTo,
                               strings.cmd_GoToChange,
                               .GoTo,
                               func|page|(arguments)
                               {
                                   var options: ChangeOptions
                                   discard catch Commands.parse(ref options, arguments)
                                   {
                                       return
                                   }
                                   goToChange(page, options.index)
                               },
                               disabled: none,
                               list: false,
                               argumentHelp: "Use index: with the number of the tracked change, counted from 1 in the order of the change list.",
                               argumentType: ChangeOptions)
    if entries.prefix == .Line or (entries.query.isEmpty() and entries.prefix == .None)
    {
        return
    }

    for ref change, index in page.document.changes where index < ListedChanges
    {
        let title = Format.toString("%. % · %", index + 1, change.label(), change.author)
        entries.addInvocation(commands.goTo, [Format.toString("index: %", index + 1).toString()], title.toString(), .Edit, checked: page.document.currentChange == index + 1)
    }
}
