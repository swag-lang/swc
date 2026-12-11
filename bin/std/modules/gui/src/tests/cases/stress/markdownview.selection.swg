#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// The same commands disclose both a loaded prefix and a resident tail at EOF. Clipboard text
// stays rendered Markdown, while the toast names the original source bytes.
#[Swag.TestTag("stress")]
#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("gui_markdown_selection_%.md", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    const opening = "Opening manuscript marker"
    const ending  = "Final rendered paragraph"
    var source = String.from(opening)
    source += "\n\n"
    for 10_000
    {
        source += "## Chapter\n\nThis paragraph stays on disk until the reader opens its window.\n\n"
    }

    source += Format.toString("| Name | Count |\n| --- | --- |\n| Sample | 7 |\n\n**%**\n", ending)
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(820, 420)
    expect Clipboard.resetFake()
    let view = Markdown.View.createFile(ref host.root, fileName)
    view.resize(820, 420)
    view.applyLayout()
    host.fireTimer(view.loadTimer)
    view.setInitialFocus(view)

    Swag.require(view.residentStart == 0 and view.hasUnloadedSource())
    Swag.require(view.selectAllLabel() == strings().edit_SelectLoadedText)
    host.keyPress(.A, .Control)

    let toast       = unwrap view.selectionToast
    let prefix      = view.selectedText()
    let prefixEnd   = view.selectionSource.end
    let lastPrefix  = Format.toString("0x%{X}", prefixEnd - 1)
    let prefixRange = Format.toString(strings().markdown_SourceByteRange, "0x0", lastPrefix.toString())
    Swag.require(toast.message == strings().edit_SelectedLoadedText and toast.detail == prefixRange)
    Swag.require(view.selectionSource.start == 0 and prefixEnd < view.bytesRead)
    Swag.require(Utf8.contains(prefix.toString(), opening) and not Utf8.contains(prefix.toString(), ending))

    let more = view.blocks.count
    view.scroll.setScrollPos(0, view.scroll.paddedClientRect().height)
    host.paint(view)
    for 32 where view.blocks.count == more
    {
        host.fireTimers()
    }

    Swag.require(view.blocks.count > more)
    Swag.require(view.copySelectionLabel() == strings().edit_CopyLoadedText)
    host.keyPress(.C, .Control)
    Swag.require(Clipboard.getString() == prefix)
    Swag.require(toast.message == strings().edit_CopyingLoadedText and toast.detail == prefixRange)

    host.keyPress(.End)
    host.paint(view)
    Swag.require(not view.hasSelection() and view.residentStart > 0 and not view.hasUnloadedSource())
    Swag.require(view.selectAllLabel() == strings().edit_SelectLoadedText)

    host.clickPopupMenuItemWhenShown(Markdown.View.CtxSelectAll)
    view.showContextMenu({50, 50})
    host.pump()

    let tail        = view.selectedText()
    let first       = Format.toString("0x%{X}", view.blocks[0].sourceOffset)
    let last        = Format.toString("0x%{X}", source.length - 1)
    let tailRange   = Format.toString(strings().markdown_SourceByteRange, first.toString(), last.toString())
    Swag.require(toast.message == strings().edit_SelectedLoadedText and toast.detail == tailRange)
    Swag.require(not Utf8.contains(tail.toString(), opening))
    Swag.require(Utf8.contains(tail.toString(), "Name\tCount\nSample\t7"))
    Swag.require(Utf8.endsWith(tail.toString(), ending))

    host.clickPopupMenuItemWhenShown(Markdown.View.CtxCopy)
    view.showContextMenu({50, 50})
    host.pump()
    Swag.require(Clipboard.getString() == tail)
    Swag.require(toast.message == strings().edit_CopyingLoadedText and toast.detail == tailRange)

    let lastInline = unwrap view.blocks.back().inline
    view.selectWordAt(lastInline, 0)
    host.finishAnimations()
    Swag.require(view.copySelectionLabel() == strings().edit_Copy and not toast.isLocallyVisible())
    host.keyPress(.C, .Control)
    Swag.require(Clipboard.getString() == "Final")
}
