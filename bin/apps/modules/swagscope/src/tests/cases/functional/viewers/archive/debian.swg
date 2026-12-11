#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func addDebianFixtureMember(bytes: *Array!{u8}, name, payload: string)->u64
{
    var header: [60] u8
    for index in header.count
    {
        header[index] = ' '
    }

    let mode = "100644"
    let size = Format.toString("%", payload.count)
    for value, index in name
    {
        header[index] = value
    }

    for value, index in mode
    {
        header[40 + index] = value
    }

    for value, index in size
    {
        header[48 + index] = value
    }

    header[58] = '`'
    header[59] = '\n'
    bytes.add(header[until header.count])
    let offset = bytes.count
    bytes.add(payload)
    if payload.count & 1
    {
        bytes.add('\n'_u8)
    }

    return offset
}

const DebianTestControl = "opaque xz"
const DebianTestData    = "opaque data"

// The container exposes its in-file member ranges without preparing temporary previews.
#test
{
    let fileName = Testing.tempFilePath("scope-debian-", ".deb")
    let target   = Testing.tempFilePath("scope-debian-export-", ".txt")
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(target)
    var bytes: Array!{u8}
    bytes.add("!<arch>\n")
    let markerAt  = addDebianFixtureMember(ref bytes, "debian-binary", "2.0\n")
    let controlAt = addDebianFixtureMember(ref bytes, "control.tar.xz/", DebianTestControl)
    discard addDebianFixtureMember(ref bytes, "_extra", "optional")
    let dataAt = addDebianFixtureMember(ref bytes, "data.tar.zst", DebianTestData)
    discard expect File.writeAllBytes(fileName, bytes.toSlice())

    var registry = createViewerPluginRegistry()
    var plugin: u64
    Swag.require(registry.namePlugin(fileName, ref plugin) and registry.plugins[plugin].key == "archive")
    let archive = expect Archive.Zip.load(fileName)
    Swag.require(archive.isDebian() and archive.debianVersion == "2.0" and archive.entries.count == 4)
    let marker  = unwrap archive.tryFindEntry("debian-binary")
    let control = unwrap archive.tryFindEntry("control.tar.xz")
    let data    = unwrap archive.tryFindEntry("data.tar.zst")
    Swag.require(marker.isDebian and marker.dataOffset == markerAt and marker.uncompressedSize == 4)
    Swag.require(control.dataOffset == controlAt and Archive.memberPermissions(control) == "-rw-r--r--")
    Swag.require(data.dataOffset == dataAt and Archive.memberHasPackedSize(data))
    var source: Archive.MemberRange
    let content = expect Archive.Zip.loadEntry(fileName, data, ref source)
    Swag.require(source.known and source.offset == dataAt and source.length == DebianTestData.count)
    Swag.require(cast(string, content.toSlice()) == DebianTestData)

    var unavailable: Swag.Error
    discard catch Archive.Zip.extractEntry(fileName, marker, target) into unavailable
    Swag.require(unavailable.value() is Errors.UnsupportedFormatError and not File.exists(target))

    var host: Testing.HeadlessHost
    host.setup(1100, 720)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(fileName)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    var controlIndex = Swag.U64.Max
    for ref entry, index in explorer.entries where entry.name == "control.tar.xz"
    {
        controlIndex = index
        break
    }

    Swag.require(controlIndex < explorer.entries.count)
    explorer.activate(controlIndex)
    completeInformation(ref host, window)
    let details = window.infoSheet.text()
    let span    = Format.toString("[%, %)", controlAt, controlAt + DebianTestControl.count)
    Swag.require(window.infoSheet.isLocallyVisible() and Utf8.contains(details, span.toString()))
    Swag.require(Utf8.contains(details, Archive.texts().ui_DebianVersion))
    Swag.require(Utf8.contains(details, Archive.texts().ui_DebianXz))
    Swag.require(explorer.temporaryFiles.isEmpty() and window.currentFile.isEmpty())

    // Replacing the source with shorter bytes invalidates offsets from the old revision.
    discard expect File.writeAllBytes(fileName, bytes[until dataAt])
    var changed: Swag.Error
    discard catch Archive.Zip.loadEntry(fileName, data) into changed
    Swag.require(changed.value() is Errors.InvalidFormatError)
    var outside: Swag.Error
    discard catch Archive.Zip.load(fileName) into outside
    Swag.require(Utf8.contains(Viewer.failureText(outside.value()), Archive.texts().err_DebianPayload))
}

// A generic AR envelope and out-of-order Debian members cannot produce package listings.
#test
{
    let fileName = Testing.tempFilePath("scope-debian-order-", ".deb")
    defer discard catch File.delete(fileName)
    var bytes: Array!{u8}
    bytes.add("!<arch>\n")
    discard addDebianFixtureMember(ref bytes, "debian-binary", "2.0\n")
    discard addDebianFixtureMember(ref bytes, "data.tar", "data")
    discard addDebianFixtureMember(ref bytes, "control.tar", "control")
    discard expect File.writeAllBytes(fileName, bytes.toSlice())
    var wrongOrder: Swag.Error
    discard catch Archive.Zip.load(fileName) into wrongOrder
    Swag.require(Utf8.contains(Viewer.failureText(wrongOrder.value()), Archive.texts().err_DebianMembers))

    bytes.resize(8)
    discard addDebianFixtureMember(ref bytes, "plain-member", "data")
    discard expect File.writeAllBytes(fileName, bytes.toSlice())
    var generic: Swag.Error
    discard catch Archive.Zip.load(fileName) into generic
    Swag.require(Utf8.contains(Viewer.failureText(generic.value()), Archive.texts().err_DebianMembers))
}
