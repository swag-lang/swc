#global internal
#global namespace Viewers.Archive

using Core, Gui

// Visible strings of the archive viewer.
struct Texts
{
    ui_Name:                   string = "Archive"
    ui_ColName:                string = "Name"
    ui_ColSize:                string = "Size"
    ui_ColVerification:        string = "Verification"
    cmd_TestArchive:           string = "Test Archive"
    cmd_CancelArchiveTest:     string = "Cancel Archive Test"
    ui_VerifyRunning:          string = "Testing archive…"
    ui_VerifyCancelled:        string = "Archive test cancelled"
    ui_VerifySummary:          string = "% verified · % unverified"
    ui_VerifySuccess:          string = "Verified"
    ui_VerifyDamaged:          string = "Damaged"
    ui_VerifyUnsupported:      string = "Unsupported"
    ui_VerifyUnreadable:       string = "Unreadable"
    ui_VerifyLimit:            string = "Skipped"
    ui_VerifyLimitDetail:      string = "The archive test reached its total byte limit."
    err_VerifyPackedSize:      string = "Deflate stream length does not match the ZIP directory"
    ui_Empty:                  string = "This archive contains no files."
    ui_Select:                 string = "Select a file to preview it."
    ui_Previewing:             string = "Preparing preview"
    ui_PreviewError:           string = "This entry cannot be previewed."
    ui_PreviewDepth:           string = "This archive entry is nested too deeply to preview."
    ui_PreviewBytes:           string = "The unpacked entries are too large to preview together."
    ui_PreviewSharedStorage:   string = "This window has reached its temporary archive preview limit."
    ui_PreviewSharedWork:      string = "Too many archive previews are being prepared in this window."
    ui_OneEntry:               string = "1 entry"
    ui_Entries:                string = "% entries"
    ui_Details:                string = "% · % unpacked · % packed"
    ui_SearchPlaceholder:      string = "Filter archive entries"
    ui_Unpacked:               string = "Unpacked"
    ui_ColPackedBytes:         string = "Packed (B)"
    ui_ColRawBytes:            string = "Unpacked (B)"
    ui_ColPlainBytes:          string = "Size (B)"
    ui_ColMethod:              string = "Method"
    ui_Permissions:            string = "Permissions"
    ui_NotRecorded:            string = "Not recorded"
    ui_ObjectsFolder:          string = "Objects"      // Folder of the objects of a 3D scene.
    ui_TexturesFolder:         string = "Textures"     // Folder of the pictures of a 3D scene.
    ui_ConvertedObject:        string = "This object is converted to USDZ when it is opened or extracted. Its size is known only then."
    ui_StoredShort:            string = "Stored"
    ui_OneByte:                string = "1 byte"
    ui_ByteCount:              string = "% bytes"
    ui_SourceRange:            string = "Byte Range"
    ui_GzipContainer:          string = "GZIP container"
    ui_ZstdContainer:          string = "Zstandard container"
    ui_Bzip2Container:         string = "bzip2 container"
    ui_XzContainer:            string = "xz container"
    ui_ZipMethod:              string = "ZIP method %"
    ui_SymbolicLink:           string = "Symbolic link"
    ui_HardLink:               string = "Hard link"
    ui_LinkTarget:             string = "Recorded target"
    ui_EmptyLinkTarget:        string = "(empty)"
    ui_LinkCapabilities:       string = "Scope shows the recorded target without opening or extracting the link."
    ui_DebianVersion:          string = "Debian Package Version"
    ui_DebianReadOnly:         string = "Debian package members are inspected in place."
    ui_DebianNested:           string = "Inspection covers the outer archive members."
    ui_DebianXz:               string = "Nested XZ TAR browsing is unavailable."
    ui_SkippedOneLink:         string = "% · 1 link skipped"
    ui_SkippedLinks:           string = "% · % links skipped"
    err_ShortField16:          string = "ZIP record ends before a 16-bit field"     // Diagnostics of an archive the reader cannot open.
    err_ShortField32:          string = "ZIP record ends before a 32-bit field"
    err_ExtraField:            string = "ZIP extra field extends past its directory entry"
    err_Zip64Uncompressed:     string = "ZIP64 entry is missing its uncompressed size"
    err_Zip64Compressed:       string = "ZIP64 entry is missing its compressed size"
    err_Zip64Offset:           string = "ZIP64 entry is missing its local-header offset"
    err_Zip64Disk:             string = "ZIP64 entry is missing its disk number"
    err_Zip64Locator:          string = "ZIP64 end locator is missing"
    err_Zip64MultiDisk:        string = "multi-disk ZIP64 archives are not supported"
    err_Zip64EndOutside:       string = "ZIP64 end record lies outside the file"
    err_Zip64EndSignature:     string = "ZIP64 end record has the wrong signature"
    err_TooShort:              string = "file is too short to contain a ZIP end record"
    err_EndMissing:            string = "ZIP end record is missing"
    err_MultiDisk:             string = "multi-disk ZIP archives are not supported"
    err_TooManyEntries:        string = "ZIP archive contains too many entries"
    err_DirectoryTooLarge:     string = "ZIP central directory is too large"
    err_DirectoryOutside:      string = "ZIP central directory lies outside the file"
    err_DirectoryTruncated:    string = "ZIP central directory ends inside an entry"
    err_EntrySignature:        string = "ZIP central-directory entry has the wrong signature"
    err_EntryOverflow:         string = "ZIP central-directory entry extends past the directory"
    err_MultiDiskEntry:        string = "multi-disk ZIP entries are not supported"
    err_EntrySizes:            string = "ZIP entry sizes exceed the supported range"
    err_DirectoryContent:      string = "a ZIP directory has no file content"
    err_LinkContent:           string = "an archive link cannot be opened or extracted as a file"
    err_Encrypted:             string = "encrypted ZIP entries are not supported"
    err_EntryTooLarge:         string = "ZIP entry is too large to preview"
    err_PackedTooLarge:        string = "compressed ZIP entry is too large to preview"
    err_Method:                string = "ZIP compression method % is not supported"     // Placeholder: the method number.
    err_LocalMethodFlags:      string = "ZIP compression method or flags differ from the directory"
    err_LocalName:             string = "ZIP file name differs from the directory"
    err_LocalCrc:              string = "ZIP local header checksum differs from the directory"
    err_LocalSizes:            string = "ZIP local header sizes differ from the directory"
    err_LocalZip64Sizes:       string = "ZIP64 local header is missing its size fields"
    err_DescriptorTruncated:   string = "ZIP data descriptor is missing or truncated"
    err_DescriptorMismatch:    string = "ZIP data descriptor checksum or sizes differ from the directory"
    err_LocalOutside:          string = "ZIP local header lies outside the file"
    err_LocalTruncated:        string = "ZIP local header is truncated"
    err_LocalSignature:        string = "ZIP local header has the wrong signature"
    err_LocalFields:           string = "ZIP local header fields lie outside the file"
    err_PayloadOutside:        string = "ZIP entry payload lies outside the file"
    err_PayloadTruncated:      string = "ZIP entry payload is truncated"
    err_SizeMismatch:          string = "ZIP entry expands to a different size than its directory declares"
    err_Checksum:              string = "ZIP entry checksum does not match its directory"
    err_TarNumber:             string = "TAR header contains an invalid or unsupported octal number"
    err_TarChecksum:           string = "TAR header checksum does not match"
    err_TarPath:               string = "TAR path is not valid UTF-8"
    err_TarExtended:           string = "TAR extended header is invalid or exceeds the supported limit"
    err_TarType:               string = "TAR entry type % is not supported"
    err_TarPayloadOutside:     string = "TAR entry payload lies outside the file"
    err_TarEnd:                string = "TAR archive has no valid end marker"
    err_TarLinkLimit:          string = "TAR link metadata exceeds the supported size"
    err_TarLinkPayload:        string = "a TAR link declares a file payload"
    err_GzipHeader:            string = "GZIP header is invalid or truncated"
    err_GzipTooLarge:          string = "GZIP stream is too large to open safely"
    err_GzipMember:            string = "GZIP member % is invalid (%)"     // Placeholders: member number and validation detail.
    err_GzipEntryChanged:      string = "the GZIP entry changed after the listing was read"
    err_ArchiveChanged:        string = "the archive changed after the listing was read"
    err_GzipSize:              string = "The decoded GZIP size differs from the archive listing"
    err_ZstdTarExpected:       string = "The decoded Zstandard stream has no supported TAR header"
    err_ZstdTarTooLarge:       string = "The Zstandard TAR stream exceeds the 64 MiB input limit"
    err_ForeignHeader:         string = "The archive header is damaged or inconsistent"
    err_ForeignChecksum:       string = "The archive member checksum does not match"
    err_RarEncrypted:          string = "This RAR member is encrypted"
    err_RarTooLarge:           string = "This RAR member exceeds the supported size"
    err_RarData:               string = "The RAR member is damaged or incomplete"
    err_RarSolid:              string = "Solid RAR members are not supported"
    err_ForeignMethod:         string = "This archive member uses a method Swag Scope cannot decode"
    err_ForeignEncrypted:      string = "This archive is encrypted"
    err_ForeignMultiPart:      string = "Multi-part archives are not supported"
    err_DebianHeader:          string = "the Debian AR header is invalid or truncated"
    err_DebianVersion:         string = "this Debian package version is unsupported"
    err_DebianMembers:         string = "the required Debian package members are missing or out of order"
    err_DebianPayload:         string = "the Debian package member lies outside the file"
    err_DebianLimit:           string = "the Debian package has more than 64 archive members"
    err_DebianPreviewTooLarge: string = "the Debian package member is too large to inspect"
    err_DebianReadOnly:        string = "Debian package member extraction is unavailable"
    err_TempWrite:             string = "temporary preview file was not written completely"
}

private const FrenchStringsName = "lang/fr/scope.archive.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.archive.tweak")

private var g_Texts: Gui.TextTable!{Texts}

// Returns the visible strings of the archive viewer in the active language.
func texts()->*const Texts => g_Texts.values()

// Registers this viewer's strings before the registry names its plugin.
func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.archive")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
