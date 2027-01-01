using Core

// A decoded picture is owned by the recent window while it is away from the editor.
struct RecentCachedCapture
{
    #[Swag.Owns]
    capture:  maybe *Capture
    revision: File.FileInfo
    bytes:    u64
}

impl RecentCachedCapture
{
    mtd opDrop()
    {
        if .capture
        {
            Memory.delete(.capture)
        }
    }
}

// A byte-bounded LRU of decoded recent pictures. The active document is never in this cache.
struct RecentCaptureCache
{
    const MinBytes = 128 * 1024 * 1024

    entries:  ArrayPtr!{RecentCachedCapture}
    bytes:    u64
    maxBytes: u64 = Swag.U64.Max     // A lower cap than the share of the machine; zero caches nothing.
}

impl RecentCaptureCache
{
    mtd byteBudget()->u64 => Math.min(.maxBytes, Hardware.memoryShare(MinBytes))

    func sameRevision(a, b: File.FileInfo)->bool =>
        not a.fullName.isEmpty() and
        not b.fullName.isEmpty() and
        a.size == b.size and
        a.creationTime == b.creationTime and
        a.lastWriteTime == b.lastWriteTime

    // Returns ownership only while the on-disk file still has the version that was decoded.
    mtd take(file: string, revision: *File.FileInfo)->maybe *Capture
    {
        for item, i in .entries
        {
            let entry = unwrap item
            if not entry.capture
            {
                continue
            }

            if entry.capture.file != file
            {
                continue
            }

            let current = catch File.info(file) orelse {}
            let valid   = sameRevision(entry.revision, current)
            let result  = valid ? entry.capture : null
            if valid
            {
                entry.capture  = null
                deref revision = current
            }

            .bytes -= entry.bytes
            .entries.deleteAt(i)
            return result
        }

        return null
    }

    // Takes ownership even when the picture is too large or has become stale.
    mtd put(capture: *Capture, revision: File.FileInfo)
    {
        let current = catch File.info(capture.file) orelse {}
        if capture.changed or
           capture.isTimed() or
           g_CaptureSaves.writing(capture.file) or
           not sameRevision(revision, current)
        {
            Memory.delete(capture)
            return
        }

        var size = cast(u64, capture.backImg.byteCount + capture.backImgOriginal.byteCount + capture.preview.byteCount + capture.previewBytes.count)
        for form in capture.forms where Swag.kindOf(form) == FormImage
        {
            size += (assume cast(*FormImage, form)).image.byteCount
        }

        let budget = .byteBudget()
        if size > budget
        {
            Memory.delete(capture)
            return
        }

        .invalidate(capture.file)
        capture.detachView()
        with let entry = .entries.addNew()
        {
            .capture  = capture
            .revision = current
            entry.bytes    = size
        }

        .bytes += size
        while .bytes > budget
        {
            .bytes -= .entries[0]!.bytes
            .entries.deleteAt(0)
        }
    }

    mtd invalidate(file: string)
    {
        var i = 0_u64
        while i < .entries.count
        {
            if .entries[i]!.capture!.file != file
            {
                i += 1
                continue
            }

            .bytes -= .entries[i]!.bytes
            .entries.deleteAt(i)
        }
    }
}
