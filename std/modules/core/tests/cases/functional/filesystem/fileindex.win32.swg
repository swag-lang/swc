#global #[Swag.StrictSafety]
#global if WINDOWS
#global private

using Swag, Win32

// Checks the native hard-link names and file revision timestamp without volume access.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_fileindex_links")
    expect Directory.create(root, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    let original  = Path.combine(root, "original.txt")
    let aliasPath = Path.combine(root, "alias.txt")
    discard expect File.writeAllBytes(original, [1_u8, 2_u8])
    let originalName = Utf16.toZeroTerminated(original)
    let aliasName    = Utf16.toZeroTerminated(aliasPath)
    var error: Swag.Error
    #[Swag.Trusted("'Utf16.toZeroTerminated' ended both names with a zero")]
    {
        catch CreateHardLinkW(aliasName.buffer, originalName.buffer, null) into error
    }

    if not error.isEmpty()
    {
        return
    }

    var names: Array!{String}
    Swag.require(FileIndex.volumeLinksNative(original, ref names))
    Swag.require(names.count == 2)
    let version      = expect File.version(original)
    let aliasVersion = expect File.version(aliasPath)
    Swag.require(version.sameFile(aliasVersion) and version.hardLinkKey().count != 0)
    let modified = FileIndex.volumeModifiedNative(version)
    let info     = expect File.info(original)
    Swag.require(modified.year == info.lastWriteTime.year and
                 modified.month == info.lastWriteTime.month and
                 modified.day == info.lastWriteTime.day)
}
