#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui

#test
{
    let modified = Time.DateTime{year: 1975, month: 8, day: 9, hour: 5, minute: 6, second: 7, millisecond: 8}
    let facts    = ViewerFileFacts{available: true, size: 1537, modified}
    let texts    = appStrings()
    let expected = Format.toString("%\t1537 B\n%\t1975-08-09T05:06:07.008Z", texts.explore_Size, texts.explore_Modified)
    Swag.require(facts.clipboardText() == expected)
}

// Copy the pinned size and UTC timestamps while the original file is still shown, even if its path disappears.
#test
{
    let path = Testing.tempFilePath("scope-file-facts-", ".txt")
    defer discard catch File.delete(path)
    var bytes: [1537] u8
    for ref byte in bytes
    {
        deref byte = 'x'_u8
    }

    discard expect File.writeAllBytes(path, bytes)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    defer host.shutdown()
    let facts = ViewerFileFacts.fromOpened(ref window.fileWatch.current)
    Swag.require(facts.available and facts.size == bytes.count and facts.modified.isValid())
    expect File.delete(path)

    window.toggleInformation()
    window.infoSheet.setFocus()
    Swag.require(window.infoSheet.hasFocus())
    host.keyPress(.Down)
    host.keyPress(.C, .Control)
    Swag.require(Clipboard.getString() == "1537 B")
    host.keyPress(.Down)
    host.keyPress(.C, .Control)
    Swag.require(Clipboard.getString() == "1537")
    host.keyPress(.Down)
    host.keyPress(.C, .Control)
    Swag.require(Clipboard.getString() == ViewerFileFacts.timeText(facts.modified))

    Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.CopyFileFacts).hidden)
    window.sendCommandEvent(ViewerCommands.CopyFileFacts)
    Swag.require(Clipboard.getString() == facts.clipboardText())
    window.closeFile()
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.CopyFileFacts).hidden)
}

// A selected Explorer file owns its own metadata. A stale selection never copies the previous item.
#test
{
    let first  = Testing.tempFilePath("scope-file-facts-first-", ".txt")
    let second = Testing.tempFilePath("scope-file-facts-second-", ".txt")
    defer discard catch File.delete(first)
    defer discard catch File.delete(second)
    discard expect File.writeAllText(first, "123456789")
    discard expect File.writeAllText(second, "01234")

    var host: Testing.HeadlessHost
    host.setup(840, 620)
    defer host.shutdown()
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    explorer.listing.path = unwrap Path.directoryName(first)
    explorer.entries.add({name: Path.fileName(first) orelse "First", path: first})
    explorer.entries.add({name: Path.fileName(second) orelse "Second", path: second})
    explorer.fill()
    explorer.show()
    explorer.selected = 0
    window.toggleInformation()
    Swag.require(window.information.copyableFileFacts().size == 9)
    explorer.selected = 1
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.CopyFileFacts).hidden)
    window.refreshInformation()
    let facts = window.information.copyableFileFacts()
    Swag.require(facts.available and facts.size == 5)
    window.sendCommandEvent(ViewerCommands.CopyFileFacts)
    Swag.require(Clipboard.getString() == facts.clipboardText())
}
