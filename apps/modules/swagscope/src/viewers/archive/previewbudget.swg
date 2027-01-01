#global internal
#global namespace Viewers.Archive

using Core, Swagscope.Viewers.Binary

enum PreviewLimit
{
    Depth
    Bytes
    SharedStorage
    SharedWork
}

// Reports a preview limit as a property of the route, without a format error.
func previewFailureText(err: maybe any)->String
{
    if err is PreviewLimit as limit
    {
        let strings = texts()
        switch deref limit
        {
        case .Depth:         return String.from(strings.ui_PreviewDepth)
        case .Bytes:         return String.from(strings.ui_PreviewBytes)
        case .SharedStorage: return String.from(strings.ui_PreviewSharedStorage)
        case .SharedWork:    return String.from(strings.ui_PreviewSharedWork)
        }
    }

    return Viewer.failureText(err)
}

// Reports whether a preview failed only because others were using the shared decode work.
func isSharedWorkFailure(err: maybe any)->bool
{
    if err is PreviewLimit as limit
    {
        return deref limit == .SharedWork
    }

    return false
}

// The materialized members on the route from the original archive to the current document.
// Each child inherits a value, so returning to a parent also restores its remaining allowance.
struct PreviewBudget
{
    members:       u32
    unpackedBytes: u64
}

impl PreviewBudget
{
    const MemberLimit = 8_u32

    func byteLimit()->u64 => Hardware.memoryShare(512 * 1024 * 1024_u64)

    mtd const child(entry: *const ZipEntry)->PreviewBudget fail
    {
        if .members >= MemberLimit
        {
            fail PreviewLimit.Depth
        }

        let byteLimit = byteLimit()
        if .unpackedBytes > byteLimit or entry.uncompressedSize > byteLimit - .unpackedBytes
        {
            fail PreviewLimit.Bytes
        }

        return {members: .members + 1, unpackedBytes: .unpackedBytes + entry.uncompressedSize}
    }

    mtd openEntry(archiveFileName: string, entry: *const ZipEntry, pool: *PreviewPool, sourceRange: maybe *MemberRange = null, expectedVersion: File.Version = {})->String fail
    {
        let next = try .child(entry)
        var name = String.from(Path.fileName(entry.path) orelse "entry.bin")
        if not Path.isValidFileName(name)
        {
            name = "entry.bin"
        }

        let result = try Zip.openEntry(archiveFileName, entry, name, pool, sourceRange, expectedVersion)
        deref me = next
        return result
    }

    // Checks the complete route before writing another preview file. The result belongs to that
    // file alone, and is published only after the archive validates and writes the entry.
    mtd const extractEntry(archiveFileName: string,
                           entry: *const ZipEntry,
                           destination: string,
                           sourceRange: maybe *MemberRange = null,
                           pool: maybe *PreviewPool = null,
                           expectedVersion: File.Version = {})->PreviewBudget fail
        where ends pool
    {
        let next = try .child(entry)
        try Zip.extractEntry(archiveFileName, entry, destination, sourceRange, pool, expectedVersion)
        return next
    }
}
