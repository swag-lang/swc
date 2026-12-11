#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func writeHexResumeBytes(fileName: string, value: u8)
{
    var bytes: Array!{u8}
    bytes.resize(64 * 1024)
    bytes.fill(value)
    discard expect File.writeAllBytes(fileName, bytes.toSlice())
}

func selectHexForResume(host: *Testing.HeadlessHost, window: *ViewerWindow)->*Hex.Panel
{
    for choice, index in window.choices where choice.key == "hex"
    {
        window.selectViewer(cast(u32, index))
        break
    }

    completeQueuedViewerFile(host, window)
    return assume cast(*Hex.Panel, window.currentView)
}

// A fresh session restores the same visible byte even when the automatic row width changes.
#test
{
    let fileName = Testing.tempFilePath("scope-hex-resume-", ".bin")
    defer discard catch File.delete(fileName)
    writeHexResumeBytes(fileName, 0x00)
    var saved: String
    var firstByte, rowWidth: u64
    scope
    {
        var host: Testing.HeadlessHost
        host.setup(1_000, 580)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.systemPlaces.clear()
        window.openFile(fileName)
        completeQueuedViewerFile(ref host, window)
        Swag.require(window.choices[window.activeChoiceIndex].key == "binary")
        let view = selectHexForResume(ref host, window)
        view.grid.moveCaret(144, false)
        view.grid.setTopRow(300)
        rowWidth  = view.grid.bytesPerRow
        firstByte = view.grid.topRow * rowWidth
        Swag.require(firstByte > 0)
        window.captureResume()
        let point = unwrap window.resumePoint(fileName)
        Swag.require(point.reading.hexTopByte == firstByte and point.reading.fileIdentity.count != 0)
        saved = saveViewerState(window)
    }

    scope
    {
        var host: Testing.HeadlessHost
        host.setup(495, 540)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        loadViewerState(window, saved.toSlice())
        Swag.require(not window.fileViewer(fileName).count)
        window.resumeFile(fileName)
        completeQueuedViewerFile(ref host, window)
        Swag.require(window.choices[window.activeChoiceIndex].key == "hex")
        let grid = assume cast(*Hex.Panel, window.currentView).grid
        Swag.require(grid.bytesPerRow != rowWidth and grid.caret == 144)
        Swag.require(grid.topRow == firstByte / grid.bytesPerRow)
    }

    // A replacement of exactly the same length keeps the normal reader and starts from zero.
    let replacement = Testing.tempFilePath("scope-hex-replaced-", ".bin")
    defer discard catch File.delete(replacement)
    writeHexResumeBytes(replacement, 0x01)
    expect File.move(fileName, replacement)
    var host: Testing.HeadlessHost
    host.setup(495, 540)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    loadViewerState(window, saved.toSlice())
    window.resumeFile(fileName)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == "binary")
    let grid = selectHexForResume(ref host, window).grid
    Swag.require(grid.topRow == 0 and grid.caret == 0 and grid.doc.byteAt(0) == 0x01)
}

// A live edit on the same object preserves navigation and keeps its byte in the visible row.
#test
{
    let fileName = Testing.tempFilePath("scope-hex-live-resume-", ".bin")
    defer discard catch File.delete(fileName)
    writeHexResumeBytes(fileName, 0x00)
    var host: Testing.HeadlessHost
    host.setup(850, 580)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let initial = selectHexForResume(ref host, window)
    Swag.require(initial.revealOffset(64, 1) and initial.revealOffset(144, 1))
    Swag.require(initial.navigateHistory(-1) and initial.grid.caret == 64)
    initial.grid.setTopRow(400)
    let firstByte = initial.grid.topRow * initial.grid.bytesPerRow

    writeHexResumeBytes(fileName, 0x02)
    window.reloadCurrentFile()
    completeQueuedViewerFile(ref host, window)
    let reloaded = assume cast(*Hex.Panel, window.currentView)
    Swag.require(reloaded.grid.topRow == firstByte / reloaded.grid.bytesPerRow and reloaded.grid.caret == 64)
    Swag.require(reloaded.navigateHistory(1) and reloaded.grid.caret == 144)
    Swag.require(reloaded.grid.doc.byteAt(0) == 0x02)

    let replacement = Testing.tempFilePath("scope-hex-live-replaced-", ".bin")
    defer discard catch File.delete(replacement)
    writeHexResumeBytes(replacement, 0x03)
    expect File.move(fileName, replacement)
    window.reloadCurrentFile()
    completeQueuedViewerFile(ref host, window)
    let replaced = assume cast(*Hex.Panel, window.currentView)
    Swag.require(replaced.grid.topRow == 0 and replaced.grid.caret == 0)
    Swag.require(not replaced.navigateHistory(-1) and replaced.grid.doc.byteAt(0) == 0x03)
}
