#global if WINDOWS
#global public
#global namespace File
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

// The native flag of every portable attribute.
private const NativeAttributes: [?] struct { native: DWORD, attribute: FileAttributes } = [
    {FILE_ATTRIBUTE_READONLY,              .ReadOnly},
    {FILE_ATTRIBUTE_HIDDEN,                .Hidden},
    {FILE_ATTRIBUTE_SYSTEM,                .System},
    {FILE_ATTRIBUTE_DIRECTORY,             .Directory},
    {FILE_ATTRIBUTE_ARCHIVE,               .Archive},
    {FILE_ATTRIBUTE_DEVICE,                .Device},
    {FILE_ATTRIBUTE_NORMAL,                .Normal},
    {FILE_ATTRIBUTE_TEMPORARY,             .Temporary},
    {FILE_ATTRIBUTE_SPARSE_FILE,           .SparseFile},
    {FILE_ATTRIBUTE_REPARSE_POINT,         .ReparsePoint},
    {FILE_ATTRIBUTE_COMPRESSED,            .Compressed},
    {FILE_ATTRIBUTE_OFFLINE,               .Offline},
    {FILE_ATTRIBUTE_NOT_CONTENT_INDEXED,   .NotContentIndexed},
    {FILE_ATTRIBUTE_ENCRYPTED,             .Encrypted},
    {FILE_ATTRIBUTE_INTEGRITY_STREAM,      .IntegrityStream},
    {FILE_ATTRIBUTE_NO_SCRUB_DATA,         .NoScrubData},
    {FILE_ATTRIBUTE_RECALL_ON_OPEN,        .RecallOnOpen},
    {FILE_ATTRIBUTE_PINNED,                .Pinned},
    {FILE_ATTRIBUTE_UNPINNED,              .Unpinned},
    {FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS, .RecallOnDataAccess}]

internal impl FileAttributes
{
    func fromDWORD(attributes: DWORD)->FileAttributes
    {
        var result = FileAttributes.None
        if attributes == 0xFFFFFFFF
        {
            return result
        }

        for known in NativeAttributes where attributes & known.native
        {
            result |= known.attribute
        }

        return result
    }
}

// Returns the operating-system attributes of `fullName`.
func attributes(fullName: string)->FileAttributes fail
{
    let winPath    = try Path.nativePath(fullName)
    var attributes: DWORD
    #[Swag.Trusted("'Path.nativePath' ended the path with a zero")]
    {
        attributes = catch GetFileAttributesW(winPath.buffer) as e
        {
            try Errors.transformWinErrors(e)
            fail e
        }
    }

    return FileAttributes.fromDWORD(attributes)
}
