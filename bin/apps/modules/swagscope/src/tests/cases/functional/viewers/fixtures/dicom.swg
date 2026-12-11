#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

private func openDicomInHex(host: *Testing.HeadlessHost, window: *ViewerWindow, path: string)->*Hex.Panel
{
    window.openFile(path, remember: false)
    completeQueuedViewerFile(host, window)
    Swag.require(window.activeChoiceIndex < window.choices.count, path)
    let active = window.choices[window.activeChoiceIndex].key
    Swag.require(active == "binary" or active == "hex", active)
    for ref choice, index in window.choices where choice.key == "hex" and index != window.activeChoiceIndex
    {
        window.selectViewer(cast(u32, index))
        completeQueuedViewerFile(host, window)
        break
    }

    Swag.require(window.currentView is Hex.Panel)
    return assume cast(*Hex.Panel, window.currentView)
}

private func requireFixtureBytes(view: *Hex.Panel, offset: u64, bytes: [..] const u8)
{
    let doc = ref view.grid.doc
    Swag.require(doc.ensure(offset, bytes.count))
    for byte, index in bytes
    {
        Swag.require(doc.byteAt(offset + index) == byte, Format.toString("File offset %", offset + index))
    }
}

// The generic fallback exposes the Part 10 marker and file-meta transfer syntax in each file.
// Only the uncompressed data set exposes the later dimensions and pixel values as raw bytes.
#test
{
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    defer host.shutdown()

    let raw = openDicomInHex(ref host, window, scopeTestDataPath("dicom/viewer.grayscale.dcm"))
    Swag.require(raw.grid.doc.fileSize == 3932)
    requireFixtureBytes(raw, 128, cast([..] const u8, "DICM"))
    requireFixtureBytes(raw, 252, cast([..] const u8, "1.2.840.10008.1.2.1\0"))
    requireFixtureBytes(raw, 764, [0x28, 0, 0x10, 0, 'U'_u8, 'S'_u8, 2, 0, 32, 0])
    requireFixtureBytes(raw, 774, [0x28, 0, 0x11, 0, 'U'_u8, 'S'_u8, 2, 0, 48, 0])
    requireFixtureBytes(raw, 848, [0xE0, 0x7F, 0x10, 0, 'O'_u8, 'W'_u8, 0, 0, 0, 0x0C, 0, 0])
    requireFixtureBytes(raw, 860, [0, 0])
    requireFixtureBytes(raw, 860 + 2 * 47, [0xFF, 0x0F])

    let deflated = openDicomInHex(ref host, window, scopeTestDataPath("dicom/viewer.deflated.dcm"))
    Swag.require(deflated.grid.doc.fileSize == 852)
    requireFixtureBytes(deflated, 128, cast([..] const u8, "DICM"))
    requireFixtureBytes(deflated, 252, cast([..] const u8, "1.2.840.10008.1.2.1.99"))
}

// Truncating only the pixel payload preserves its header and the actual shorter byte range.
#test
{
    let source = expect File.readAllBytes(scopeTestDataPath("dicom/viewer.grayscale.dcm"))
    let path   = Testing.tempFilePath("scope-dicom-truncated-", ".dcm")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, source.toSlice()[until 860 + 16])

    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, true)
    defer host.shutdown()
    let view = openDicomInHex(ref host, window, path)
    Swag.require(view.grid.doc.fileSize == 876)
    requireFixtureBytes(view, 848, [0xE0, 0x7F, 0x10, 0, 'O'_u8, 'W'_u8, 0, 0, 0, 0x0C, 0, 0])
    Swag.require(view.grid.doc.ensure(874, 2) and view.grid.doc.byteAt(875) == 2)
}
