#global public
#global namespace File
#global #[Swag.StrictSafety]

// Access policy for a memory-mapped file and its regions.
enum MapAccess
{
    Read            // Regions expose read-only bytes and never modify the file.
    ReadWrite       // Regions expose writable bytes whose changes can be flushed to the file.
    CopyOnWrite     // Regions expose private writable bytes whose changes are never written to the file.
}

// Observes the copied bytes and returns whether a snapshot copy may continue.
//
// A zero `total` means the source length is unknown. A callback runs on the calling thread
// before copying begins and after each transfer. When an unknown-length copy ends,
// its last callback reports the copied length if bytes were copied.
alias SnapshotCopyProgress = func||(u64, u64)->bool

// A snapshot copy stopped because its progress observer requested cancellation.
struct SnapshotCopyCancelledError
{
    public using base: Swag.BaseError     // Embedded base state.
}

internal struct SnapshotCopyExtent
{
    remaining: u64
    total:     u64
    readToEof: bool
}

internal func reportSnapshotCopy(progress: maybe SnapshotCopyProgress, completed, total: u64) fail
{
    if progress and not progress(completed, total)
    {
        fail SnapshotCopyCancelledError{}
    }
}

// Owns an open file used to create independently owned mapped regions.
//
// A region keeps the native file resources it needs, so it can outlive this value. Resizing fails
// when the host refuses to resize a file that still has mapped regions; close those regions and
// retry. Closing this value does not invalidate regions already returned by [[Core.File.MappedFile.map]].
#[Swag.NoCopy]
struct MappedFile
{
    public readonly
    {
        name:   String        // Path associated with this file.
        access: MapAccess     // Access granted to every region created from this file.
    }

    internal
    {
        stream:    FileStream
        temporary: String     // Snapshot storage removed when the owning file closes.
    }
}

impl MappedFile
{
    // Opens an existing file for memory mapping.
    //
    // `ReadWrite` enforces the process write sandbox. `CopyOnWrite` opens the underlying file for
    // reading because private page changes never reach it. `share` controls which access other
    // handles may request on Windows. The same sharing policy stays in effect while a region
    // owns a duplicate handle. See [[Core.File.FileShare]] for platform behavior.
    func open(name: string, access = MapAccess.Read, share: FileShare = .ReadWrite | .Delete)->MappedFile fail
    {
        with var result: #returntype
        {
            .name   = name
            .access = access

            switch access
            {
            case .Read, .CopyOnWrite: .stream = try File.open(name, .Open, .Read, share)
            case .ReadWrite: .stream = try File.open(name, .Open, .ReadWrite, share)
            }
        }

        return result
    }

    // Copies a file to temporary storage and opens that copy for read-only mapping.
    //
    // The copy uses a bounded buffer as needed and releases the source before returning. Later writes,
    // truncation, deletion, or replacement of the source do not affect the mapped bytes. The
    // source must remain unchanged during the copy. Temporary storage is reclaimed after this
    // value and its last region close. The returned name remains the original source path.
    // `maxBytes` limits the copy to a prefix; zero creates an empty snapshot. On Linux, regular
    // files that report zero length are read up to EOF or that limit. When supplied, `progress`
    // may stop the copy with [[Core.File.SnapshotCopyCancelledError]]. A cancelled copy is removed.
    func openSnapshot(name: string, maxBytes = Swag.U64.Max, progress: maybe SnapshotCopyProgress = null)->MappedFile fail
    {
        var source = try File.open(name, .Open, .Read, .ReadWrite | .Delete)
        if source.isMemory()
        {
            let total = Math.min(maxBytes, source.memoryVersion.size())
            try reportSnapshotCopy(progress, 0, total)
            source.memoryVersion.sizeBytes = total
            if total
            {
                try reportSnapshotCopy(progress, total, total)
            }

            return MappedFile{name: String.from(name), stream: #move source}
        }

        let temporary = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-mapped-%.tmp", Guid128.random()))
        var result: #returntype
        result.name = name
        var ownsTemporary = false
        defer
        {
            if ownsTemporary
            {
                discard catch File.delete(temporary)
            }
        }

        result.stream = try File.open(temporary, .CreateNew, .ReadWrite, .ReadWrite | .Delete)
        ownsTemporary = true

        var buffer: [64 * 1024] u8
        let extent    = try beginSnapshotCopyNative(ref source, ref result.stream, maxBytes, progress)
        var remaining = extent.remaining
        var completed = extent.readToEof ? 0_u64 : extent.total - remaining
        while remaining
        {
            let count = try source.read(buffer[until Math.min(remaining, buffer.count)])
            if not count
            {
                if extent.readToEof
                {
                    break
                }

                fail Errors.InvalidFormatError{}
            }

            try result.stream.writeAll(buffer[until count])
            remaining -= count
            completed += count
            try reportSnapshotCopy(progress, completed, extent.total)
        }

        if extent.readToEof and completed
        {
            try reportSnapshotCopy(progress, completed, completed)
        }

        result.temporary = temporary
        ownsTemporary    = false
        return result
    }

    // Releases this value's open file handle; repeated calls do nothing.
    mtd close()
        where ends .stream
    {
        .stream.close()
        if not .temporary.isEmpty()
        {
            discard catch File.delete(.temporary.toString())
            .temporary.clear()
        }
    }

    // Releases this value's open file handle.
    mtd opDrop()
        where ends .stream
    {
        .close()
    }

    // Returns whether this value still owns an open file.
    mtd const isOpen()->bool => .stream.isOpen()

    // Returns the current file length in bytes.
    mtd size()->u64 fail
    {
        Swag.assert(.isOpen())
        return try .stream.size()
    }

    // Observes the version of the regular file held open by this mapping.
    //
    // For a snapshot mapping the version identifies the owned copy. A closed mapping fails
    // with [[Core.Errors.BadParameterError]].
    mtd const version()->Version fail => try .stream.version()

    // Changes the file length.
    //
    // The operation requires `ReadWrite` access and may fail while any process retains a mapped
    // region for this file. Existing regions are never resized implicitly.
    mtd resize(newSize: u64) fail
    {
        Swag.assert(.isOpen())
        Swag.assert(.access == .ReadWrite)
        try .stream.resize(newSize)
    }

    // Flushes file data and metadata through the underlying file handle.
    mtd flush() fail
    {
        Swag.assert(.isOpen())
        Swag.assert(.access == .ReadWrite)
        try .stream.flush()
    }

    // Maps exactly `length` bytes beginning at `offset`.
    //
    // The range must fit in the file size sampled by this call. Empty regions are supported and
    // own no native view. A non-empty region owns its view and a duplicate file handle, so it can
    // be closed or flushed after this [[Core.File.MappedFile]] is closed.
    mtd map(offset, length: u64)->MappedRegion fail
    {
        Swag.assert(.isOpen())
        return try mapStream(ref .stream, offset, length, .access)
    }

    // Maps the complete current file.
    mtd mapAll()->MappedRegion fail => try .map(0, try .size())
}

internal func mapStream(stream: *FileStream, offset, length: u64, access: MapAccess)->MappedRegion fail
    where result from nothing
{
    let fileSize = try stream.size()
    if offset > fileSize or length > fileSize - offset
    {
        fail Errors.BadParameterError{}
    }

    with var result: #returntype
    {
        .offset = offset
        .length = length
        .access = access
        if length
        {
            if stream.isMemory()
            {
                let bytes = stream.memoryBytes.toSlice()[offset until offset + length]
                if access == .CopyOnWrite
                {
                    .privateBytes.add(bytes)
                }
                else
                {
                    .memoryBytes = stream.memoryBytes
                }
            }
            else
            {
                try .mapNative(stream.handle, offset, length, access)
            }
        }

        .valid = true
    }

    return result
}

// Owns one contiguous view into a [[Core.File.MappedFile]].
//
// Byte slices returned by this value remain valid until [[Core.File.MappedRegion.close]]. Closing
// the source mapped file does not invalidate them. This value is not safe to close while another
// thread is accessing one of its slices.
#[Swag.NoCopy]
struct MappedRegion
{
    public readonly
    {
        offset: u64           // File byte offset represented by the first byte.
        length: u64           // Number of bytes in the region.
        access: MapAccess     // Access policy applied to this region.
    }

    internal
    {
        #[Swag.Owns]
        view:         maybe [*] u8     // First byte of the range that the host maps, or null when the bytes are in memory.
        nativeView:   maybe *void      // Start of the mapped pages.
        mapHandle:    FileHandle
        fileHandle:   FileHandle
        valid:        bool
        memoryBytes:  SharedBytes
        privateBytes: Array!{u8}
    }
}

impl MappedRegion
{
    // Releases this region's view and native handles; repeated calls do nothing.
    mtd close()
        where ends .view
        where ends .memoryBytes
        where ends .privateBytes
    {
        .closeNative()
        .view         = null
        .memoryBytes  = {}
        .privateBytes = {}
    }

    // Releases this region's view and native handles.
    mtd opDrop()
        where ends .view
        where ends .memoryBytes
        where ends .privateBytes
    {
        .close()
    }

    // Returns whether this value represents a valid mapped range.
    //
    // An empty region is valid even though it owns no native view.
    mtd const isOpen()->bool => .valid

    // Returns a read-only view of the mapped bytes.
    mtd const bytes()->[..] const u8
    {
        Swag.assert(.isOpen())
        if .length and not .view
        {
            if .access == .CopyOnWrite
            {
                return .privateBytes.toSlice()
            }

            return .memoryBytes.toSlice()[.offset until .offset + .length]
        }

        return .mappedBytes()
    }

    // Returns a writable view of shared or copy-on-write bytes.
    mtd writableBytes()->[..] u8
    {
        Swag.assert(.isOpen())
        Swag.assert(.access != .Read)
        if .length and not .view
        {
            return .privateBytes.toSlice()
        }

        return .mappedBytes()
    }

    // Returns the range that the host maps, or an empty one.
    private mtd const mappedBytes()->[..] u8
    {
        #[Swag.Trusted("'mapNative' maps this count of bytes at this address, until the region closes")]
        {
            return Swag.makeSlice(.view, .length)
        }
    }

    // Flushes shared writable pages and the duplicated file handle.
    //
    // The operation does nothing for read-only and copy-on-write regions. A successful flush of a
    // `ReadWrite` region makes both the mapped pages and file buffers durable according to the host
    // filesystem's guarantees.
    mtd flush() fail
    {
        Swag.assert(.isOpen())
        if .access != .ReadWrite or not .length
        {
            return
        }

        try .flushNative()
    }

    // Drops the pages holding `bytes` from the working set of the process.
    //
    // A walk over a large mapped file touches every page it reads, and each page stays charged
    // to the process until the system trims it: an index scan of a film reads gigabytes and
    // looks, to a task manager, as if the program had allocated them. Releasing the pages a walk
    // is done with keeps the memory the process reports at the size of what it still uses.
    //
    // Nothing is lost. A released page comes back on its next access, from the file cache while
    // the system still holds it, so this is a memory-accounting hint: it is safe on any readable
    // range, mapped or not, does nothing for an empty one, and never fails. The pages are the
    // whole ones containing `bytes`; a range that shares a page with data still in use keeps
    // that page resident only until its next access.
    func releasePages(bytes: [..] const u8)
    {
        if not bytes.count
        {
            return
        }

        releasePagesNative(bytes)
    }
}
