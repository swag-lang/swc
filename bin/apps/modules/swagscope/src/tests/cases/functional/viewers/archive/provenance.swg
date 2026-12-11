#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

struct ArchiveProvenanceCase
{
    file:        string
    folder:      string
    compression: string
    range:       string
    checksum:    string
    packed:      u64
    unpacked:    u64
}

func checkArchiveProvenance(test: ArchiveProvenanceCase)
{
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(scopeTestDataPath(test.file))
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    if test.folder.count
    {
        explorer.navigate(explorer.listing.path, test.folder)
        completeExplorer(ref host, explorer)
    }

    Swag.require(explorer.entries.count == 1)
    explorer.selected = 0
    window.toggleInformation()
    completeInformation(ref host, window)
    let sheet   = window.infoSheet.text()
    let strings = Archive.texts()
    let unpacked = Format.toString("\n%\n%\n", strings.ui_Unpacked,
                                   Format.toString(strings.ui_ByteCount, test.unpacked))
    Swag.require(Utf8.contains(sheet, unpacked.toString()))
    Swag.require(Utf8.contains(sheet, test.compression))
    Swag.require(Utf8.contains(sheet, strings.ui_SourceRange) == (test.range.count != 0))
    let packed = Format.toString("\n%\n", appStrings().explore_Compressed)
    Swag.require(Utf8.contains(sheet, packed.toString()) == (test.range.count != 0))
    Swag.require(Utf8.contains(sheet, "CRC-32") == (test.checksum.count != 0))
    if test.range.count
    {
        Swag.require(Utf8.contains(sheet, test.range))
        let packedSize = Format.toString("\n%\n%\n", appStrings().explore_Compressed,
                                          Format.toString(strings.ui_ByteCount, test.packed))
        Swag.require(Utf8.contains(sheet, packedSize.toString()))
    }

    if test.checksum.count
    {
        Swag.require(Utf8.contains(sheet, test.checksum))
    }
}

// TAR members have physical byte ranges. GZIP and TAR.GZ have different member provenance.
#test
{
    checkArchiveProvenance({"viewer.field-kit.tar", "notes/", appStrings().explore_Stored, "[1536, 1565)", "", 29, 29})
    checkArchiveProvenance({"viewer.field-notes.txt.gz", "", "GZIP", "[62, 110)", "391F 00B9", 48, 49})
    checkArchiveProvenance({"viewer.field-kit.tar.gz", "notes/", Archive.texts().ui_GzipContainer, "", "", 0, 29})
}
